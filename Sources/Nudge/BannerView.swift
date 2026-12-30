import AppKit
import NotifierCore

/// Banner card. Round icon on the left, title, body (two lines), "Open" (system button) at the bottom right, and ⓧ at the top left on mouse hover.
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
    private static let iconSize: CGFloat = 38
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

    private let icon = KindIconView(size: BannerCardView.iconSize, style: SettingsStore.shared.effective.iconStyle.value)
    private let refLabel = Labels.text(size: 11, weight: .medium, colour: .secondaryLabelColor, lines: 1)
    /// The time left on a question. Kept separately in the top right corner of the card so it does not mix with the content (decided 2026-12-23).
    /// Sits immediately left of the time ring ("1:30 ◔").
    private let remainingLabel = Labels.text(size: 11, weight: .semibold, colour: .tertiaryLabelColor, lines: 1)
    /// The circular countdown on a card whose time is running. At the right end of the title row (decided 2026-12-24, replaces the bar under the card).
    /// The timer that updates the number beside the ring every second on long cards that are not questions.
    private var feedNumberTimer: Timer?
    private weak var titleRow: NSStackView?
    /// The edge arrow, visible only on cards that can be swiped to dismiss (mock-up A1, decided 2026-12-24).
    private let swipeHint = SwipeHintView()
    private var hintConstraints: [NSLayoutConstraint] = []
    /// Kept to change the spacing below the title row depending on whether there is a body.
    private weak var textStack: NSStackView?
    private let timeRing = TimeRingView()
    private let titleLabel = Labels.text(size: 13, weight: .semibold, colour: .labelColor, lines: 1)
    private let countLabel = Labels.badge()
    private let pendingLabel = Labels.badge()
    private let bodyLabel = Labels.text(size: 13, weight: .regular, colour: .secondaryLabelColor, lines: 2)
    private let sourceLabel = Labels.text(size: 11, weight: .regular, colour: .tertiaryLabelColor, lines: 1)
    /// The list of lines on a group card (collapsed: up to 3 failure titles, expanded: up to 5 lines).
    private let listLabel = Labels.text(size: 12, weight: .regular, colour: .secondaryLabelColor, lines: BurstGroup.maxRows)
    private lazy var buttonsHost = FirstMouseHostingView(rootView: makeButtons(showOpen: false))
    /// The status line of a question card (sender, seconds left, result).
    private let statusLabel = Labels.text(size: 11, weight: .medium, colour: .secondaryLabelColor, lines: 1)
    /// The question button row. Visible only on question cards, where buttonsHost is hidden.
    private lazy var questionHost = FirstMouseHostingView(
        rootView: QuestionButtonBar(buttons: [], enabled: false, onAnswer: { _ in })
    )
    /// The question currently drawn. Used to redraw the clock (seconds left) and the 500ms lock.
    private var question: QuestionCard?
    /// When the question first appeared on this card. Buttons are enabled questionLockDelay after this.
    private var questionAppearedAt: Date?
    static let questionLockDelay: TimeInterval = 0.5
    private var buttonRow: NSStackView?
    private var cardBackground: NSView?
    private var trackingArea: NSTrackingArea?
    private var mouseDownInside = false
    private var hasURL = false

    init(width: CGFloat = BannerCardView.width) {
        self.width = width
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 100))
        translatesAutoresizingMaskIntoConstraints = false
        // The layer is used for the animation that grows the card picture from strip size when it comes to the front.
        wantsLayer = true
        build()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func build() {
        let inner = NSView()

        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        refLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        refLabel.setContentHuggingPriority(.required, for: .horizontal)
        refLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        remainingLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        remainingLabel.setContentHuggingPriority(.required, for: .horizontal)
        remainingLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        remainingLabel.isHidden = true
        // Only the title has low compression resistance, so when space is short the title truncates first and ref, time left and ring are not clipped.
        let titleRow = NSStackView(views: [titleLabel, countLabel, pendingLabel, refLabel, remainingLabel, timeRing])
        self.titleRow = titleRow
        titleRow.orientation = .horizontal
        titleRow.alignment = .firstBaseline
        titleRow.spacing = 6
        titleRow.distribution = .fill
        titleRow.setCustomSpacing(4, after: remainingLabel)
        titleRow.translatesAutoresizingMaskIntoConstraints = false

        let bodyWidth = width - Self.padding - Self.trailingPadding - Self.iconSize - Self.gap
        bodyLabel.preferredMaxLayoutWidth = bodyWidth
        listLabel.preferredMaxLayoutWidth = bodyWidth
        listLabel.isHidden = true

        sourceLabel.setContentHuggingPriority(.required, for: .horizontal)
        sourceLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        sourceLabel.alignment = .right

        // macOS rule: buttons at the right end, with the default action furthest right (decided 2026-10-06).
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        buttonsHost.translatesAutoresizingMaskIntoConstraints = false
        questionHost.translatesAutoresizingMaskIntoConstraints = false
        questionHost.isHidden = true
        let buttonRow = NSStackView(views: [spacer, buttonsHost, questionHost])
        buttonRow.orientation = .horizontal
        buttonRow.alignment = .centerY
        buttonRow.spacing = 8
        buttonRow.translatesAutoresizingMaskIntoConstraints = false
        buttonRow.detachesHiddenViews = true
        self.buttonRow = buttonRow
        statusLabel.isHidden = true
        statusLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)

        let textStack = NSStackView(views: [titleRow, bodyLabel, listLabel, statusLabel, buttonRow])
        self.textStack = textStack
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 4
        textStack.setCustomSpacing(9, after: bodyLabel)
        textStack.setCustomSpacing(9, after: listLabel)
        textStack.setCustomSpacing(4, after: statusLabel)
        textStack.detachesHiddenViews = true
        textStack.translatesAutoresizingMaskIntoConstraints = false

        inner.addSubview(icon)
        inner.addSubview(textStack)

        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: inner.leadingAnchor, constant: Self.padding),
            icon.topAnchor.constraint(equalTo: inner.topAnchor, constant: Self.padding),
            icon.bottomAnchor.constraint(lessThanOrEqualTo: inner.bottomAnchor, constant: -Self.padding),

            textStack.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: Self.gap),
            textStack.trailingAnchor.constraint(equalTo: inner.trailingAnchor, constant: -Self.trailingPadding),
            textStack.topAnchor.constraint(equalTo: inner.topAnchor, constant: Self.padding - 2),
            textStack.bottomAnchor.constraint(equalTo: inner.bottomAnchor, constant: -(Self.padding - 3)),

            titleRow.widthAnchor.constraint(equalTo: textStack.widthAnchor),
            bodyLabel.widthAnchor.constraint(equalTo: textStack.widthAnchor),
            listLabel.widthAnchor.constraint(equalTo: textStack.widthAnchor),
            statusLabel.widthAnchor.constraint(equalTo: textStack.widthAnchor),
            buttonRow.widthAnchor.constraint(equalTo: textStack.widthAnchor),
        ])

        inner.addSubview(swipeHint)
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

    /// Sets the time ring. Hidden if ring is nil (cards with no time limit, cards not at the front).
    func syncTimeRing(_ ring: BoardTimeRing?, kind: NotifyKind, reduceMotion: Bool) {
        timeRing.sync(ring, colour: KindAppearance.of(kind).tint.colour, reduceMotion: reduceMotion)
        // For questions tickQuestion handles the number. Others show a number beside the ring only when the total time exceeds 1 minute.
        guard question == nil else { return }
        feedNumberTimer?.invalidate()
        feedNumberTimer = nil
        guard let ring, ring.showsNumber else {
            remainingLabel.isHidden = true
            return
        }
        let start = ProcessInfo.processInfo.systemUptime
        let update: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            let elapsed = ring.isRunning ? ProcessInfo.processInfo.systemUptime - start : 0
            let left = ring.remaining - elapsed
            self.remainingLabel.stringValue = BoardTimeRing.label(remaining: left)
            self.remainingLabel.setAccessibilityLabel("\(self.remainingLabel.stringValue) left")
            self.remainingLabel.textColor = left <= 10 ? KindAppearance.of(kind).tint.colour : .tertiaryLabelColor
        }
        remainingLabel.isHidden = false
        update()
        guard ring.isRunning else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { _ in MainActor.assumeIsolated { update() } }
        RunLoop.main.add(timer, forMode: .common)
        feedNumberTimer = timer
    }

    private func makeButtons(showOpen: Bool) -> BannerButtonBar {
        BannerButtonBar(
            showOpen: showOpen,
            onClose: { [weak self] in self?.onClose?() },
            onOpen: { [weak self] in self?.onOpen?() }
        )
    }

    func apply(_ item: NotificationItem, pending: Int) {
        clearQuestion()
        let request = item.request
        let appearance = KindAppearance.of(request.kind)
        icon.apply(appearance, icon: request.icon)
        titleLabel.stringValue = request.title
        countLabel.stringValue = item.count > 1 ? "×\(item.count)" : ""
        countLabel.isHidden = item.count <= 1
        listLabel.stringValue = ""
        listLabel.isHidden = true
        if let body = request.body {
            bodyLabel.stringValue = body
            bodyLabel.isHidden = false
        } else {
            bodyLabel.stringValue = ""
            bodyLabel.isHidden = true
        }
        hasURL = request.url != nil
        buttonsHost.rootView = makeButtons(showOpen: hasURL)
        sourceLabel.stringValue = ""
        refLabel.stringValue = request.ref ?? ""
        refLabel.isHidden = request.ref == nil
        setPending(pending)
        toolTip = request.url?.absoluteString
        setAccessibilityLabel("\(appearance.label): \(request.title)")
    }

    /// A group card for a burst. The title is a summary (e.g. ci: 9 done, 3 failed) and the colour is that of the most severe kind.
    /// Collapsed, it shows up to 3 failure titles; expanded (pressing the card), up to 5 lines. The only button is Close.
    func applyGroup(_ group: BurstGroup, expanded: Bool) {
        clearQuestion()
        let appearance = KindAppearance.of(group.worstKind)
        icon.apply(appearance, icon: group.members.last?.request.icon ?? .nudge)
        titleLabel.stringValue = group.title
        countLabel.stringValue = ""
        countLabel.isHidden = true
        bodyLabel.stringValue = ""
        bodyLabel.isHidden = true
        let lines: [String]
        if expanded {
            lines = group.rows.map { "\(Self.rowMark(for: $0.request.kind)) \($0.request.title)\($0.count > 1 ? " ×\($0.count)" : "")" }
        } else {
            lines = group.failureTitles.map { "\(Self.rowMark(for: .failure)) \($0)" }
        }
        listLabel.stringValue = lines.joined(separator: "\n")
        listLabel.isHidden = lines.isEmpty
        hasURL = false
        buttonsHost.rootView = makeButtons(showOpen: false)
        refLabel.stringValue = group.host ?? ""
        refLabel.isHidden = group.host == nil
        setPending(0)
        toolTip = expanded ? nil : "Click to show the list"
        setAccessibilityLabel("\(appearance.label): \(group.title)")
    }

    /// Question card. The buttons are on the card (the default role is prominent) and disabled for the first 500ms.
    /// No close, swipe or re-alert. The status line shows the sender (host if remote) and, from 60 seconds before expiry, the seconds left.
    /// A finished question (expired, withdrawn, shown again) has its buttons disabled or just a Close button, and shows the result.
    func applyQuestion(_ question: QuestionCard) {
        let request = question.item.request
        let appearance = KindAppearance.of(request.kind)
        icon.apply(appearance, icon: request.icon)
        titleLabel.stringValue = request.title
        countLabel.stringValue = ""
        countLabel.isHidden = true
        listLabel.stringValue = ""
        listLabel.isHidden = true
        bodyLabel.stringValue = request.body ?? ""
        bodyLabel.isHidden = request.body == nil
        refLabel.stringValue = request.ref ?? ""
        refLabel.isHidden = request.ref == nil
        setPending(0)
        hasURL = request.url != nil
        toolTip = request.url?.absoluteString
        if self.question == nil || self.question?.item.id != question.item.id {
            questionAppearedAt = Date()
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.questionLockDelay + 0.02) { [weak self] in
                self?.tickQuestion(now: Date())
            }
        }
        self.question = question
        statusLabel.isHidden = false
        updateTitleGap()
        updateSwipeHint()
        if case .readOnly = question.phase {
            // Showing a finished question again: Close only (plus Open if there is a link), no question buttons.
            questionHost.isHidden = true
            buttonsHost.isHidden = false
            buttonsHost.rootView = makeButtons(showOpen: hasURL)
        } else {
            questionHost.isHidden = false
            buttonsHost.isHidden = true
        }
        tickQuestion(now: Date())
        setAccessibilityLabel("Question: \(request.title)")
    }

    /// Redraws the question card's status line and button enabling for the current time. The banner area calls it every second.
    func tickQuestion(now: Date) {
        guard let question else { return }
        let status = question.statusLine(now: now)
        if statusLabel.stringValue != status {
            statusLabel.stringValue = status
            statusLabel.setAccessibilityLabel(status)
        }
        let remaining = question.remainingLabel(now: now)
        remainingLabel.isHidden = remaining == nil
        if let remaining, remainingLabel.stringValue != remaining {
            remainingLabel.stringValue = remaining
            remainingLabel.setAccessibilityLabel("Expires in \(remaining)")
        }
        // The last 10 seconds are in the kind colour.
        let urgent = question.expiresAt.timeIntervalSince(now) <= 10
        remainingLabel.textColor = urgent ? KindAppearance.of(question.item.request.kind).tint.colour : .tertiaryLabelColor
        guard !questionHost.isHidden else { return }
        let unlocked = now.timeIntervalSince(questionAppearedAt ?? .distantPast) >= Self.questionLockDelay
        let enabled = question.isLive && unlocked && question.expiresAt > now
        let current = questionHost.rootView
        if current.enabled != enabled || current.buttons != question.spec.buttons {
            questionHost.rootView = QuestionButtonBar(
                buttons: question.spec.buttons,
                enabled: enabled,
                onAnswer: { [weak self] id in self?.onAnswer?(id) }
            )
        }
    }

    /// Whether this is a question card that needs a running clock (open and nearing expiry, or still locked).
    var needsQuestionTick: Bool {
        guard let question, question.isLive else { return false }
        // Below 10 minutes it is shown as minutes:seconds, so redraw every second.
        return question.expiresAt.timeIntervalSinceNow < 601
            || Date().timeIntervalSince(questionAppearedAt ?? .distantPast) < Self.questionLockDelay
    }

    /// The time at which an open question not yet needing a clock must start showing the seconds left (61 seconds before expiry).
    /// The banner area wakes once at this time and starts the clock, because there is nothing else to redraw in between.
    var questionTickStartsAt: Date? {
        guard let question, question.isLive, !needsQuestionTick else { return nil }
        return question.expiresAt.addingTimeInterval(-601)
    }

    /// Whether this is an open question card (blocks close and swipe).
    var isLiveQuestion: Bool { question?.isLive == true }

    private func clearQuestion() {
        question = nil
        questionAppearedAt = nil
        statusLabel.stringValue = ""
        statusLabel.isHidden = true
        remainingLabel.stringValue = ""
        remainingLabel.isHidden = true
        questionHost.isHidden = true
        buttonsHost.isHidden = false
    }

    private static func rowMark(for kind: NotifyKind) -> String {
        switch kind {
        case .failure: return "✕"
        case .action: return "!"
        case .done: return "✓"
        case .info: return "i"
        }
    }

    /// With no body, list or status line, the buttons sat cramped right under the title row (changed 2026-12-24). In that case leave a 10pt gap.
    private func updateTitleGap() {
        guard let textStack, let titleRow else { return }
        let bare = bodyLabel.isHidden && listLabel.isHidden && statusLabel.isHidden
        textStack.setCustomSpacing(bare ? 10 : 4, after: titleRow)
    }

    /// Places and enables the arrow to match the swipe direction. Hidden for an open question or when swiping is off.
    func updateSwipeHint() {
        guard let inner = swipeHint.superview else { return }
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
                               swipeHint.centerYAnchor.constraint(equalTo: inner.centerYAnchor)]
        case .left:
            hintConstraints = [swipeHint.centerXAnchor.constraint(equalTo: inner.leadingAnchor, constant: 8),
                               swipeHint.centerYAnchor.constraint(equalTo: inner.centerYAnchor)]
        case .up:
            hintConstraints = [swipeHint.centerXAnchor.constraint(equalTo: inner.centerXAnchor),
                               swipeHint.centerYAnchor.constraint(equalTo: inner.topAnchor, constant: 7)]
        }
        NSLayoutConstraint.activate(hintConstraints)
        swipeHint.show(direction)
    }

    func setPending(_ pending: Int) {
        updateTitleGap()
        updateSwipeHint()
        pendingLabel.stringValue = pending > 0 ? "\(pending) queued" : ""
        pendingLabel.isHidden = pending <= 0
    }

    // MARK: - Mouse

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The card receives everything except the buttons (so that labels do not swallow clicks).
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        // In the margin outside the card, clicks pass through unless on a button (ⓧ).
        if hit === buttonsHost || hit.isDescendant(of: buttonsHost) { return hit }
        if hit === questionHost || hit.isDescendant(of: questionHost) { return hit }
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
        if hasURL { NSCursor.pointingHand.set() }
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
