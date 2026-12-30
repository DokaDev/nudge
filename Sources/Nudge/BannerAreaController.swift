import AppKit
import NotifierCore

/// The on-screen coordinator of the banner area. Takes one BannerBoard snapshot and draws it with a BannerAreaRenderer on each display the "Display" setting picks.
/// There is one board state. Whatever is pressed on whichever screen (close, swipe, open, answer a question, "+N more", "N more", the Missed pill,
/// expanding a group) arrives at the one callback here, and on redraw every screen receives the same snapshot and changes together.
/// For the mouse over the feed, the screens are combined: time pauses if it is over any one of them.
/// Settings showing only one (Follow mouse, Focused window, Main display, a chosen screen) pick the screen when the area first appears
/// and pin to it until everything has gone (same as the old behaviour). All displays shows it on every connected screen.
@MainActor
final class BannerAreaController {
    /// A person closed a card (Close, swipe to dismiss).
    var onClose: ((UUID) -> Void)?
    /// A card or Open was pressed (a single-notification card with a link).
    var onOpen: ((UUID) -> Void)?
    var onSnooze: ((UUID) -> Void)?
    /// The mouse moved onto the feed pile on any screen (true), or left it on all screens (false).
    var onFeedHover: ((Bool) -> Void)?
    /// The top area's "N more" or "Show less" was pressed.
    var onDecideMore: (() -> Void)?
    /// The "Missed N" pill was pressed.
    var onMissedPill: (() -> Void)?
    /// The "+N more" or "Show less" pill was pressed.
    var onToggleFeedExpanded: (() -> Void)?
    /// A button on a question card was pressed (card id, button id).
    var onAnswer: ((UUID, String) -> Void)?

    /// The renderer for each display id.
    private var renderers: [String: BannerAreaRenderer] = [:]
    /// The screen picked when the area first appeared, for settings that show only one. Released once everything has gone.
    private var pinnedScreenID: String?
    /// Expanded group cards. Shared by all screens.
    private var expandedGroups: Set<UUID> = []
    private var lastSnapshot: BoardSnapshot?
    private var lastShowsMissedPill = false
    /// The time lastSnapshot was received (systemUptime). When redrawing the same snapshot, shorten the feed rings by the time elapsed since.
    private var lastSnapshotUptime: TimeInterval = 0
    /// The mouse over the feed, combined across screens. onFeedHover is told only on changes.
    private var feedHover = false
    /// While drawing, hold back combining the mouse state and report once drawing is done.
    /// This stops the case where the recipient calls render again at once and the remaining screens are then finished with a stale snapshot.
    private var drawing = false
    private var hoverDirty = false
    private var observers: [NSObjectProtocol] = []

    init() {
        let centre = NotificationCenter.default
        // When Position or Offset from top changes in the settings window, move visible cards to the new spot at once (the pinned screen stays).
        observers.append(centre.addObserver(forName: SettingsStore.areaPositionDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rerender() }
        })
        // When Card layout changes, visible cards are redrawn in place.
        observers.append(centre.addObserver(forName: SettingsStore.cardLayoutDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rerender() }
        })
        // When Display changes, unpin and pick screens again under the new setting. Move visible cards at once or show them on each screen.
        observers.append(centre.addObserver(forName: SettingsStore.areaDisplayDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pinnedScreenID = nil
                self?.rerender()
            }
        })
        // When a screen is plugged in, unplugged or changes resolution, add or remove renderers and lay the remaining screens out at their new size.
        observers.append(centre.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        })
        // Timers do not count time asleep, and a question expires by the wall clock. Redrawing sets the rings and the time left right again.
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rerender() }
        })
        observers.append(centre.addObserver(forName: .NSSystemClockDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rerender() }
        })
    }

    // MARK: - Drawing

    func render(_ snapshot: BoardSnapshot, showsMissedPill: Bool) {
        lastSnapshotUptime = ProcessInfo.processInfo.systemUptime
        draw(snapshot, showsMissedPill: showsMissedPill, elapsed: 0)
    }

    /// Redraws with the last snapshot (when only the screen side changes, such as expanding a group, a settings change or a screen change).
    private func rerender() {
        guard let lastSnapshot else { return }
        // Reapplying a stale snapshot's remaining time as it is would reset the rings to the start. Subtract the elapsed time when drawing.
        let elapsed = max(0, ProcessInfo.processInfo.systemUptime - lastSnapshotUptime)
        draw(lastSnapshot, showsMissedPill: lastShowsMissedPill, elapsed: elapsed)
    }

    private func draw(_ snapshot: BoardSnapshot, showsMissedPill: Bool, elapsed: TimeInterval) {
        lastSnapshot = snapshot
        lastShowsMissedPill = showsMissedPill
        let visibleCards = snapshot.decideVisible + snapshot.feedVisible
        expandedGroups.formIntersection(Set(visibleCards.filter { $0.group != nil }.map(\.id)))
        let empty = visibleCards.isEmpty && !showsMissedPill

        drawing = true
        if empty {
            // Everything has gone. Screens that were showing clear away their remaining panels, and unpin. Pick a screen again next time.
            for renderer in renderers.values {
                renderer.draw(snapshot, showsMissedPill: showsMissedPill, elapsed: elapsed,
                              visibleFrame: .zero, expandedGroups: expandedGroups)
            }
            pinnedScreenID = nil
        } else {
            let screens = currentScreens()
            let targets = targetScreenIDs(screens.map(\.descriptor))
            // The renderer of a screen dropping out is not cleared away if there is a new screen to show on; it is handed over to that screen.
            // When the pinned screen changes (Display change, pinned screen unplugged), cards move to the new spot instead of appearing anew,
            // and the question card's 500ms lock and appearance animation do not start over (only a card whose width differs is remade).
            // A new screen with nothing handed to it (a screen plugged in under All displays) is drawn anew. Its question card starts again from the lock.
            var leaving = renderers.keys.filter { !targets.contains($0) }.sorted()
            for id in targets where renderers[id] == nil {
                guard !leaving.isEmpty else { break }
                let renderer = renderers.removeValue(forKey: leaving.removeFirst())!
                renderer.screenID = id
                renderers[id] = renderer
            }
            for id in leaving {
                renderers.removeValue(forKey: id)?.tearDown()
            }
            for id in targets {
                let frame = screens.first { $0.descriptor.id == id }?.visibleFrame
                    ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
                let renderer = renderers[id] ?? makeRenderer(screenID: id)
                renderer.draw(snapshot, showsMissedPill: showsMissedPill, elapsed: elapsed,
                              visibleFrame: frame, expandedGroups: expandedGroups)
            }
        }
        drawing = false
        if hoverDirty {
            hoverDirty = false
            updateFeedHover()
        }
    }

    /// The ids of the displays to show on. All screens for All displays, otherwise the pinned screen (picking anew if none or if it has gone).
    private func targetScreenIDs(_ screens: [ScreenDescriptor]) -> [String] {
        // If the screen list cannot be obtained (rare), draw on one fallback screen of default size, as before.
        guard !screens.isEmpty else { return [Self.fallbackScreenID] }
        let display = SettingsStore.shared.effective.display.value
        if display == .all {
            pinnedScreenID = nil
            return screens.map(\.id)
        }
        if let pinned = pinnedScreenID, screens.contains(where: { $0.id == pinned }) {
            return [pinned]
        }
        let focused = display == .focusedWindow ? ScreenLocator.focusedWindowFrame() : nil
        let chosen = DisplayChooser.targets(for: display, screens: screens, mouse: NSEvent.mouseLocation, focusedWindow: focused)
        pinnedScreenID = chosen.first
        return chosen
    }

    private static let fallbackScreenID = "fallback"

    private func currentScreens() -> [(descriptor: ScreenDescriptor, visibleFrame: NSRect)] {
        ScreenLocator.descriptors().map { ($0.descriptor, $0.screen.visibleFrame) }
    }

    private func screensChanged() {
        // The main screen or a chosen screen is picked again when connections change (when the chosen screen returns, move to it from the main screen).
        // Mouse and frontmost window are picked again only when the pinned screen has gone (targetScreenIDs checks).
        switch SettingsStore.shared.effective.display.value {
        case .main, .specific: pinnedScreenID = nil
        case .followMouse, .focusedWindow, .all: break
        }
        rerender()
    }

    private func makeRenderer(screenID: String) -> BannerAreaRenderer {
        let renderer = BannerAreaRenderer(screenID: screenID)
        renderer.onClose = { [weak self] id in self?.onClose?(id) }
        renderer.onOpen = { [weak self] id in self?.onOpen?(id) }
        renderer.onSnooze = { [weak self] id in self?.onSnooze?(id) }
        renderer.onDecideMore = { [weak self] in self?.onDecideMore?() }
        renderer.onMissedPill = { [weak self] in self?.onMissedPill?() }
        renderer.onToggleFeedExpanded = { [weak self] in self?.onToggleFeedExpanded?() }
        renderer.onAnswer = { [weak self] id, buttonID in self?.onAnswer?(id, buttonID) }
        renderer.onToggleGroup = { [weak self] id in
            guard let self else { return }
            if self.expandedGroups.contains(id) { self.expandedGroups.remove(id) } else { self.expandedGroups.insert(id) }
            self.rerender()
        }
        renderer.onFeedHoverChange = { [weak self] in
            guard let self else { return }
            if self.drawing { self.hoverDirty = true } else { self.updateFeedHover() }
        }
        renderers[screenID] = renderer
        return renderer
    }

    // MARK: - Mouse over the feed

    private func updateFeedHover() {
        let hovering = renderers.values.contains { $0.feedHover }
        guard hovering != feedHover else { return }
        feedHover = hovering
        onFeedHover?(hovering)
    }
}
