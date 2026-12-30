import AppKit
import NotifierCore

/// Draws the banner area on one screen. BannerAreaController keeps one per screen and passes each the same snapshot.
/// One panel per card (a FloatingPanel that does not take focus); the rear card strips, "N more" line, "+N more" pill and "Missed N" pill are each panels too.
/// Split up because putting everything in one panel made the empty space between cards block clicks to the apps below.
/// Board state (group expansion, combined mouse over the feed) is held by BannerAreaController. Everything pressed here is sent to its callbacks.
@MainActor
final class BannerAreaRenderer {
    /// The id of the screen drawn on (ScreenDescriptor.id). When the pinned screen changes, BannerAreaController hands this renderer to the new screen and changes it.
    var screenID: String

    /// A person closed a card (Close, swipe to dismiss).
    var onClose: ((UUID) -> Void)?
    /// A card or Open was pressed (a single-notification card with a link).
    var onOpen: ((UUID) -> Void)?
    var onSnooze: ((UUID) -> Void)?
    /// The mouse over this screen's feed pile changed (read with feedHover). Combining screens is BannerAreaController's job.
    var onFeedHoverChange: (() -> Void)?
    /// A group card was pressed. Expansion must change on all screens together, so BannerAreaController decides.
    var onToggleGroup: ((UUID) -> Void)?
    /// The top area's "N more" or "Show less" was pressed.
    var onDecideMore: (() -> Void)?
    /// The "Missed N" pill was pressed.
    var onMissedPill: (() -> Void)?
    /// The "+N more" or "Show less" pill was pressed.
    var onToggleFeedExpanded: (() -> Void)?
    /// A button on a question card was pressed (card id, button id).
    var onAnswer: ((UUID, String) -> Void)?

    private static let slideDistance: CGFloat = 14
    /// The time to come from a strip to the front, and to change places in the expanded list.
    private static let promoteDuration: TimeInterval = 0.25

    /// Where a new card panel starts from.
    private enum Entrance: Equatable {
        /// A newly arrived card. Appears coming slightly down from above.
        case fresh
        /// A card that was in a rear strip. Grows from that strip's position, size and opacity up to the front.
        case peek(frame: CGRect, alpha: CGFloat, scale: CGFloat)
        /// A card that was behind "+N more". Pushed up into place from below.
        case below
    }

    private final class CardSlot {
        let id: UUID
        let panel: FloatingPanel
        let card: BannerCardView
        let container: NSView
        var content: BoardCard.Content
        var expanded: Bool
        var zone: BoardZone
        var height: CGFloat = 0
        var restingFrame: NSRect?

        init(id: UUID, panel: FloatingPanel, card: BannerCardView, container: NSView,
             content: BoardCard.Content, expanded: Bool, zone: BoardZone) {
            self.id = id
            self.panel = panel
            self.card = card
            self.container = container
            self.content = content
            self.expanded = expanded
            self.zone = zone
        }
    }

    private var slots: [UUID: CardSlot] = [:]
    private var peekPanels: [FloatingPanel] = []
    private var footer: PillPanel?
    private var decideMore: PillPanel?
    private var missed: PillPanel?
    /// Expanded group cards. BannerAreaController passes them on each draw.
    private var expandedGroups: Set<UUID> = []
    /// Cards swiped away and the direction swiped. As they disappear they slide that way and fade.
    private var swipedAway: [UUID: SwipeDirection] = [:]
    /// Holds on to panels that are fading out until they finish.
    private var fadingPanels: [ObjectIdentifier: NSPanel] = [:]
    private var lastSnapshot: BoardSnapshot?
    /// The strip positions since the last draw (from one card back). The starting position of a card coming up from a strip.
    private var lastPeekFrames: [CGRect] = []
    /// Whether the mouse is over this screen's feed pile (cards, strips, "+N more").
    private(set) var feedHover = false
    private var hoverCheck: DispatchWorkItem?
    private var hoverWatch: Timer?
    /// Redraws the question cards' seconds left and the 500ms unlock every second (every 0.25 seconds while locked).
    private var questionTicker: Timer?
    /// When only questions expiring far off exist, a timer that wakes once when the seconds left should start showing (61 seconds before expiry).
    private var questionTickStart: Timer?

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    init(screenID: String) {
        self.screenID = screenID
    }

    // MARK: - Drawing

    /// elapsed: seconds passed since the snapshot was received. 0 for a new snapshot; for a redraw, the time in between.
    /// visibleFrame: this screen's visibleFrame. expandedGroups: expanded group cards (common to all screens).
    /// Placement (Position, margins) uses the same setting on every screen, fitted to this screen's size.
    func draw(_ snapshot: BoardSnapshot, showsMissedPill: Bool, elapsed: TimeInterval,
              visibleFrame: NSRect, expandedGroups: Set<UUID>) {
        self.expandedGroups = expandedGroups
        // Cards that were behind a strip or "+N more" last time. If fully visible for the first time now, they have come to the front rather than newly arrived.
        let previousQueued = lastSnapshot?.feedQueuedIDs ?? []
        let previousPeekFrames = lastPeekFrames
        lastSnapshot = snapshot

        let visibleCards = snapshot.decideVisible + snapshot.feedVisible
        let visibleIDs = Set(visibleCards.map(\.id))
        /// Panels of feed cards that are leaving. A rising card is put beneath them (so the leaving card goes from on top and the card behind is revealed).
        var leavingFeedPanel: NSPanel?
        for (id, slot) in slots where !visibleIDs.contains(id) {
            slots[id] = nil
            if slot.zone == .feed, slot.restingFrame != nil { leavingFeedPanel = slot.panel }
            retire(slot.panel, slide: swipedAway.removeValue(forKey: id))
        }

        if visibleCards.isEmpty && !showsMissedPill {
            updateQuestionTicker()
            retireChrome()
            lastPeekFrames = []
            setFeedHover(false)
            return
        }

        let width = BannerAreaLayout.cardWidth(screenWidth: visibleFrame.width)
        let settings = SettingsStore.shared.effective
        let position = settings.position.value
        let topOffset = CGFloat(settings.topOffset.value)
        let sideOffset = CGFloat(settings.sideOffset.value)

        let cardLayout = settings.cardLayout.value
        let ensure: (BoardCard) -> CardSlot = { card in
            // Whether time is shown decides the height of some cards, so it is settled before measuring.
            let timed = card.question.map { $0.timeRing(now: Date()) != nil } ?? (snapshot.feedTimeRing?.cardID == card.id)
            return self.ensureSlot(card, width: width, layout: cardLayout, timed: timed)
        }
        var decideSlots = snapshot.decideVisible.map(ensure)
        let feedSlots = snapshot.feedVisible.map(ensure)
        // Cards showing through behind are also counted in "+N more". With only two there was no pill and no way to expand (changed 2026-12-24).
        let hiddenBehind = snapshot.hovering ? snapshot.moreCount : snapshot.moreCount + snapshot.peekCount
        let footerText = Self.footerText(more: hiddenBehind, new: snapshot.newCount, expanded: snapshot.hovering)
        // Top area cards that exceed the screen height are folded. The front feed card must not be pushed off screen with its time passing unseen.
        let fit = BannerAreaLayout.decideFitCount(
            visibleFrame: visibleFrame,
            cardWidth: width,
            decideHeights: decideSlots.map(\.height),
            feedHeights: feedSlots.map(\.height),
            peekCount: snapshot.peekCount,
            footer: footerText != nil,
            topOffset: topOffset
        )
        let overflowSlots = decideSlots.dropFirst(fit)
        for slot in overflowSlots {
            slots[slot.id] = nil
            if slot.restingFrame != nil {
                retire(slot.panel, slide: nil)
            } else {
                slot.panel.orderOut(nil)
            }
        }
        decideSlots = Array(decideSlots.prefix(fit))
        let decideHidden = snapshot.decideHiddenCount + overflowSlots.count
        let decideRow = decideHidden > 0 || (snapshot.decideShowsAll && snapshot.decideVisible.count > 2)

        let layout = BannerAreaLayout.compute(.init(
            visibleFrame: visibleFrame,
            cardWidth: width,
            decideHeights: decideSlots.map(\.height),
            decideMoreRow: decideRow,
            feedHeights: feedSlots.map(\.height),
            peekCount: snapshot.peekCount,
            footer: footerText != nil,
            missedPill: showsMissedPill && visibleCards.isEmpty,
            anchor: position,
            topOffset: topOffset,
            sideOffset: sideOffset
        ))

        for (slot, frame) in zip(decideSlots, layout.decide) { place(slot, frame: frame) }
        // A card rising from a strip replaces that strip panel. Clear the strip panel at once and the remaining strips move forward one place.
        var consumedPeekLevels = IndexSet()
        // The reference panel for placing the rising card. Below the leaving card if any, otherwise (expanded with "+N more") below the front card that stays.
        // Cards rising after it go below the card that rose just before. They must unfold from behind, not cover the card in front.
        var anchor: NSPanel? = leavingFeedPanel ?? feedSlots.first.flatMap { $0.restingFrame != nil ? $0.panel : nil }
        for (slot, frame) in zip(feedSlots, layout.feed) {
            var entrance = Entrance.fresh
            if slot.restingFrame == nil, let index = previousQueued.firstIndex(of: slot.id) {
                if index < previousPeekFrames.count, index < BannerAreaLayout.peekScales.count {
                    entrance = .peek(frame: previousPeekFrames[index], alpha: BannerAreaLayout.peekOpacities[index],
                                     scale: BannerAreaLayout.peekScales[index])
                    consumedPeekLevels.insert(index)
                } else {
                    entrance = .below
                }
            }
            place(slot, frame: frame, entrance: entrance, below: anchor)
            if entrance != .fresh { anchor = slot.panel }
        }
        for level in consumedPeekLevels.reversed() where level < peekPanels.count {
            let panel = peekPanels.remove(at: level)
            // With Reduce Motion the new card fades in, so the strip must fade out too for them to cross over.
            if reduceMotion { retire(panel, slide: nil) } else { panel.orderOut(nil) }
        }
        layoutPeeks(layout.peeks, front: feedSlots.first?.panel)
        syncTimeRings(snapshot, elapsed: elapsed)

        if decideRow, let frame = layout.decideMore {
            let text: String
            if snapshot.decideShowsAll {
                text = decideHidden > 0 ? "Show less (\(decideHidden) more)" : "Show less"
            } else {
                text = "\(decideHidden) more"
            }
            decideMore = showPill(decideMore, text: text, frame: frame, clickable: true) { [weak self] in
                self?.onDecideMore?()
            }
        } else {
            retirePill(&decideMore)
        }

        if let footerText, let frame = layout.footer {
            // Pressing "+N more" expands and pressing "Show less" collapses (decided 2026-12-23: click, not mouse hover).
            // While the mouse is over the pill, only time pauses, as over a card.
            footer = showPill(footer, text: footerText, frame: frame, clickable: true) { [weak self] in
                self?.onToggleFeedExpanded?()
            }
            footer?.onHoverChange = { [weak self] inside in self?.feedHoverChanged(inside) }
        } else {
            retirePill(&footer)
        }

        if let frame = layout.missedPill {
            missed = showPill(missed, text: "● Missed \(snapshot.missedCount)", frame: frame, clickable: true) { [weak self] in
                self?.onMissedPill?()
            }
            missed?.contentView?.setAccessibilityLabel("Missed \(snapshot.missedCount) notifications. Click to show them again.")
        } else {
            retirePill(&missed)
        }

        if snapshot.feedVisible.isEmpty { setFeedHover(false) }
        updateQuestionTicker()
    }

    static func footerText(more: Int, new: Int, expanded: Bool = false) -> String? {
        var parts: [String] = []
        // While expanded, only "Show less". Showing "+N more" with it looks as if there is still more (changed 2026-12-23).
        if expanded {
            return more > 0 ? "Show less (\(more) not shown)" : "Show less"
        }
        if more > 0 { parts.append("+\(more) more") }
        if new > 0 { parts.append("\(new) new") }
        return parts.isEmpty ? nil : parts.joined(separator: "   ")
    }

    // MARK: - Card panels

    private func ensureSlot(_ card: BoardCard, width: CGFloat, layout: CardLayout, timed: Bool) -> CardSlot {
        let expanded = expandedGroups.contains(card.id)
        if let slot = slots[card.id], slot.card.width == width {
            if slot.content != card.content || slot.expanded != expanded
                || slot.card.layout != layout || slot.card.isTimed != timed {
                slot.content = card.content
                slot.expanded = expanded
                slot.card.layout = layout
                slot.card.apply(card.content, expanded: expanded, timed: timed)
                slot.height = measure(slot)
            }
            slot.zone = card.zone
            return slot
        }
        if let old = slots[card.id] {
            retire(old.panel, slide: nil)
        }

        let view = BannerCardView(width: width, layout: layout)
        view.apply(card.content, expanded: expanded, timed: timed)
        let container = NSView()
        container.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            view.topAnchor.constraint(equalTo: container.topAnchor),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        container.layoutSubtreeIfNeeded()
        let size = NSSize(width: width, height: ceil(view.fittingSize.height))
        let panel = FloatingPanel(size: size)
        panel.contentView = container
        panel.setContentSize(size)

        let slot = CardSlot(id: card.id, panel: panel, card: view, container: container,
                            content: card.content, expanded: expanded, zone: card.zone)
        slot.height = size.height
        wire(slot)
        slots[card.id] = slot
        return slot
    }

    private func updateQuestionTicker() {
        let needs = slots.values.contains { $0.card.needsQuestionTick }
        if !needs {
            questionTicker?.invalidate()
            questionTicker = nil
            scheduleQuestionTickStart()
            return
        }
        questionTickStart?.invalidate()
        questionTickStart = nil
        guard questionTicker == nil else { return }
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = Date()
                for slot in self.slots.values { slot.card.tickQuestion(now: now) }
                self.updateQuestionTicker()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        questionTicker = timer
    }

    /// If there are only open questions expiring more than 61 seconds away, the clock is not run; it wakes once at the earliest "start showing seconds left" time.
    /// render is called only when something else happens, so without this the seconds left would never appear when just one question is showing.
    private func scheduleQuestionTickStart() {
        questionTickStart?.invalidate()
        questionTickStart = nil
        guard let startsAt = slots.values.compactMap({ $0.card.questionTickStartsAt }).min() else { return }
        let timer = Timer(timeInterval: max(0.05, startsAt.timeIntervalSinceNow), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.questionTickStart = nil
                let now = Date()
                for slot in self.slots.values { slot.card.tickQuestion(now: now) }
                self.updateQuestionTicker()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        questionTickStart = timer
    }

    private func measure(_ slot: CardSlot) -> CGFloat {
        slot.container.layoutSubtreeIfNeeded()
        return ceil(slot.card.fittingSize.height)
    }

    /// A new panel appears coming slightly down from above (just fading with Reduce Motion); existing panels move to their new places.
    /// A card rising from a strip or from behind "+N more" rises from there according to entrance (just fading with Reduce Motion).
    private func place(_ slot: CardSlot, frame: NSRect, entrance: Entrance = .fresh, below anchor: NSPanel? = nil) {
        let panel = slot.panel
        let isNew = slot.restingFrame == nil
        slot.restingFrame = frame
        if isNew, !reduceMotion, entrance != .fresh {
            promote(slot, to: frame, entrance: entrance, below: anchor)
            return
        }
        if isNew {
            let start = reduceMotion ? frame : frame.offsetBy(dx: 0, dy: Self.slideDistance)
            panel.setFrame(start, display: false)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            panel.invalidateShadow()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = reduceMotion ? 0.2 : 0.28
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                if !reduceMotion { panel.animator().setFrame(frame, display: true) }
                panel.animator().alphaValue = 1
            }
            return
        }
        guard panel.frame != frame else { return }
        if reduceMotion {
            panel.setFrame(frame, display: true)
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Self.promoteDuration
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(frame, display: true)
            }
        }
        panel.invalidateShadow()
    }

    /// Raises a card that was behind to the front (decided 2026-12-23: the feel of the rear card rising, not of a new card appearing).
    /// From a strip: the panel is the same size as at rest, its bottom edge aligned with the strip's bottom edge, and the card picture is shrunk about the bottom centre
    /// by the strip ratio and shown at the strip's opacity; then position, size and opacity move to the resting values together.
    /// From behind "+N more": pushed up into place from below, faded.
    private func promote(_ slot: CardSlot, to frame: NSRect, entrance: Entrance, below anchor: NSPanel?) {
        let panel = slot.panel
        let start: NSRect
        let startAlpha: CGFloat
        switch entrance {
        case .peek(let peek, let alpha, let scale):
            start = NSRect(x: frame.minX, y: peek.minY, width: frame.width, height: frame.height)
            startAlpha = alpha
            animateScale(of: slot.card, from: scale)
        case .below, .fresh:
            start = frame.offsetBy(dx: 0, dy: -Self.slideDistance)
            startAlpha = 0
        }
        panel.setFrame(start, display: false)
        panel.alphaValue = startAlpha
        panel.orderFrontRegardless()
        if let anchor, anchor !== panel, anchor.isVisible {
            panel.order(.below, relativeTo: anchor.windowNumber)
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = Self.promoteDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(frame, display: true)
            panel.animator().alphaValue = 1
        }, completionHandler: {
            MainActor.assumeIsolated { panel.invalidateShadow() }
        })
    }

    /// Grows the card picture from scale to its original size. Anchored at the bottom centre; a translation is added so it is the same wherever the layer anchor is.
    /// The model value is left as it is (no transform) and only an animation is added, so as not to fight the layer values AppKit manages.
    private func animateScale(of view: NSView, from scale: CGFloat) {
        guard let layer = view.layer else { return }
        let bounds = layer.bounds
        let pivot = CGPoint(x: bounds.width * layer.anchorPoint.x, y: bounds.height * layer.anchorPoint.y)
        let target = CGPoint(x: bounds.midX, y: view.isFlipped ? bounds.maxY : bounds.minY)
        let shift = CATransform3DMakeTranslation((1 - scale) * (target.x - pivot.x), (1 - scale) * (target.y - pivot.y), 0)
        let from = CATransform3DConcat(CATransform3DMakeScale(scale, scale, 1), shift)
        let grow = CABasicAnimation(keyPath: "transform")
        grow.fromValue = NSValue(caTransform3D: from)
        grow.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        grow.duration = Self.promoteDuration
        grow.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(grow, forKey: "promote")
    }

    /// Sets each card's time ring. The front feed card uses the board's remaining time, open questions the expiry window. Others are hidden.
    /// Reset on every draw (every board change), so the ring never drifts from the real deadline.
    /// elapsed is the seconds since the snapshot was received. Subtracted only from the running feed ring (a paused ring stays, questions are measured again with now).
    private func syncTimeRings(_ snapshot: BoardSnapshot, elapsed: TimeInterval) {
        let now = Date()
        let motion = reduceMotion
        var feedRing = snapshot.feedTimeRing
        if elapsed > 0, var ring = feedRing, ring.isRunning {
            ring.remaining = max(0, ring.remaining - elapsed)
            feedRing = ring
        }
        for slot in slots.values {
            let ring: BoardTimeRing?
            switch slot.content {
            case .question(let question):
                ring = question.timeRing(now: now)
            case .single, .group:
                ring = feedRing?.cardID == slot.id ? feedRing : nil
            }
            slot.card.syncTimeRing(ring, kind: Self.kind(of: slot.content), reduceMotion: motion)
        }
    }

    private static func kind(of content: BoardCard.Content) -> NotifyKind {
        switch content {
        case .single(let item): return item.request.kind
        case .group(let group): return group.worstKind
        case .question(let question): return question.item.request.kind
        }
    }

    private func wire(_ slot: CardSlot) {
        let id = slot.id
        let card = slot.card
        card.onClose = { [weak self] in self?.onClose?(id) }
        card.onOpen = { [weak self] in self?.onOpen?(id) }
        card.onCardClick = { [weak self] in
            guard let self else { return }
            if case .group = self.slots[id]?.content {
                // Pressing a group card expands and collapses its list. BannerAreaController decides and redraws, so all screens expand together.
                self.onToggleGroup?(id)
            } else {
                self.onOpen?(id)
            }
        }
        card.onSnooze = { [weak self] in self?.onSnooze?(id) }
        card.onAnswer = { [weak self] buttonID in self?.onAnswer?(id, buttonID) }
        card.onHoverChange = { [weak self] inside in
            guard let self, self.slots[id]?.zone == .feed else { return }
            self.feedHoverChanged(inside)
        }
        card.onSwipeChanged = { [weak self] travel, direction in
            guard let self, let slot = self.slots[id], let rest = slot.restingFrame else { return }
            // If swiping starts again while returning, stop the return.
            self.springTimers[id]?.invalidate()
            self.springTimers[id] = nil
            if slot.zone == .feed { self.feedHoverChanged(true) }
            // Scrolls go only to the window under the cursor. Limit the follow distance so the card's trailing edge (opposite the swipe) does not pass the cursor.
            let cursor = NSEvent.mouseLocation
            let cap: CGFloat
            switch direction {
            case .right: cap = max(0, cursor.x - rest.minX - 10)
            case .left: cap = max(0, rest.maxX - cursor.x - 10)
            case .up: cap = max(0, cursor.y - rest.minY - 10)
            }
            let offset = min(travel * 0.6, cap)
            var origin = rest.origin
            switch direction {
            case .right: origin.x += offset
            case .left: origin.x -= offset
            case .up: origin.y += offset
            }
            slot.panel.setFrameOrigin(origin)
            slot.panel.alphaValue = max(0.35, 1 - travel / 160)
        }
        card.onSwipeEnded = { [weak self] dismiss, direction in
            guard let self, let slot = self.slots[id], slot.restingFrame != nil else { return }
            if dismiss {
                self.swipedAway[id] = direction
                self.onClose?(id)
            } else {
                // The window position animation (animator) does not run right after a trackpad gesture, so at the end it jumped into place (2026-12-24).
                // So move it directly frame by frame: 0.28 seconds ease-out.
                self.springBack(slot.panel, id: id)
            }
        }
    }

    /// Smoothly returns a half-swiped card from where it is to rest. Moved by a 60Hz timer instead of a window animation.
    private var springTimers: [UUID: Timer] = [:]
    private func springBack(_ panel: NSPanel, id: UUID) {
        springTimers[id]?.invalidate()
        let from = panel.frame.origin
        let fromAlpha = panel.alphaValue
        let duration: TimeInterval = reduceMotion ? 0 : 0.28
        let start = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard self.slots[id]?.panel === panel, let rest = self.slots[id]?.restingFrame else {
                    self.springTimers[id]?.invalidate()
                    self.springTimers[id] = nil
                    return
                }
                let t = duration == 0 ? 1 : min(1, (ProcessInfo.processInfo.systemUptime - start) / duration)
                let eased = 1 - pow(1 - t, 3)
                let x = from.x + (rest.origin.x - from.x) * eased
                let y = from.y + (rest.origin.y - from.y) * eased
                panel.setFrameOrigin(NSPoint(x: x.rounded(), y: y.rounded()))
                panel.alphaValue = fromAlpha + (1 - fromAlpha) * eased
                if t >= 1 {
                    self.springTimers[id]?.invalidate()
                    self.springTimers[id] = nil
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        springTimers[id] = timer
    }

    // MARK: - Rear card strips

    private func layoutPeeks(_ frames: [CGRect], front: FloatingPanel?) {
        while peekPanels.count > frames.count {
            retire(peekPanels.removeLast(), slide: nil)
        }
        var above = front
        for (level, frame) in frames.enumerated() {
            let panel: FloatingPanel
            if level < peekPanels.count {
                panel = peekPanels[level]
                if panel.frame != frame {
                    if reduceMotion {
                        panel.setFrame(frame, display: true)
                    } else {
                        // When the front card rises, the rear strips also move forward one place in the same time.
                        NSAnimationContext.runAnimationGroup { context in
                            context.duration = Self.promoteDuration
                            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                            panel.animator().setFrame(frame, display: true)
                        }
                    }
                }
                Self.setPeekCornerRadius(panel, level: level)
            } else {
                panel = FloatingPanel(size: frame.size)
                panel.ignoresMouseEvents = true
                let blank = NSView()
                let background = GlassBackground.make(cornerRadius: BannerCardView.cornerRadius * BannerAreaLayout.peekScales[level],
                                                      content: blank)
                background.translatesAutoresizingMaskIntoConstraints = true
                background.autoresizingMask = [.width, .height]
                let host = NSView(frame: NSRect(origin: .zero, size: frame.size))
                background.frame = host.bounds
                host.addSubview(background)
                panel.contentView = host
                panel.setFrame(frame, display: false)
                panel.alphaValue = 0
                peekPanels.append(panel)
            }
            if let above {
                panel.order(.below, relativeTo: above.windowNumber)
            } else {
                panel.orderFrontRegardless()
            }
            let target = BannerAreaLayout.peekOpacities[level]
            if abs(panel.alphaValue - target) > 0.01 {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = Self.promoteDuration
                    panel.animator().alphaValue = target
                }
            }
            above = panel
        }
        lastPeekFrames = frames
    }

    /// A strip moved forward one place changes to the corners matching that place's size ratio (for a glass background. Other backgrounds differ by about 1pt and are left).
    private static func setPeekCornerRadius(_ panel: NSPanel, level: Int) {
        guard let glass = panel.contentView?.subviews.first as? NSGlassEffectView else { return }
        let radius = BannerCardView.cornerRadius * BannerAreaLayout.peekScales[level]
        if glass.cornerRadius != radius { glass.cornerRadius = radius }
    }

    // MARK: - Pills

    private func showPill(_ existing: PillPanel?, text: String, frame: CGRect, clickable: Bool,
                          action: (() -> Void)?) -> PillPanel {
        let pill: PillPanel
        if let existing {
            pill = existing
        } else {
            pill = PillPanel(clickable: clickable)
            pill.setFrame(frame, display: false)
            pill.alphaValue = 0
            pill.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                pill.animator().alphaValue = 1
            }
        }
        pill.onClick = action
        pill.setText(text)
        if pill.frame != frame {
            // So the pill alone does not teleport when cards move up, a visible pill always slides across (changed 2026-12-23).
            if existing != nil, !reduceMotion {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = Self.promoteDuration
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    pill.animator().setFrame(frame, display: true)
                }
            } else {
                pill.setFrame(frame, display: true)
            }
        }
        return pill
    }

    private func retirePill(_ pill: inout PillPanel?) {
        guard let panel = pill else { return }
        pill = nil
        retire(panel, slide: nil)
    }

    private func retireChrome() {
        while let panel = peekPanels.popLast() { retire(panel, slide: nil) }
        retirePill(&decideMore)
        retirePill(&footer)
        retirePill(&missed)
    }

    // MARK: - Mouse over the feed

    /// The mouse may be moving between cards, so leaving is checked again against the mouse position a moment later.
    private func feedHoverChanged(_ inside: Bool) {
        hoverCheck?.cancel()
        hoverCheck = nil
        if inside {
            setFeedHover(true)
            return
        }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.setFeedHover(self.mouseIsOverFeed())
            }
        }
        hoverCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    private func mouseIsOverFeed() -> Bool {
        let mouse = NSEvent.mouseLocation
        var regions = slots.values.filter { $0.zone == .feed }.compactMap(\.restingFrame)
        regions += peekPanels.map(\.frame)
        if let footer { regions.append(footer.frame) }
        return regions.contains { $0.insetBy(dx: -4, dy: -6).contains(mouse) }
    }

    private func setFeedHover(_ hovering: Bool) {
        guard feedHover != hovering else { return }
        feedHover = hovering
        hoverWatch?.invalidate()
        hoverWatch = nil
        if hovering {
            // If a card changes under the mouse, no exit event may arrive. While hovering, check again every 0.5 seconds.
            let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.mouseIsOverFeed() else { return }
                    self.setFeedHover(false)
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            hoverWatch = timer
        }
        onFeedHoverChange?()
    }

    // MARK: - Clearing away

    /// Removes the area from this screen (the screen has gone or the setting picked another). Panels fade away and all clocks stop.
    func tearDown() {
        for slot in slots.values { retire(slot.panel, slide: nil) }
        slots = [:]
        retireChrome()
        lastPeekFrames = []
        lastSnapshot = nil
        for timer in springTimers.values { timer.invalidate() }
        springTimers = [:]
        questionTicker?.invalidate()
        questionTicker = nil
        questionTickStart?.invalidate()
        questionTickStart = nil
        hoverCheck?.cancel()
        hoverCheck = nil
        hoverWatch?.invalidate()
        hoverWatch = nil
        // Report one last time so it drops out of the combination.
        if feedHover {
            feedHover = false
            onFeedHoverChange?()
        }
    }

    /// slide: if swiped away, slides that way as it disappears (just fades with Reduce Motion).
    private func retire(_ panel: NSPanel, slide: SwipeDirection?) {
        let key = ObjectIdentifier(panel)
        fadingPanels[key] = panel
        panel.ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.22
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
            if let slide, !reduceMotion {
                var origin = panel.frame.origin
                switch slide {
                case .right: origin.x += 60
                case .left: origin.x -= 60
                case .up: origin.y += 60
                }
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

/// A small capsule panel ("N more", "+N more", "Missed N"). Does not take focus.
@MainActor
final class PillPanel: FloatingPanel {
    var onClick: (() -> Void)?
    /// When the mouse enters and leaves the pill.
    var onHoverChange: ((Bool) -> Void)?
    private let label = Labels.text(size: 12, weight: .semibold, colour: .labelColor, lines: 1)

    convenience init(clickable: Bool) {
        self.init(size: NSSize(width: 120, height: 26))
        let content = PillContentView()
        content.onClick = { [weak self] in self?.onClick?() }
        content.onHoverChange = { [weak self] inside in self?.onHoverChange?(inside) }
        label.alignment = .center
        let inner = NSView()
        inner.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: inner.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: inner.centerYAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: inner.leadingAnchor, constant: 10),
        ])
        let background = GlassBackground.make(cornerRadius: 13, content: inner)
        content.addSubview(background)
        NSLayoutConstraint.activate([
            background.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            background.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            background.topAnchor.constraint(equalTo: content.topAnchor),
            background.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        contentView = content
        ignoresMouseEvents = !clickable
        hasShadow = true
        content.setAccessibilityRole(clickable ? .button : .staticText)
    }

    func setText(_ text: String) {
        label.stringValue = text
        contentView?.setAccessibilityLabel(text)
    }
}

/// Inside the pill. Pressed like a button gives onClick; pointing hand cursor.
final class PillContentView: NSView {
    var onClick: (() -> Void)?
    var onHoverChange: ((Bool) -> Void)?
    private var mouseDownInside = false
    private var trackingArea: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func mouseDown(with event: NSEvent) { mouseDownInside = true }

    override func mouseUp(with event: NSEvent) {
        defer { mouseDownInside = false }
        guard mouseDownInside, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onClick?()
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return onClick != nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        if onClick != nil { NSCursor.pointingHand.set() }
        onHoverChange?(true)
    }

    override func mouseExited(with event: NSEvent) {
        NSCursor.arrow.set()
        onHoverChange?(false)
    }
}
