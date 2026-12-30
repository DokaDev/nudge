import AppKit
import NotifierCore

/// Banner card. What it says comes from CardContent and how it is arranged from CardLayout; swiping, hovering, the time ring and clicks are the same in both.
/// Pressing anywhere but a button calls onCardClick.
final class BannerCardView: NSView {
    /// Default width. If the screen is narrower than 1280pt, the banner area makes it 360 (BannerAreaLayout.cardWidth).
    static let width: CGFloat = 400
    /// The width of this card.
    let width: CGFloat
    /// The room for the close button (ⓧ) to overhang the card corner. The panel is larger than the card by this much on all sides.
    static let outerMargin: CGFloat = 0
    static var panelWidth: CGFloat { width + outerMargin * 2 }
    static let cornerRadius: CGFloat = 22
    private static let compactIconSize: CGFloat = 38
    private static let splitIconSize: CGFloat = 28
    private static let padding: CGFloat = 16
    private static let gap: CGFloat = 12
    /// Right margin. The slot for the swipe arrow sits inside the content (stuck to the edge it looked outside the card, 2026-12-24).
    private static let trailingPadding: CGFloat = 26

    var onCardClick: (() -> Void)?
    var onOpen: (() -> Void)?
    var onSnooze: (() -> Void)?
    var onClose: (() -> Void)?
    var onHoverChange: ((Bool) -> Void)?
    /// A button on a question card was pressed. The value is the button id.
    var onAnswer: ((String) -> Void)?
    /// Two-finger swipe. The values are the distance the fingers have travelled in the swipe direction (pt) and that direction. The Bool of ended is whether to close.
    var onSwipeChanged: ((CGFloat, SwipeDirection) -> Void)?
    var onSwipeEnded: ((Bool, SwipeDirection) -> Void)?
    /// The distance travelled in the swipe direction (going the other way reduces it).
    private var swipeTravel: CGFloat = 0
    /// The direction of the current swipe. Read from settings when the swipe starts and used until it ends. nil means not swiping.
    private var swipeDirection: SwipeDirection?
    // After changing to swipe right, even a small swipe closed it (changed 2026-12-23). Raise the distance and speed thresholds,
    // and even a quick flick must pass a minimum distance to close.
    static let swipeDismissDistance: CGFloat = 70
    static let swipeDismissVelocity: CGFloat = 14
    static let swipeFlickMinDistance: CGFloat = 30
    private var lastSwipeDelta: CGFloat = 0
    /// Finishing off in case no "swipe ended" arrives after lifting the fingers (a card pushed a little stayed pushed until the mouse moved, 2026-12-23).
    private var swipeEndFallback: DispatchWorkItem?

    /// How the card is arranged. A change takes effect on the next apply, on the same view, so a question's lock and callbacks carry over.
    var layout: CardLayout
    /// Whether the card is showing time running out. The caller decides it before measuring, as it can change the card's height.
    private(set) var isTimed = false
    private var content: CardContent?

    /// What decides the arrangement. The parts are put together again only when this changes.
    private struct Arrangement: Equatable {
        var layout: CardLayout
        var hasFields: Bool
        /// The time left or a question's outcome.
        var hasStatus: Bool
        /// Neither body nor list.
        var titleOnly: Bool
        /// Height of the answer cells of the split layout. 0 for compact.
        var cellsHeight: CGFloat
    }
    private var arrangement: Arrangement?

    private let inner = NSView()
    private var icon = KindIconView(size: BannerCardView.compactIconSize,style: SettingsStore.shared.effective.iconStyle.value)
    private let fieldsView = CardFieldsView()
    private let timeView = CardTimeView()
    /// The timer that updates the number beside the ring every second on cards that are not questions.
    private var feedNumberTimer: Timer?
    private let titleLabel = Labels.text(size: 13, weight: .semibold, colour: .labelColor, lines: 1)
    private let countLabel = Labels.badge()
    private let bodyLabel = Labels.text(size: 13, weight: .regular, colour: .secondaryLabelColor, lines: 2)
    /// The list of lines on a group card (collapsed: up to 3 failure titles, expanded: up to 5 lines).
    private let listLabel = Labels.text(size: 12, weight: .regular, colour: .secondaryLabelColor, lines: BurstGroup.maxRows)
    private lazy var buttonsHost = makeButtonsHost()
    private var cellsHeightConstraint: NSLayoutConstraint?
    /// The edge arrow, visible only on cards that can be swiped to dismiss (mock-up A1, decided 2026-12-24).
    private let swipeHint = SwipeHintView()
    private var hintConstraints: [NSLayoutConstraint] = []
    /// The part of the card whose middle the arrow points out from: the whole card, or the part between strip and cells.
    private weak var hintArea: NSView?

    /// The question currently drawn. Used to redraw the clock (time left) and the 500ms lock.
    private var question: QuestionCard?
    /// When the question first appeared on this card. Buttons are enabled questionLockDelay after this.
    private var questionAppearedAt: Date?
    static let questionLockDelay: TimeInterval = 0.5
    private var cardBackground: NSView?
    private var trackingArea: NSTrackingArea?
    private var mouseDownInside = false

    init(width: CGFloat = BannerCardView.width, layout: CardLayout) {
        self.width = width
        self.layout = layout
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 100))
        translatesAutoresizingMaskIntoConstraints = false
        // The layer is used for the animation that grows the card picture from strip size when it comes to the front.
        wantsLayer = true
        build()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func build() {
        // Only the title has low compression resistance, so when space is short the title truncates first and the time left and ring are not clipped.
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        inner.wantsLayer = true
        inner.layer?.cornerRadius = Self.cornerRadius
        let background = GlassBackground.make(cornerRadius: Self.cornerRadius, content: inner)
        addSubview(background)
        cardBackground = background
        let m = Self.outerMargin
        NSLayoutConstraint.activate([
            background.leadingAnchor.constraint(equalTo: leadingAnchor, constant: m),
            background.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -m),
            background.topAnchor.constraint(equalTo: topAnchor, constant: m),
            background.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -m),
            background.widthAnchor.constraint(equalToConstant: width),
        ])
    }

    // MARK: - Arrangement

    /// Puts the parts together for the current content if anything that decides the arrangement has changed.
    private func arrange(for content: CardContent) {
        var cellsHeight: CGFloat = 0
        if case .cells(let stacked) = buttonShape(for: content) {
            cellsHeight = CardButtonBar.cellsHeight(count: content.buttons.count, stacked: stacked)
        }
        let wanted = Arrangement(layout: layout, hasFields: !content.fields.isEmpty, hasStatus: isTimed || content.outcome != nil,
                                 titleOnly: content.body == nil && content.lines.isEmpty, cellsHeight: cellsHeight)
        guard wanted != arrangement else { return }

        for part in [fieldsView, timeView, titleLabel, countLabel, bodyLabel, listLabel, buttonsHost, swipeHint] as [NSView] {
            part.removeFromSuperview()
            // A stack detaches hidden views, which would leave no common ancestor to constrain them to. apply hides them again afterwards.
            part.isHidden = false
        }
        for leftover in inner.subviews { leftover.removeFromSuperview() }
        if arrangement?.layout != layout {
            icon = KindIconView(size: layout == .compact ? Self.compactIconSize : Self.splitIconSize,
                                style: SettingsStore.shared.effective.iconStyle.value)
            buttonsHost = makeButtonsHost()
        }
        arrangement = wanted
        // The strip and cells reach the card's edges, so they are clipped to its corners.
        inner.layer?.masksToBounds = layout == .split
        timeView.ringFirst = layout == .split && wanted.hasStatus

        switch layout {
        case .compact: arrangeCompact(wanted)
        case .split: arrangeSplit(wanted)
        }
        inner.addSubview(swipeHint)
    }

    /// Icon on the left; named values with the time left, title, body and buttons in one column beside it.
    private func arrangeCompact(_ arrangement: Arrangement) {
        let titleRow = Self.row([titleLabel, countLabel] + (arrangement.hasFields ? [] : [timeView]), alignment: .firstBaseline)
        // macOS rule: buttons at the right end, with the default action furthest right.
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttonRow = Self.row([spacer, buttonsHost], alignment: .centerY)
        buttonRow.spacing = 8

        var rows: [NSView] = [titleRow, bodyLabel, listLabel, buttonRow]
        if arrangement.hasFields { rows.insert(Self.row([fieldsView, timeView], alignment: .centerY), at: 0) }
        let column = Self.column(rows)
        if arrangement.hasFields { column.setCustomSpacing(3, after: rows[0]) }
        // With no body or list, the buttons sat cramped right under the title row.
        if arrangement.titleOnly { column.setCustomSpacing(10, after: titleRow) }
        column.setCustomSpacing(9, after: bodyLabel)
        column.setCustomSpacing(9, after: listLabel)

        inner.addSubview(icon)
        inner.addSubview(column)
        setTextWidth(compactTextWidth)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: inner.leadingAnchor, constant: Self.padding),
            icon.topAnchor.constraint(equalTo: inner.topAnchor, constant: Self.padding),
            icon.bottomAnchor.constraint(lessThanOrEqualTo: inner.bottomAnchor, constant: -Self.padding),

            column.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: Self.gap),
            column.trailingAnchor.constraint(equalTo: inner.trailingAnchor, constant: -Self.trailingPadding),
            column.topAnchor.constraint(equalTo: inner.topAnchor, constant: Self.padding - 2),
            column.bottomAnchor.constraint(equalTo: inner.bottomAnchor, constant: -(Self.padding - 3)),
            timeView.widthAnchor.constraint(lessThanOrEqualTo: column.widthAnchor, multiplier: 0.6),
        ])
        hintArea = inner
    }

    /// A strip with the icon, named values and time left; title and body across the card; the buttons as cells along the bottom.
    /// A strip with nothing but the icon would say nothing, so then the icon stands beside the title and there is no strip.
    private func arrangeSplit(_ arrangement: Arrangement) {
        let hasStrip = arrangement.hasFields || arrangement.hasStatus
        let main = NSView()
        main.translatesAutoresizingMaskIntoConstraints = false
        let column = Self.column([Self.row([titleLabel, countLabel], alignment: .firstBaseline), bodyLabel, listLabel])
        main.addSubview(column)
        inner.addSubview(main)
        inner.addSubview(buttonsHost)

        var constraints: [NSLayoutConstraint] = []
        if hasStrip {
            let strip = CardStripView()
            let lines = Self.column((arrangement.hasFields ? [fieldsView] : []) + (arrangement.hasStatus ? [timeView] : []))
            lines.spacing = 2
            strip.addSubview(icon)
            strip.addSubview(lines)
            inner.addSubview(strip)
            constraints += [
                strip.leadingAnchor.constraint(equalTo: inner.leadingAnchor),
                strip.trailingAnchor.constraint(equalTo: inner.trailingAnchor),
                strip.topAnchor.constraint(equalTo: inner.topAnchor),
                Self.soft(strip.heightAnchor.constraint(equalToConstant: CardStripView.height)),
                icon.leadingAnchor.constraint(equalTo: strip.leadingAnchor, constant: Self.padding),
                icon.centerYAnchor.constraint(equalTo: strip.centerYAnchor),
                lines.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: Self.gap),
                lines.trailingAnchor.constraint(equalTo: strip.trailingAnchor, constant: -Self.padding),
                lines.centerYAnchor.constraint(equalTo: strip.centerYAnchor),
                main.topAnchor.constraint(equalTo: strip.bottomAnchor),
                column.leadingAnchor.constraint(equalTo: main.leadingAnchor, constant: Self.padding),
                column.topAnchor.constraint(equalTo: main.topAnchor, constant: 11),
            ]
        } else {
            main.addSubview(icon)
            constraints += [
                icon.leadingAnchor.constraint(equalTo: main.leadingAnchor, constant: Self.padding),
                icon.topAnchor.constraint(equalTo: main.topAnchor, constant: 14),
                icon.bottomAnchor.constraint(lessThanOrEqualTo: main.bottomAnchor, constant: -14),
                main.topAnchor.constraint(equalTo: inner.topAnchor),
                column.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: Self.gap),
                // A lone title lines up with the middle of the icon.
                arrangement.titleOnly
                    ? column.centerYAnchor.constraint(equalTo: icon.centerYAnchor)
                    : column.topAnchor.constraint(equalTo: main.topAnchor, constant: 11),
            ]
        }
        setTextWidth(width - Self.padding - Self.trailingPadding - (hasStrip ? 0 : Self.splitIconSize + Self.gap))
        constraints += [
            column.trailingAnchor.constraint(equalTo: main.trailingAnchor, constant: -Self.trailingPadding),
            column.bottomAnchor.constraint(lessThanOrEqualTo: main.bottomAnchor, constant: -13),
            Self.soft(main.heightAnchor.constraint(equalToConstant: 0), .fittingSizeCompression),
            main.leadingAnchor.constraint(equalTo: inner.leadingAnchor),
            main.trailingAnchor.constraint(equalTo: inner.trailingAnchor),
            main.bottomAnchor.constraint(equalTo: buttonsHost.topAnchor),
            buttonsHost.leadingAnchor.constraint(equalTo: inner.leadingAnchor),
            buttonsHost.trailingAnchor.constraint(equalTo: inner.trailingAnchor),
            buttonsHost.bottomAnchor.constraint(equalTo: inner.bottomAnchor),
        ]
        // This one belongs to the buttons themselves, so unlike the others it does not go when they are taken out of the card.
        cellsHeightConstraint?.isActive = false
        let height = Self.soft(buttonsHost.heightAnchor.constraint(equalToConstant: arrangement.cellsHeight))
        cellsHeightConstraint = height
        constraints.append(height)
        NSLayoutConstraint.activate(constraints)
        hintArea = main
    }

    /// The width of the column beside the icon in the compact layout.
    private var compactTextWidth: CGFloat { width - Self.padding - Self.compactIconSize - Self.gap - Self.trailingPadding }

    private func setTextWidth(_ width: CGFloat) {
        bodyLabel.preferredMaxLayoutWidth = width
        listLabel.preferredMaxLayoutWidth = width
    }

    /// While the panel is still growing to a new height, fixed heights must give way instead of conflicting.
    private static func soft(_ constraint: NSLayoutConstraint, _ priority: NSLayoutConstraint.Priority = .init(999)) -> NSLayoutConstraint {
        constraint.priority = priority
        return constraint
    }

    private static func row(_ views: [NSView], alignment: NSLayoutConstraint.Attribute) -> NSStackView {
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.alignment = alignment
        row.distribution = .fill
        row.spacing = 6
        row.detachesHiddenViews = true
        row.translatesAutoresizingMaskIntoConstraints = false
        return row
    }

    /// Lines stacked at the left-hand edge, each as wide as the column.
    private static func column(_ rows: [NSView]) -> NSStackView {
        let column = NSStackView(views: rows)
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 4
        column.detachesHiddenViews = true
        column.translatesAutoresizingMaskIntoConstraints = false
        for row in rows {
            // The time left hugs its text at the left-hand end instead of filling the line.
            let width = row is CardTimeView
                ? row.widthAnchor.constraint(lessThanOrEqualTo: column.widthAnchor)
                : row.widthAnchor.constraint(equalTo: column.widthAnchor)
            width.isActive = true
        }
        return column
    }

    // MARK: - Content

    /// Sets the content. expanded only matters to a group card. timed: whether a time ring will be shown (syncTimeRing).
    /// A question's buttons are disabled for the first 500ms. It has no close or swipe while open.
    func apply(_ content: BoardCard.Content, expanded: Bool = false, timed: Bool = false) {
        let card = CardContent(content, expanded: expanded)
        self.content = card
        isTimed = timed
        if case .question(let question) = content {
            if self.question?.item.id != question.item.id {
                questionAppearedAt = Date()
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.questionLockDelay + 0.02) { [weak self] in
                    self?.tickQuestion(now: Date())
                }
            }
            self.question = question
        } else {
            question = nil
            questionAppearedAt = nil
        }

        arrange(for: card)
        icon.apply(KindAppearance.of(card.kind), icon: card.icon)
        titleLabel.stringValue = card.title
        countLabel.stringValue = card.count.map { "×\($0)" } ?? ""
        countLabel.isHidden = card.count == nil
        bodyLabel.stringValue = card.body ?? ""
        bodyLabel.isHidden = card.body == nil
        listLabel.stringValue = card.lines.joined(separator: "\n")
        listLabel.isHidden = card.lines.isEmpty
        fieldsView.fields = card.fields
        if let outcome = card.outcome { timeView.show(outcome: outcome) } else if !timed { timeView.clear() }
        toolTip = card.toolTip
        setAccessibilityLabel(card.accessibilityLabel)
        updateSwipeHint()
        updateButtons(now: Date())
        tickQuestion(now: Date())
    }

    /// Sets the time ring and the time left beside it. Hidden if ring is nil (cards with no time limit, cards not at the front).
    func syncTimeRing(_ ring: BoardTimeRing?, kind: NotifyKind, reduceMotion: Bool) {
        let colour = KindAppearance.of(kind).tint.colour
        timeView.ring.sync(ring, colour: colour, reduceMotion: reduceMotion)
        feedNumberTimer?.invalidate()
        feedNumberTimer = nil
        // For questions tickQuestion handles the number.
        guard question == nil else { return }
        guard let ring else {
            timeView.clear()
            return
        }
        let start = ProcessInfo.processInfo.systemUptime
        let update: @MainActor () -> Void = { [weak self] in
            let elapsed = ring.isRunning ? ProcessInfo.processInfo.systemUptime - start : 0
            self?.timeView.show(CardTime(remaining: ring.remaining - elapsed), urgentColour: colour)
        }
        update()
        guard ring.isRunning else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { _ in MainActor.assumeIsolated { update() } }
        RunLoop.main.add(timer, forMode: .common)
        feedNumberTimer = timer
    }

    /// Redraws the question card's time left and button enabling for the current time. The banner area calls it every second.
    func tickQuestion(now: Date) {
        guard let question else { return }
        if let time = question.timeLeft(now: now) {
            timeView.show(time, urgentColour: KindAppearance.of(question.item.request.kind).tint.colour)
        }
        updateButtons(now: now)
    }

    /// Whether this is a question card that needs a running clock (open and nearing expiry, or still locked).
    var needsQuestionTick: Bool {
        guard let question, question.isLive else { return false }
        // Below 10 minutes it is shown as minutes:seconds, so redraw every second.
        return question.expiresAt.timeIntervalSinceNow < 601
            || Date().timeIntervalSince(questionAppearedAt ?? .distantPast) < Self.questionLockDelay
    }

    /// The time at which an open question not yet needing a clock must start showing the seconds left (601 seconds before expiry).
    /// The banner area wakes once at this time and starts the clock, because there is nothing else to redraw in between.
    var questionTickStartsAt: Date? {
        guard let question, question.isLive, !needsQuestionTick else { return nil }
        return question.expiresAt.addingTimeInterval(-601)
    }

    /// Whether this is an open question card (blocks close and swipe).
    var isLiveQuestion: Bool { question?.isLive == true }

    // MARK: - Buttons

    private func makeButtonsHost() -> FirstMouseHostingView<CardButtonBar> {
        let host = FirstMouseHostingView(rootView: CardButtonBar(buttons: [], shape: .capsules(stacked: false), enabled: false, onPress: { _ in }))
        host.translatesAutoresizingMaskIntoConstraints = false
        // The size of the cells is set by the card, not by their labels.
        if layout == .split { host.sizingOptions = [] }
        return host
    }

    private func buttonShape(for content: CardContent) -> CardButtonBar.Shape {
        CardButtonBar.shape(for: content.buttons, layout: layout, width: layout == .compact ? compactTextWidth : width)
    }

    private func updateButtons(now: Date) {
        guard let content else { return }
        var enabled = true
        if content.actions == .answer, let question {
            let unlocked = now.timeIntervalSince(questionAppearedAt ?? .distantPast) >= Self.questionLockDelay
            enabled = question.isLive && unlocked && question.expiresAt > now
        }
        let bar = CardButtonBar(buttons: content.buttons, shape: buttonShape(for: content), enabled: enabled) { [weak self] id in
            self?.press(id)
        }
        if buttonsHost.rootView != bar { buttonsHost.rootView = bar }
    }

    private func press(_ id: String) {
        switch content?.actions {
        case .answer: onAnswer?(id)
        case .dismiss: if id == CardContent.openID { onOpen?() } else { onClose?() }
        case nil: break
        }
    }

    /// Places and enables the arrow to match the swipe direction. Hidden for an open question or when swiping is off.
    func updateSwipeHint() {
        guard let hintArea, swipeHint.superview != nil else { return }
        let direction = isLiveQuestion ? nil : SettingsStore.shared.effective.swipeDirection
        NSLayoutConstraint.deactivate(hintConstraints)
        hintConstraints = []
        guard let direction else {
            swipeHint.show(nil)
            return
        }
        // The arrow is centred 13pt from the edge, within the right margin (26pt). For left and top, within that side's margin.
        switch direction {
        case .right:
            hintConstraints = [swipeHint.centerXAnchor.constraint(equalTo: inner.trailingAnchor, constant: -13),
                               swipeHint.centerYAnchor.constraint(equalTo: hintArea.centerYAnchor)]
        case .left:
            hintConstraints = [swipeHint.centerXAnchor.constraint(equalTo: inner.leadingAnchor, constant: 8),
                               swipeHint.centerYAnchor.constraint(equalTo: hintArea.centerYAnchor)]
        case .up:
            hintConstraints = [swipeHint.centerXAnchor.constraint(equalTo: inner.centerXAnchor),
                               swipeHint.centerYAnchor.constraint(equalTo: inner.topAnchor, constant: 7)]
        }
        NSLayoutConstraint.activate(hintConstraints)
        swipeHint.show(direction)
    }

    // MARK: - Mouse

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The card receives everything except the buttons (so that labels do not swallow clicks).
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        // In the margin outside the card, clicks pass through unless on a button (ⓧ).
        if hit === buttonsHost || hit.isDescendant(of: buttonsHost) { return hit }
        if let card = cardBackground, !(hit is NSButton) {
            let local = convert(point, from: superview)
            if !card.frame.contains(local) { return nil }
        }
        var view: NSView? = hit
        while let v = view, v !== self {
            if v is NSButton { return v }
            view = v.superview
        }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownInside = true
    }

    override func mouseUp(with event: NSEvent) {
        defer { mouseDownInside = false }
        guard mouseDownInside else { return }
        let point = convert(event.locationInWindow, from: nil)
        if bounds.contains(point) {
            onCardClick?()
        }
    }

    // MARK: - Two-finger swipe to dismiss
    // Swipe up on 2026-10-06, changed to right on 2026-12-23; since 2026-12-24 the direction is chosen in the "Swipe to dismiss" setting
    // (Auto: top centre or top right goes right, top left goes left. Off means scrolls are not taken).

    override func scrollWheel(with event: NSEvent) {
        // An open question is never swiped away under any setting. Trackpad (precise scrolling) only. The momentum phase is ignored.
        guard !isLiveQuestion, event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty else { return }
        switch event.phase {
        case .began, .mayBegin:
            swipeEndFallback?.cancel()
            // The direction is read when the swipe starts. A settings change takes effect from the very next swipe.
            guard let direction = SettingsStore.shared.effective.swipeDirection else {
                swipeDirection = nil
                return
            }
            swipeDirection = direction
            swipeTravel = 0
            lastSwipeDelta = 0
            onSwipeChanged?(0, direction)
        case .changed:
            guard let direction = swipeDirection else { return }
            armSwipeEndFallback()
            // The distance the fingers travelled in the swipe direction. Matched regardless of the natural scrolling setting. If the other axis is larger, it is not treated as a swipe.
            guard let travel = direction.fingerTravel(
                deltaX: Double(event.scrollingDeltaX),
                deltaY: Double(event.scrollingDeltaY),
                invertedFromDevice: event.isDirectionInvertedFromDevice
            ) else { return }
            swipeTravel += CGFloat(travel)
            lastSwipeDelta = CGFloat(travel)
            onSwipeChanged?(max(0, swipeTravel), direction)
        case .ended:
            guard swipeDirection != nil else { return }
            finishSwipe()
        case .cancelled:
            swipeEndFallback?.cancel()
            guard let direction = swipeDirection else { return }
            swipeDirection = nil
            onSwipeEnded?(false, direction)
        default:
            break
        }
    }

    /// If nothing arrives for 0.4 seconds after the last swipe signal, treat it as ended (a bit generous, to tell it apart from fingers pausing briefly).
    private func armSwipeEndFallback() {
        swipeEndFallback?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.swipeDirection != nil else { return }
                Log.info("No swipe end signal, finishing after 0.4 seconds")
                self.finishSwipe()
            }
        }
        swipeEndFallback = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func finishSwipe() {
        swipeEndFallback?.cancel()
        swipeEndFallback = nil
        guard let direction = swipeDirection else { return }
        swipeDirection = nil
        let dismiss = swipeTravel >= Self.swipeDismissDistance
            || (lastSwipeDelta >= Self.swipeDismissVelocity && swipeTravel >= Self.swipeFlickMinDistance)
        Log.info("Swipe ended (\(direction.rawValue)): distance \(Int(swipeTravel))pt, last speed \(String(format: "%.1f", lastSwipeDelta)) → \(dismiss ? "closed" : "returned")")
        onSwipeEnded?(dismiss, direction)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChange?(true)
        if content?.link != nil { NSCursor.pointingHand.set() }
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChange?(false)
        NSCursor.arrow.set()
    }
}


/// A faint arrow at the card edge. Every 2.4 seconds it shifts 4pt towards the dismiss side and returns (mock-up A1).
/// With Reduce Motion it does not move.
final class SwipeHintView: NSImageView {
    private static let period: CFTimeInterval = 2.4
    private static let travel: CGFloat = 4

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        imageScaling = .scaleProportionallyUpOrDown
        contentTintColor = .labelColor
        isHidden = true
        setAccessibilityElement(false)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 10),
            heightAnchor.constraint(equalToConstant: 14),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var current: SwipeDirection?

    func show(_ direction: SwipeDirection?) {
        guard direction != current || isHidden == (direction != nil) else { return }
        current = direction
        layer?.removeAnimation(forKey: "nudge")
        guard let direction else {
            isHidden = true
            return
        }
        let name: String
        switch direction {
        case .right: name = "chevron.compact.right"
        case .left: name = "chevron.compact.left"
        case .up: name = "chevron.compact.up"
        }
        let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
        isHidden = false
        alphaValue = 0.45
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer else { return }
        let dx: CGFloat = direction == .right ? Self.travel : direction == .left ? -Self.travel : 0
        let dy: CGFloat = direction == .up ? Self.travel : 0
        let move = CAKeyframeAnimation(keyPath: "transform")
        move.values = [CATransform3DIdentity, CATransform3DIdentity,
                       CATransform3DMakeTranslation(dx, dy, 0), CATransform3DIdentity]
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0.45, 0.45, 0.9, 0.45]
        let group = CAAnimationGroup()
        group.animations = [move, fade]
        for anim in [move, fade] {
            anim.keyTimes = [0, 0.6, 0.75, 1]
            anim.timingFunctions = [CAMediaTimingFunction(name: .linear), CAMediaTimingFunction(name: .easeOut),
                                    CAMediaTimingFunction(name: .easeInEaseOut)]
        }
        group.duration = Self.period
        group.repeatCount = .infinity
        layer.add(group, forKey: "nudge")
    }
}
