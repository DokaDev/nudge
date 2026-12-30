import AppKit
import NotifierCore

/// Cursor toast: a rectangular card with slightly rounded corners (one line with the app icon, like Lookaway).
/// One line holds "issue number  title · body", with the remaining time ring at the right end (decided 2026-12-24).
final class CursorToastView: NSView {
    static let height: CGFloat = 40
    static let cornerRadius: CGFloat = 12
    static let iconSize: CGFloat = 24
    static let maxWidth: CGFloat = 480

    private let icon = KindIconView(size: CursorToastView.iconSize, style: SettingsStore.shared.effective.iconStyle.value)
    private let label = Labels.text(size: 13, weight: .medium, colour: .labelColor, lines: 1)
    /// The time left for this toast (from when it appeared; from the start again if merged).
    private let ring = TimeRingView()

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 200, height: Self.height))
        translatesAutoresizingMaskIntoConstraints = false

        let inner = NSView()
        // Widens with the text and truncates only when it reaches maxWidth (a required constraint).
        label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        inner.addSubview(icon)
        inner.addSubview(label)
        inner.addSubview(ring)

        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: inner.leadingAnchor, constant: 8),
            icon.centerYAnchor.constraint(equalTo: inner.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 9),
            label.centerYAnchor.constraint(equalTo: inner.centerYAnchor),
            // The ring has a size that is never clipped, so it is always included in the width (fittingSize), and at maxWidth the text truncates first.
            ring.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 10),
            ring.trailingAnchor.constraint(equalTo: inner.trailingAnchor, constant: -13),
            ring.centerYAnchor.constraint(equalTo: inner.centerYAnchor),
        ])

        // The app does not set a style or tint; it uses the system default glass. This panel never becomes key, so the glass is always drawn in the inactive (frosted) look (measured 2026-11-06).
        // The grey tint (white 0.1, alpha 0.6) was removed on 2026-11-06. On macOS 27 a strong tint painted opaque instead of translucent, making the glass look like a grey slab.
        let background = GlassBackground.make(cornerRadius: Self.cornerRadius, content: inner)
        background.appearance = NSAppearance(named: .darkAqua)
        addSubview(background)
        NSLayoutConstraint.activate([
            background.leadingAnchor.constraint(equalTo: leadingAnchor),
            background.trailingAnchor.constraint(equalTo: trailingAnchor),
            background.topAnchor.constraint(equalTo: topAnchor),
            background.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(equalToConstant: Self.height),
            widthAnchor.constraint(lessThanOrEqualToConstant: Self.maxWidth),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Sets the time ring. Toasts do not pause, so it is always a running value.
    func syncRing(_ value: BoardTimeRing?, kind: NotifyKind, reduceMotion: Bool) {
        ring.sync(value, colour: KindAppearance.of(kind).tint.colour, reduceMotion: reduceMotion)
    }

    func apply(_ item: NotificationItem) {
        let appearance = KindAppearance.of(item.request.kind)
        icon.apply(appearance, icon: item.request.icon)
        let suffix = item.count > 1 ? "  ×\(item.count)" : ""
        // "Done" alone does not say what finished. Put the issue number in front and the body (issue title) dimmed behind.
        let text = NSMutableAttributedString()
        if let ref = item.request.ref, !ref.isEmpty {
            text.append(NSAttributedString(string: ref + "  ", attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold),
                .foregroundColor: NSColor.secondaryLabelColor,
            ]))
        }
        text.append(NSAttributedString(string: item.request.title + suffix, attributes: [
            .font: NSFont.systemFont(ofSize: 14, weight: .medium),
            .foregroundColor: NSColor.labelColor,
        ]))
        if let body = item.request.body?.trimmingCharacters(in: .whitespacesAndNewlines), !body.isEmpty {
            text.append(NSAttributedString(string: "  ·  " + body, attributes: [
                .font: NSFont.systemFont(ofSize: 14, weight: .regular),
                .foregroundColor: NSColor.secondaryLabelColor,
            ]))
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        text.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
        label.attributedStringValue = text
        let spoken = [item.request.ref, item.request.title, item.request.body].compactMap { $0 }.joined(separator: ", ")
        setAccessibilityLabel("\(appearance.label): \(spoken)")
    }
}

/// The on-screen side of the cursor lane. Binds the stacked toasts (at most NotificationScheduler.cursorCapacity) into one column that follows the cursor at 60Hz
/// (it only reads NSEvent.mouseLocation, so no Accessibility permission is needed).
/// Decided 2026-12-24: a new toast does not overwrite the previous one but stacks below. Each toast is timed separately from when it appeared.
@MainActor
final class CursorToastController {
    var onFinished: ((UUID) -> Void)?

    private static let followInterval: TimeInterval = 1.0 / 60.0
    // The time values were lengthened (changed 2026-12-24: disappearing was abrupt, rising was hurried, appearing was stiff).
    private static let fadeIn: TimeInterval = 0.32
    private static let fadeOut: TimeInterval = 0.4
    /// The short fade-out used when another toast moves into a leaving toast's empty slot. If long, it looks overlapped with the incoming card.
    private static let quickFadeOut: TimeInterval = 0.28
    /// Filling the empty slot starts this much later, so it comes in after the leaving card has almost gone. With Reduce Motion, move in one go after quickFadeOut ends.
    private static let closeGapDelay: TimeInterval = 0.1
    /// The time for the ones below to fill the slot left by one leaving (ease-out).
    private static let slideDuration: TimeInterval = 0.42
    /// The distance a leaving toast moves aside (to the right) as it disappears.
    private static let leaveDrift: CGFloat = 14
    /// The distance a new toast slides in to its place. Set equal to the toast spacing, so it does not overlap the previous toast.
    private static let entranceDistance: CGFloat = 12
    /// The reference height for switching between stacking upwards and back to downwards: a full column.
    private static let fullColumnHeight: CGFloat = CursorToastView.height * CGFloat(NotificationScheduler.cursorCapacity)
        + PanelGeometry.cursorStackSpacing * CGFloat(NotificationScheduler.cursorCapacity - 1)

    /// One toast on screen.
    private final class Entry {
        var item: NotificationItem
        let panel: FloatingPanel
        let view: CursorToastView
        var lifeTimer: Timer?
        /// When its lifetime started counting (systemUptime) and its length. The time ring is set to this.
        var lifeStart: TimeInterval = 0
        var lifeDuration: TimeInterval = 0
        /// Whether the fade-in has started. One raised while another toast is sliding waits until that finishes before appearing.
        var appeared = false
        /// The distance from its place when the slide starts. Shrinks to 0 over time.
        var slideFrom: CGVector = .zero
        var slideStart: TimeInterval = 0

        init(item: NotificationItem, panel: FloatingPanel, view: CursorToastView) {
            self.item = item
            self.panel = panel
            self.view = view
        }
    }

    /// Order of appearance. The front is nearest the cursor.
    private var entries: [Entry] = []
    private var followTimer: Timer?
    private var lastMouse: NSPoint?
    private var fadingPanels: [ObjectIdentifier: FloatingPanel] = [:]
    /// The column direction last chosen (true means below the cursor). Remembered so the direction does not flip as toasts come and go or the mouse crosses the boundary.
    private var growsDown: Bool?

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    var visibleIDs: [UUID] { entries.map(\.item.id) }

    /// Adds one toast at the back of the column (the newest slot).
    func show(_ item: NotificationItem) {
        if entries.contains(where: { $0.item.id == item.id }) {
            update(item)
            return
        }

        let view = CursorToastView()
        view.apply(item)
        let container = NSView()
        container.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            view.topAnchor.constraint(equalTo: container.topAnchor),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        container.layoutSubtreeIfNeeded()
        let size = measuredSize(of: view)

        let panel = FloatingPanel(size: size)
        panel.ignoresMouseEvents = true
        panel.contentView = container
        panel.setContentSize(size)

        // If one left from above and the rest are filling the slot (when raised straight from the queue), appear after that finishes.
        // Appearing now would overlap the toast still moving up out of the bottom slot.
        let now = ProcessInfo.processInfo.systemUptime
        let appearDelay = max(0, slidesEnd() - now)

        let before = currentOrigins()
        let entry = Entry(item: item, panel: panel, view: view)
        entries.append(entry)

        // When the column moves, such as switching to stacking upwards at the bottom of the screen, the earlier ones slide across too.
        let targets = targetOrigins()
        startSlides(from: before, to: targets)

        lastMouse = nil
        layout(targets: targets)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.invalidateShadow()
        startFollowing()

        if appearDelay > 0 {
            let id = item.id
            let timer = Timer(timeInterval: appearDelay, repeats: false) { [weak self] _ in
                guard let self else { return }
                MainActor.assumeIsolated {
                    guard let entry = self.entries.first(where: { $0.item.id == id }) else { return }
                    self.appear(entry)
                }
            }
            RunLoop.main.add(timer, forMode: .common)
        } else {
            appear(entry)
        }
    }

    /// Fades in and starts counting its lifetime from then. A new one slides in slightly from the previous toast's side. With Reduce Motion it just appears in place.
    private func appear(_ entry: Entry) {
        guard !entry.appeared else { return }
        entry.appeared = true
        if !reduceMotion, let index = entries.firstIndex(where: { $0 === entry }), index > 0 {
            let targets = targetOrigins()
            // Comes in from the side away from the previous toast (beyond the end of the column). Coming from the previous toast's side would overlap when the distance is increased.
            let direction: CGFloat = targets[index - 1].y > targets[index].y ? -1 : 1
            entry.slideFrom = CGVector(dx: 0, dy: direction * Self.entranceDistance)
            entry.slideStart = ProcessInfo.processInfo.systemUptime
            lastMouse = nil
        }
        let panel = entry.panel
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.fadeIn
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
        restartLifeTimer(for: entry)
    }

    /// Merged under the same key. Keeps its slot in the column, changes the text and restarts only that toast's time.
    func update(_ item: NotificationItem) {
        guard let entry = entries.first(where: { $0.item.id == item.id }) else { return }
        entry.item = item
        entry.view.apply(item)
        entry.view.superview?.layoutSubtreeIfNeeded()
        let size = measuredSize(of: entry.view)
        if abs(size.width - entry.panel.frame.width) > 0.5 {
            entry.panel.setContentSize(size)
            entry.panel.invalidateShadow()
            follow(force: true)
        }
        // If it has not appeared yet, the lifetime is counted when it does.
        if entry.appeared { restartLifeTimer(for: entry) }
    }

    // MARK: - Internal

    private func measuredSize(of view: CursorToastView) -> NSSize {
        let fitting = view.fittingSize
        return NSSize(
            width: ceil(min(max(fitting.width, 80), CursorToastView.maxWidth)),
            height: CursorToastView.height
        )
    }

    private func startFollowing() {
        guard followTimer == nil else { return }
        let timer = Timer(timeInterval: Self.followInterval, repeats: true) { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.follow(force: false)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        followTimer = timer
    }

    private func stopFollowingIfEmpty() {
        guard entries.isEmpty else { return }
        followTimer?.invalidate()
        followTimer = nil
        lastMouse = nil
        growsDown = nil
    }

    /// The column's resting positions for the current mouse (excluding sliding).
    private func targetOrigins() -> [CGPoint] {
        let mouse = NSEvent.mouseLocation
        // Stack within the visible area so as to avoid the menu bar and Dock.
        let bounds = ScreenLocator.screen(containing: mouse)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let stack = PanelGeometry.cursorStack(
            mouse: mouse,
            sizes: entries.map(\.panel.frame.size),
            bounds: bounds,
            previousGrowsDown: growsDown,
            returnDownHeight: Self.fullColumnHeight
        )
        growsDown = stack.growsDown
        return stack.origins
    }

    /// The position currently drawn on screen (the intermediate position if sliding).
    private func currentOrigins() -> [ObjectIdentifier: CGPoint] {
        Dictionary(uniqueKeysWithValues: entries.map { (ObjectIdentifier($0), $0.panel.frame.origin) })
    }

    /// Makes already visible toasts slide from where they are drawn to their new places over 0.2 seconds after delay.
    /// With Reduce Motion they do not slide but move in one go when delay ends (at once if delay is 0). True if any toast moved.
    @discardableResult
    private func startSlides(from before: [ObjectIdentifier: CGPoint], to targets: [CGPoint], delay: TimeInterval = 0) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        var moved = false
        for (entry, target) in zip(entries, targets) {
            guard let old = before[ObjectIdentifier(entry)] else { continue }
            let delta = CGVector(dx: old.x - target.x, dy: old.y - target.y)
            if abs(delta.dx) < 0.5 && abs(delta.dy) < 0.5 {
                entry.slideFrom = .zero
                continue
            }
            moved = true
            // A slide still waiting to start (while the leaving card is disappearing) keeps its start time.
            let waitingUntil = entry.slideFrom != .zero && entry.slideStart > now ? entry.slideStart : 0
            let start = max(now + delay, waitingUntil)
            if reduceMotion && start <= now {
                entry.slideFrom = .zero
            } else {
                entry.slideFrom = delta
                entry.slideStart = start
            }
        }
        return moved
    }

    /// The time the slide ends. With Reduce Motion, the time of the one-go move.
    private func slideEnd(of entry: Entry) -> TimeInterval {
        entry.slideStart + (reduceMotion ? 0 : Self.slideDuration)
    }

    /// The time all current (or waiting) slides end. 0 if none.
    private func slidesEnd() -> TimeInterval {
        entries.filter { $0.slideFrom != .zero }.map(slideEnd(of:)).max() ?? 0
    }

    private var isSliding: Bool {
        slidesEnd() > ProcessInfo.processInfo.systemUptime
    }

    private func follow(force: Bool) {
        guard !entries.isEmpty else { return }
        let mouse = NSEvent.mouseLocation
        // While sliding, draw on every tick even if the mouse is still.
        if !force, !isSliding, let lastMouse, lastMouse == mouse { return }
        lastMouse = mouse
        // When the mouse reaches the bottom/top edge of the screen and the column flips to the other side of the cursor, slide across instead of teleporting.
        let wasDown = growsDown
        let before = currentOrigins()
        let targets = targetOrigins()
        if let wasDown, wasDown != growsDown {
            startSlides(from: before, to: targets)
        }
        layout(targets: targets)
    }

    private func layout(targets: [CGPoint]) {
        let now = ProcessInfo.processInfo.systemUptime
        for (entry, target) in zip(entries, targets) {
            var origin = target
            if entry.slideFrom != .zero {
                // Reduce Motion: stay in place until the start time, then move in one go.
                let progress = reduceMotion
                    ? (now >= entry.slideStart ? 1 : 0)
                    : min(1, max(0, (now - entry.slideStart) / Self.slideDuration))
                if progress >= 1 {
                    entry.slideFrom = .zero
                } else {
                    // ease-in-out (cubic): starts slowly, fast in the middle and slows again at the end. ease-out looked like a hurried start.
                    let eased = progress < 0.5 ? 4 * pow(progress, 3) : 1 - pow(-2 * progress + 2, 3) / 2
                    let remaining = 1 - eased
                    origin.x += entry.slideFrom.dx * remaining
                    origin.y += entry.slideFrom.dy * remaining
                }
            }
            entry.panel.setFrameOrigin(NSPoint(x: origin.x.rounded(), y: origin.y.rounded()))
        }
    }

    private func restartLifeTimer(for entry: Entry) {
        entry.lifeTimer?.invalidate()
        // HTTP input rejects an indefinite cursor. Guard with the default so that an internal request cannot stay forever by mistake either.
        let interval = entry.item.request.autoDismissInterval(for: .cursor)
            ?? DisplayRouting.autoDismissInterval(kind: entry.item.request.kind, style: .cursor)
        let id = entry.item.id
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.expire(id: id)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        entry.lifeTimer = timer
        entry.lifeStart = ProcessInfo.processInfo.systemUptime
        entry.lifeDuration = interval
        syncRing(of: entry)
    }

    /// Sets the toast's time ring to the same numbers as the lifetime timer. Called each time the lifetime restarts, so they never drift.
    private func syncRing(of entry: Entry) {
        let ring = BoardTimeRing.countdown(
            cardID: entry.item.id,
            startedAt: entry.lifeStart,
            duration: entry.lifeDuration,
            now: ProcessInfo.processInfo.systemUptime
        )
        entry.view.syncRing(ring, kind: entry.item.request.kind, reduceMotion: reduceMotion)
    }

    /// Its time is up, or it is being taken away early.
    func expire(id: UUID) {
        guard let index = entries.firstIndex(where: { $0.item.id == id }) else { return }
        remove(at: index)
        onFinished?(id)
    }

    /// Takes one out of the column, fades it out and makes the rest slide to fill the slot. Does not call onFinished.
    private func remove(at index: Int) {
        let entry = entries[index]
        entry.lifeTimer?.invalidate()
        entry.lifeTimer = nil

        // Remember the on-screen positions before removal and start sliding from the difference with the new places.
        // When the rest move into this slot, this card disappears quickly and the incoming ones wait a little before moving.
        // That way the leaving card and the incoming card do not look overlapped.
        let before = currentOrigins()
        entries.remove(at: index)
        var othersMove = false
        if !entries.isEmpty {
            let targets = targetOrigins()
            let delay = reduceMotion ? Self.quickFadeOut : Self.closeGapDelay
            othersMove = startSlides(from: before, to: targets, delay: delay)
            lastMouse = nil
            layout(targets: targets)
        }
        stopFollowingIfEmpty()

        let panel = entry.panel
        let key = ObjectIdentifier(panel)
        fadingPanels[key] = panel
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = othersMove ? Self.quickFadeOut : Self.fadeOut
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
            if !reduceMotion {
                var origin = panel.frame.origin
                origin.x += Self.leaveDrift
                panel.animator().setFrameOrigin(origin)
            }
        }, completionHandler: { [weak self] in
            let owner = self
            MainActor.assumeIsolated {
                panel.orderOut(nil)
                owner?.fadingPanels[key] = nil
            }
        })
    }
}
