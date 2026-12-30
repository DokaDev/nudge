import Foundation

/// Where a notification was placed in the banner area. Sent out as placement in the response JSON.
public enum BoardPlacement: String, Sendable, Equatable {
    /// The top area (Decide). No time runs; it only goes away when a person closes it.
    case decide
    /// The lower pile (Feed). Only the front card's time runs.
    case feed
    /// A cursor toast.
    case cursor
    /// Went into a burst group card.
    case group
    /// Could not be shown on screen and was collected under "Missed" (Do Not Disturb etc.).
    case missed
    /// Sent to macOS Notification Centre (system in styles).
    case system
}

/// The two zones of the banner area.
public enum BoardZone: String, Sendable, Equatable {
    /// Top area: questions and durationMs: 0 banners. Not pushed out by the feed.
    case decide
    /// Lower pile: timed banners.
    case feed
}

/// Contents of a card gathering banners that arrived in a burst with the same grouping key.
public struct BurstGroup: Sendable, Equatable {
    public let groupingKey: String
    /// The name put before the title (source, or group if absent).
    public var label: String
    public var host: String?
    /// In order of arrival.
    public var members: [NotificationItem]
    /// When one was last accepted (monotonic clock, seconds).
    public var lastArrival: TimeInterval

    /// Maximum number of rows shown when expanded.
    public static let maxRows = 5
    /// Number of failure titles written in the body when collapsed.
    public static let maxFailureTitles = 3

    public init(groupingKey: String, label: String, host: String?, members: [NotificationItem], lastArrival: TimeInterval) {
        self.groupingKey = groupingKey
        self.label = label
        self.host = host
        self.members = members
        self.lastArrival = lastArrival
    }

    /// The most severe kind. It decides the colour and duration.
    public var worstKind: NotifyKind {
        members.map(\.request.kind).max { $0.severity < $1.severity } ?? .info
    }

    /// Count per kind (merged ×N included).
    public func count(of kind: NotifyKind) -> Int {
        members.filter { $0.request.kind == kind }.reduce(0) { $0 + $1.count }
    }

    public var totalCount: Int { members.reduce(0) { $0 + $1.count } }

    /// Example: "ci: 9 done, 3 failed". Kinds with a count of 0 are left out, in the order done, failed, waiting, info.
    public var title: String {
        let parts: [(NotifyKind, String)] = [(.done, "done"), (.failure, "failed"), (.action, "waiting"), (.info, "info")]
        let summary = parts.compactMap { kind, word -> String? in
            let n = count(of: kind)
            return n > 0 ? "\(n) \(word)" : nil
        }.joined(separator: ", ")
        return "\(label): \(summary)"
    }

    /// Failure titles written in the body when collapsed. Up to maxFailureTitles, newest first.
    public var failureTitles: [String] {
        Array(members.filter { $0.request.kind == .failure }.reversed().prefix(Self.maxFailureTitles).map(\.request.title))
    }

    /// Rows when expanded. Severe kinds first, then newest first, up to maxRows.
    public var rows: [NotificationItem] {
        let indexed = Array(members.enumerated())
        let sorted = indexed.sorted { a, b in
            let sa = a.element.request.kind.severity, sb = b.element.request.kind.severity
            if sa != sb { return sa > sb }
            return a.offset > b.offset
        }
        return Array(sorted.prefix(Self.maxRows).map(\.element))
    }

    /// Display time: the banner default for the most severe kind.
    public var duration: TimeInterval {
        DisplayRouting.autoDismissInterval(kind: worstKind, style: .banner)
    }
}

/// Contents of a question card in the top area.
public struct QuestionCard: Sendable, Equatable {
    /// Which stage the card is at.
    public enum Phase: Sendable, Equatable {
        /// Waiting for an answer (the buttons are live).
        case open
        /// Expired. The buttons are disabled, "Expired" is shown briefly, then it closes.
        case expired
        /// Withdrawn by the sender. "Answered elsewhere" is shown briefly, then it closes.
        case withdrawn
        /// A finished question viewed again via "Show Again" in the recent list. Shows only the result, without buttons, and closes with Close.
        case readOnly(outcome: String)
    }

    public var item: NotificationItem
    public var spec: QuestionSpec
    public var expiresAt: Date
    public var phase: Phase

    public init(item: NotificationItem, spec: QuestionSpec, expiresAt: Date, phase: Phase = .open) {
        self.item = item
        self.spec = spec
        self.expiresAt = expiresAt
        self.phase = phase
    }

    /// Whether it can be answered with the buttons.
    public var isLive: Bool { phase == .open }

    /// Time ring at the card's top right (decided 2026-12-24, replacing the bar). Open questions only, as a proportion of the whole expiry window (from receipt to expiry).
    /// A question's time runs on the wall clock and never pauses.
    public func timeRing(now: Date) -> BoardTimeRing? {
        guard phase == .open else { return nil }
        let total = expiresAt.timeIntervalSince(item.receivedAt)
        guard total > 0 else { return nil }
        return BoardTimeRing(cardID: item.id, remaining: max(0, expiresAt.timeIntervalSince(now)), total: total, isRunning: true)
    }

    /// The time left, for the text beside the ring. Open questions only.
    public func timeLeft(now: Date) -> CardTime? {
        timeRing(now: now).map { CardTime(remaining: $0.remaining) }
    }

    /// How a finished question ended, shown where the time left was. nil while it is open.
    public var outcome: String? {
        switch phase {
        case .open: return nil
        case .expired: return "Expired"
        case .withdrawn: return "Answered elsewhere"
        case .readOnly(let outcome): return outcome
        }
    }
}

/// Numbers for the time ring at the card's top right. The ring's arc length is fraction (remaining time / initial time).
public struct BoardTimeRing: Sendable, Equatable {
    /// The number beside the ring: "24h" down to 10 hours, then "9h 59m", then "59m", and from 10 minutes "10:00".
    /// Always rounded up to the smallest unit shown, so a 24-hour question starts at "24h" and stays there until 23 hours are left.
    public static func label(remaining: TimeInterval) -> String {
        let (shown, unit) = shownSeconds(remaining)
        let hours = shown / 3600, minutes = shown % 3600 / 60
        if unit == 1 { return String(format: "%d:%02d", shown / 60, shown % 60) }
        if hours == 0 { return "\(minutes)m" }
        return minutes == 0 ? "\(hours)h" : "\(hours)h \(minutes)m"
    }

    /// The same value in words, for VoiceOver: "9 hours 59 minutes", "1 minute 5 seconds".
    public static func spokenLabel(remaining: TimeInterval) -> String {
        let (shown, _) = shownSeconds(remaining)
        let parts = [(shown / 3600, "hour"), (shown % 3600 / 60, "minute"), (shown % 60, "second")].filter { $0.0 > 0 }
        guard !parts.isEmpty else { return "0 seconds" }
        return parts.map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" }.joined(separator: " ")
    }

    /// Seconds from now until label next gives a different text while time is running. nil once nothing is left.
    public static func labelChange(remaining: TimeInterval) -> TimeInterval? {
        let (shown, unit) = shownSeconds(remaining)
        guard shown > 0 else { return nil }
        // The text holds until the remaining time comes down to the next lower multiple of its unit.
        return max(0, remaining - TimeInterval(shown - unit))
    }

    /// The remaining time rounded up to a multiple of the smallest unit shown at that point (an hour, a minute or a second), and that unit.
    /// Each limit is itself a multiple of the larger unit, so the value never jumps or goes back up on crossing it.
    private static func shownSeconds(_ remaining: TimeInterval) -> (shown: Int, unit: Int) {
        // A timer aimed at a whole second may see a tiny remainder above it, which must not count as another second.
        let left = max(0, Int((remaining - 0.001).rounded(.up)))
        let unit = left > 36_000 ? 3600 : left > 600 ? 60 : 1
        return ((left + unit - 1) / unit * unit, unit)
    }

    public var cardID: UUID
    /// Remaining time (seconds).
    public var remaining: TimeInterval
    /// Initial time (seconds). If merged under the same key and restarted, that time. Never less than the remaining time.
    public var total: TimeInterval
    /// Whether time is running. false means paused (mouse over, away, expanded), so the ring is dimmed.
    public var isRunning: Bool

    public init(cardID: UUID, remaining: TimeInterval, total: TimeInterval, isRunning: Bool) {
        self.cardID = cardID
        self.remaining = remaining
        self.total = max(total, remaining)
        self.isRunning = isRunning
    }

    /// Proportion remaining (0 to 1).
    public var fraction: Double {
        guard total > 0 else { return 0 }
        return min(1, max(0, remaining / total))
    }
}

/// One card in the banner area. It is a single notification, a burst group or a question.
public struct BoardCard: Sendable, Equatable, Identifiable {
    public enum Content: Sendable, Equatable {
        case single(NotificationItem)
        case group(BurstGroup)
        /// A question. It goes to the top area, has no timer, closes only via a button, is never grouped and never counts as missed.
        case question(QuestionCard)
    }

    /// For a single notification, the same as its id (so it can be found again by the id in the response). A group gets a new id.
    public let id: UUID
    public internal(set) var content: Content
    /// Arrival time used for queueing (monotonic clock, seconds). Unchanged by merging under the same key (merge in place).
    public internal(set) var arrival: TimeInterval
    /// Remaining display time (seconds). nil for top-area cards (no timer).
    public internal(set) var remaining: TimeInterval?
    /// Time spent fully visible while the user was present (seconds). Used to decide whether it was "missed".
    public internal(set) var seen: TimeInterval = 0

    public init(id: UUID, content: Content, arrival: TimeInterval) {
        self.id = id
        self.content = content
        self.arrival = arrival
        self.remaining = nil
        self.remaining = duration
    }

    /// The notification, when it is a single one.
    public var item: NotificationItem? {
        if case .single(let item) = content { return item }
        return nil
    }

    public var group: BurstGroup? {
        if case .group(let group) = content { return group }
        return nil
    }

    public var question: QuestionCard? {
        if case .question(let question) = content { return question }
        return nil
    }

    /// The ids of the notifications in the card.
    public var itemIDs: [UUID] {
        switch content {
        case .single(let item): return [item.id]
        case .group(let group): return group.members.map(\.id)
        case .question(let question): return [question.item.id]
        }
    }

    public var zone: BoardZone {
        switch content {
        case .single(let item): return item.request.isSticky ? .decide : .feed
        case .group: return .feed
        case .question: return .decide
        }
    }

    /// The kind that decides colour and priority. For a group, the most severe kind.
    public var kind: NotifyKind {
        switch content {
        case .single(let item): return item.request.kind
        case .group(let group): return group.worstKind
        case .question(let question): return question.item.request.kind
        }
    }

    /// The case being tried from the settings window. nil for a received notification.
    public var test: NotificationTest? {
        switch content {
        case .single(let item): return item.request.test
        case .group(let group): return group.members.first?.request.test
        case .question(let question): return question.item.request.test
        }
    }

    /// A card tried from the settings window goes in front of everything, the latest first, as the user is waiting to see it.
    public var priority: Int { test == nil ? kind.feedPriority : .max }

    public var order: NotifyOrder {
        if test != nil { return .lifo }
        switch content {
        case .single(let item): return item.request.resolvedOrder
        case .group(let group): return group.worstKind.defaultOrder
        case .question: return .fifo
        }
    }

    /// Display time (seconds). nil means no timer (top area).
    public var duration: TimeInterval? {
        switch content {
        case .single(let item): return item.request.autoDismissInterval(for: .banner)
        case .group(let group): return group.duration
        case .question: return nil
        }
    }

    /// Whether the card goes to Missed if missed. action or failure, or a group containing such a notification. Never one tried from the settings window.
    public var isMissable: Bool {
        if test != nil { return false }
        switch content {
        case .single(let item): return item.request.kind.countsAsMissable
        case .group(let group): return group.members.contains { $0.request.kind.countsAsMissable }
        case .question: return false
        }
    }

    /// For a single notification, its count (×N); for a group, the number of notifications in it.
    public var count: Int {
        switch content {
        case .single(let item): return item.count
        case .group(let group): return group.totalCount
        case .question: return 1
        }
    }

    /// Title used for accessibility announcements and logs.
    public var title: String {
        switch content {
        case .single(let item): return item.request.title
        case .group(let group): return group.title
        case .question(let question): return question.item.request.title
        }
    }
}

/// Why a card left the screen.
public enum BoardLeaveReason: String, Sendable, Equatable {
    /// Its time ran out.
    case timeout
    /// The feed exceeded its cap and dropped the oldest.
    case overflow
    /// A person closed it (Close, swipe, open, remind me in 10 minutes).
    case user
    /// Went into a burst group card.
    case grouped
}

/// A change of state. The app uses it for logs and accessibility announcements (drawing is done from the snapshot).
public enum BoardEvent: Sendable, Equatable {
    case left(id: UUID, reason: BoardLeaveReason)
    case missed(id: UUID)
}

/// The result of receiving.
public struct BoardReceipt: Sendable, Equatable {
    public enum Disposition: Sendable, Equatable {
        /// Fully visible straight away (an expanded slot in the top area or the front of the feed).
        case shown
        /// Waiting behind the feed or in the collapsed row of the top area.
        case queued
        /// Merged into the same key or into a group.
        case merged
    }

    /// Notification id (if merged, the original notification's id).
    public var itemID: UUID
    public var cardID: UUID
    public var disposition: Disposition
    public var placement: BoardPlacement
    public var count: Int
    /// Whether to make an accessibility announcement as this card is newly shown (merges are not announced).
    public var isNewCard: Bool
}

/// What to draw on screen. The app sets up its panels from this value alone.
public struct BoardSnapshot: Sendable, Equatable {
    /// Cards expanded in the top area (oldest first).
    public var decideVisible: [BoardCard]
    /// The number on the top area's "N more" row. 0 means no row.
    public var decideHiddenCount: Int
    /// Whether the top area is temporarily fully expanded.
    public var decideShowsAll: Bool
    /// Fully visible cards in the feed. Normally just the front one; up to 3 when the mouse is over it.
    public var feedVisible: [BoardCard]
    /// Number of strips peeking out behind the front card (0 to 2). 0 while the mouse is over it.
    public var peekCount: Int
    /// The number on the "+N more" pill.
    public var moreCount: Int
    /// Number of cards that arrived while the order was frozen ("N new").
    public var newCount: Int
    public var missedCount: Int
    /// Whether to show the "Missed N" pill because both zones are empty and something was missed.
    public var showsMissedPill: Bool
    /// Whether the feed is expanded (opened by pressing "+N more"). Merely hovering does not expand it.
    public var hovering: Bool
    /// Time ring of the front feed card. nil if there is no timed front card. Present even when paused (drawn dimmed).
    public var feedTimeRing: BoardTimeRing?
    /// Ids of feed cards that are not fully visible (from just behind the front card, in strip order). The screen uses this
    /// to recognise a card behind a strip or "+N more" moving to the front (as opposed to a newly arrived card).
    public var feedQueuedIDs: [UUID]

    public var isEmpty: Bool { decideVisible.isEmpty && feedVisible.isEmpty && !showsMissedPill }
}

/// State machine for the banner area. Time is passed in from a monotonic clock (seconds), and the app runs the timer to match nextDeadline.
///
/// Decided 2026-12-23:
/// - Top area (Decide): durationMs: 0 banners and questions. No timer, at most 2 expanded cards, the rest under "N more".
/// - Lower pile (Feed): timed banners. Only the front card's time runs, and up to 2 behind show as strips.
///   Order is by priority (failure > action > done, info); within the same priority, action and failure are fifo, done and info lifo.
///   A request's order changes the ordering of that notification. The same key is merged in place.
/// - Time runs only while the card is fully visible and the user is present. On return it stays visible for at least 5 seconds.
/// - Hovering pauses the time and freezes the order (at most 10 seconds). Cards arriving meanwhile are counted as "N new".
/// - If action or failure leaves before being fully visible for 3 seconds (overflow and Do Not Disturb included), it is collected under Missed.
/// - If 3 or more with the same grouping key (group, or source and host) arrive within 1.2 seconds, they become one group card.
public struct BannerBoard: Sendable, Equatable {
    public struct Config: Sendable, Equatable {
        /// Number of cards expanded in the top area.
        public var decideExpandedMax = 2
        /// Number of strips visible behind the front card.
        public var peekMax = 2
        /// Number of cards expanded on hover.
        public var hoverExpandMax = 6
        /// Maximum time the order stays frozen (seconds).
        public var freezeMax: TimeInterval = 10
        /// Cap on the feed (including those that arrived while frozen). Beyond it the oldest is dropped.
        public var feedCap = 20
        /// Missed test: it only counts as seen if fully visible for this long (seconds). The display time if that is shorter.
        public var seenThreshold: TimeInterval = 3
        /// On return to the desk, the front card stays visible for at least this long (seconds).
        public var minimumAfterReturn: TimeInterval = 5
        /// Burst detection window (seconds) and number of cards.
        public var burstWindow: TimeInterval = 1.2
        public var burstThreshold = 3
        /// How long after its last arrival a group card goes on accepting the same key (seconds).
        public var groupAbsorbWindow: TimeInterval = 10
        /// Cap on the Missed list.
        public var missedCap = 50

        public init() {}
    }

    private struct Arrival: Sendable, Equatable {
        var time: TimeInterval
        var id: UUID
    }

    public let config: Config
    /// The top area. Oldest first.
    public private(set) var decide: [BoardCard] = []
    /// The feed. Index 0 is the front.
    public private(set) var feed: [BoardCard] = []
    /// Cards that arrived while the order was frozen. Added to the feed on unfreezing.
    public private(set) var held: [BoardCard] = []
    /// Missed cards. Oldest first.
    public private(set) var missed: [BoardCard] = []
    /// The last time counted up to (monotonic clock, seconds).
    public private(set) var clock: TimeInterval
    public private(set) var userPresent = true
    public private(set) var hovering = false
    /// Whether the feed has been expanded by pressing "+N more". While expanded, time also pauses and the order is frozen.
    public private(set) var expanded = false
    public private(set) var decideShowsAll = false
    /// When the order freeze ends. nil means not frozen.
    public private(set) var freezeEndsAt: TimeInterval?
    private var burstArrivals: [String: [Arrival]] = [:]
    private var events: [BoardEvent] = []

    public init(config: Config = Config(), now: TimeInterval = 0) {
        self.config = config
        self.clock = now
    }

    // MARK: - Reading

    public var isFrozen: Bool { freezeEndsAt != nil }

    /// Whether the front card's time is running.
    public var isTimerRunning: Bool {
        userPresent && !hovering && !expanded && feed.first?.remaining != nil
    }

    public func card(id: UUID) -> BoardCard? {
        (decide + feed + held + missed).first { $0.id == id }
    }

    /// Number of cards not fully visible on screen (pending in the response).
    public var pendingCount: Int {
        let decideHidden = decideShowsAll ? 0 : max(0, decide.count - config.decideExpandedMax)
        return decideHidden + max(0, feed.count - 1) + held.count
    }

    public var snapshot: BoardSnapshot {
        let decideVisible = decideShowsAll ? decide : Array(decide.prefix(config.decideExpandedMax))
        let feedVisible = expanded ? Array(feed.prefix(config.hoverExpandMax)) : Array(feed.prefix(1))
        let peekCount = expanded ? 0 : min(config.peekMax, max(0, feed.count - 1))
        let moreCount = max(0, feed.count - feedVisible.count - peekCount)
        let empty = decide.isEmpty && feed.isEmpty && held.isEmpty
        return BoardSnapshot(
            decideVisible: decideVisible,
            decideHiddenCount: decide.count - decideVisible.count,
            decideShowsAll: decideShowsAll,
            feedVisible: feedVisible,
            peekCount: peekCount,
            moreCount: moreCount,
            newCount: held.count,
            missedCount: missed.count,
            showsMissedPill: empty && !missed.isEmpty,
            hovering: expanded,
            feedTimeRing: frontTimeRing,
            feedQueuedIDs: feed.dropFirst(feedVisible.count).map(\.id)
        )
    }

    /// Time ring of the front feed card. The initial time is that card's display time (the restarted time if merged).
    public var frontTimeRing: BoardTimeRing? {
        guard let front = feed.first, let remaining = front.remaining else { return nil }
        return BoardTimeRing(cardID: front.id, remaining: max(0, remaining), total: front.duration ?? remaining,
                            isRunning: isTimerRunning)
    }

    /// The next time something changes (the front card runs out, the freeze ends). nil if none.
    public var nextDeadline: TimeInterval? {
        var deadline: TimeInterval?
        if isTimerRunning, let remaining = feed.first?.remaining {
            deadline = clock + remaining
        }
        if let freezeEndsAt {
            deadline = min(deadline ?? freezeEndsAt, freezeEndsAt)
        }
        return deadline
    }

    /// Takes out the accumulated events.
    public mutating func drainEvents() -> [BoardEvent] {
        defer { events.removeAll() }
        return events
    }

    // MARK: - Receiving

    /// Receives one banner. request must be a request split out for the banner style (forStyle(.banner)).
    @discardableResult
    public mutating func receive(
        _ request: NotifyRequest,
        now: TimeInterval,
        id: UUID = UUID(),
        receivedAt: Date = Date()
    ) -> BoardReceipt {
        advance(to: now)

        if let spec = request.question {
            let item = NotificationItem(id: id, request: request, style: .banner, receivedAt: receivedAt)
            let question = QuestionCard(item: item, spec: spec, expiresAt: receivedAt.addingTimeInterval(spec.expiresIn))
            return receiveIntoDecide(BoardCard(id: id, content: .question(question), arrival: now))
        }

        if let receipt = mergeByKey(request, now: now, receivedAt: receivedAt) {
            return receipt
        }

        let item = NotificationItem(id: id, request: request, style: .banner, receivedAt: receivedAt)

        // Top area: durationMs: 0 banners. Questions were received separately above.
        if request.isSticky {
            return receiveIntoDecide(BoardCard(id: item.id, content: .single(item), arrival: now))
        }

        if let groupingKey = request.groupingKey {
            if let receipt = absorbIntoGroup(item, groupingKey: groupingKey, now: now) {
                return receipt
            }
            if let receipt = formGroupIfBurst(item, groupingKey: groupingKey, now: now) {
                return receipt
            }
        }

        let card = BoardCard(id: item.id, content: .single(item), arrival: now)
        place(card)
        if let groupingKey = request.groupingKey {
            burstArrivals[groupingKey, default: []].append(Arrival(time: now, id: card.id))
        }
        enforceCap()
        return receipt(forNewCard: card.id, itemID: item.id, placement: .feed, count: 1)
    }

    /// Views a finished question again via "Show Again". Shows only the result (outcome), without buttons, and closes with Close.
    @discardableResult
    public mutating func receiveReadOnlyQuestion(
        _ request: NotifyRequest,
        outcome: String,
        now: TimeInterval,
        id: UUID = UUID(),
        receivedAt: Date = Date()
    ) -> BoardReceipt {
        advance(to: now)
        let spec = request.question ?? QuestionSpec(buttons: [])
        let item = NotificationItem(id: id, request: request, style: .banner, receivedAt: receivedAt)
        let question = QuestionCard(item: item, spec: spec, expiresAt: receivedAt, phase: .readOnly(outcome: outcome))
        return receiveIntoDecide(BoardCard(id: id, content: .question(question), arrival: now))
    }

    /// Changes the stage of a question card (expired, withdrawn). false if there is no such card.
    @discardableResult
    public mutating func setQuestionPhase(id: UUID, _ phase: QuestionCard.Phase, now: TimeInterval) -> Bool {
        advance(to: now)
        guard let index = decide.firstIndex(where: { $0.id == id }), var question = decide[index].question else { return false }
        question.phase = phase
        decide[index].content = .question(question)
        return true
    }

    /// Whether this card is in an expanded slot of the top area.
    public func isExpandedInDecide(id: UUID) -> Bool {
        guard let index = decide.firstIndex(where: { $0.id == id }) else { return false }
        return decideShowsAll || index < config.decideExpandedMax
    }

    /// A banner not shown because of Do Not Disturb. action and failure go into Missed and .missed is returned.
    /// If the same key is already in Missed, it is merged into that.
    @discardableResult
    public mutating func recordSuppressed(
        _ request: NotifyRequest,
        now: TimeInterval,
        id: UUID = UUID(),
        receivedAt: Date = Date()
    ) -> BoardPlacement? {
        advance(to: now)
        guard request.kind.countsAsMissable else { return nil }
        if let key = request.key,
           let index = missed.firstIndex(where: { $0.item?.request.key == key }),
           var item = missed[index].item {
            item.merge(request, now: receivedAt)
            missed[index].content = .single(item)
            return .missed
        }
        let item = NotificationItem(id: id, request: request, style: .banner, receivedAt: receivedAt)
        appendMissed(BoardCard(id: item.id, content: .single(item), arrival: now))
        return .missed
    }

    // MARK: - User and time

    /// Counts time up to now. When the front card finishes, the next comes forward and its time starts then.
    public mutating func advance(to now: TimeInterval) {
        // The number of cards finishing in one go never exceeds the feed cap. The count is bounded so floating-point error cannot make it loop.
        var steps = 0
        while clock < now, steps < 1_000 {
            steps += 1
            let running = isTimerRunning
            var stepEnd = now
            if running, let remaining = feed.first?.remaining {
                stepEnd = min(stepEnd, clock + max(0, remaining))
            }
            if let freezeEndsAt {
                stepEnd = min(stepEnd, max(clock, freezeEndsAt))
            }
            let dt = stepEnd - clock
            if dt > 0 {
                accrueSeen(dt)
                if running, let remaining = feed.first?.remaining {
                    feed[0].remaining = remaining - dt
                }
            }
            clock = stepEnd
            if let freezeEndsAt, clock >= freezeEndsAt {
                unfreeze()
            }
            if running, let remaining = feed.first?.remaining, remaining <= 1e-9 {
                let card = feed.removeFirst()
                leave(card, reason: .timeout)
            }
        }
        clock = max(clock, now)
    }

    /// The user closed the card (Close, swipe, open). It does not count as missed.
    @discardableResult
    public mutating func dismiss(cardID: UUID, now: TimeInterval) -> BoardCard? {
        advance(to: now)
        guard let card = remove(cardID: cardID) else { return nil }
        leave(card, reason: .user)
        if decide.count <= config.decideExpandedMax { decideShowsAll = false }
        return card
    }

    /// Takes away the cards tried from the settings window: those of one case, or all of them if test is nil. Returns the cards taken away.
    @discardableResult
    public mutating func removeTests(_ test: NotificationTest? = nil, now: TimeInterval) -> [BoardCard] {
        (decide + feed + held)
            .filter { $0.test != nil && (test == nil || $0.test == test) }
            .compactMap { dismiss(cardID: $0.id, now: now) }
    }

    /// The mouse moved over (true) or left (false) the feed pile.
    /// Hovering pauses the time and freezes the order for at most freezeMax. On leaving, cards that arrived while frozen are added.
    public mutating func setHovering(_ hovering: Bool, now: TimeInterval) {
        advance(to: now)
        guard self.hovering != hovering else { return }
        self.hovering = hovering
        updateFreeze(now: now)
    }

    /// Expands (true) or collapses (false) the feed by pressing "+N more". Decided 2026-12-23: expanding is by click, not by hovering.
    public mutating func setExpanded(_ expanded: Bool, now: TimeInterval) {
        advance(to: now)
        guard self.expanded != expanded else { return }
        self.expanded = expanded
        updateFreeze(now: now)
    }

    /// Freezes the order while the mouse is over it or it is expanded; when neither, adds the cards that arrived while frozen.
    private mutating func updateFreeze(now: TimeInterval) {
        if hovering || expanded {
            if freezeEndsAt == nil { freezeEndsAt = now + config.freezeMax }
        } else {
            unfreeze()
        }
    }

    /// Whether the user is present (false after 30 seconds without input, on screen lock or on sleep).
    /// On return, the remaining time is extended so that the front card stays visible for at least minimumAfterReturn.
    public mutating func setPresence(_ present: Bool, now: TimeInterval) {
        advance(to: now)
        guard userPresent != present else { return }
        userPresent = present
        if present, let remaining = feed.first?.remaining, remaining < config.minimumAfterReturn {
            feed[0].remaining = config.minimumAfterReturn
        }
    }

    /// Pressing "N more" in the top area temporarily expands everything (false collapses it again).
    public mutating func setDecideShowsAll(_ showsAll: Bool, now: TimeInterval) {
        advance(to: now)
        decideShowsAll = showsAll
    }

    /// The "Missed N" pill was pressed. Returns missed cards to their places (top area or feed) with fresh time and empties the list.
    @discardableResult
    public mutating func restoreMissed(now: TimeInterval) -> Int {
        advance(to: now)
        let restored = missed
        missed.removeAll()
        for old in restored {
            let card = BoardCard(id: old.id, content: old.content, arrival: now)
            switch card.zone {
            case .decide: decide.insert(card, at: decideInsertIndex(for: card))
            case .feed: place(card)
            }
        }
        enforceCap()
        return restored.count
    }

    // MARK: - Internal: merging and grouping

    /// If the same key is in any zone, replaces its contents in place and raises ×N. The time restarts with the new request's time.
    private mutating func mergeByKey(_ request: NotifyRequest, now: TimeInterval, receivedAt: Date) -> BoardReceipt? {
        // Questions are not merged by key (the card's item is nil, so they are not merged into a question card below either).
        guard let key = request.key, request.question == nil else { return nil }

        // A card with a single notification.
        for location in [CardList.decide, .feed, .held] {
            let list = cards(location)
            guard let index = list.firstIndex(where: { $0.item?.request.key == key }),
                  var item = list[index].item else { continue }
            var card = list[index]
            item.merge(request, now: receivedAt)
            card.content = .single(item)
            card.remaining = card.duration
            let oldZone = list[index].zone
            let oldPriority = list[index].priority
            if card.zone != oldZone {
                // If durationMs becomes 0 or stops being 0, move it to the matching zone.
                _ = remove(cardID: card.id)
                switch card.zone {
                case .decide: decide.insert(card, at: decideInsertIndex(for: card))
                case .feed: place(card)
                }
            } else if location == .feed, card.priority != oldPriority, !isFrozen {
                feed.remove(at: index)
                insertIntoFeed(card)
            } else {
                setCard(card, at: index, in: location)
            }
            let placement: BoardPlacement = card.zone == .decide ? .decide : .feed
            return BoardReceipt(itemID: item.id, cardID: card.id, disposition: .merged,
                                placement: placement, count: item.count, isNewCard: false)
        }

        // A notification inside a group.
        for location in [CardList.feed, .held] {
            let list = cards(location)
            for (index, card) in list.enumerated() {
                guard var group = card.group,
                      let memberIndex = group.members.firstIndex(where: { $0.request.key == key }) else { continue }
                group.members[memberIndex].merge(request, now: receivedAt)
                let member = group.members[memberIndex]
                if member.request.isSticky {
                    // If it becomes durationMs: 0, take it out of the group into its own card in the top area (it must not be closed by time, nor grouped).
                    group.members.remove(at: memberIndex)
                    if group.members.isEmpty {
                        if let emptied = remove(cardID: card.id) {
                            events.append(.left(id: emptied.id, reason: .grouped))
                        }
                    } else {
                        updateGroup(group, cardIndex: index, in: location)
                    }
                    let single = BoardCard(id: member.id, content: .single(member), arrival: now)
                    decide.insert(single, at: decideInsertIndex(for: single))
                    return BoardReceipt(itemID: member.id, cardID: single.id, disposition: .merged,
                                        placement: .decide, count: member.count, isNewCard: false)
                }
                group.lastArrival = now
                updateGroup(group, cardIndex: index, in: location)
                return BoardReceipt(itemID: member.id, cardID: card.id, disposition: .merged,
                                    placement: .group, count: member.count, isNewCard: false)
            }
        }

        // Missed cards. When the same key arrives again, take it out of Missed, merge it and put it back in place (top area or feed).
        // Leaving it there would give two cards with the same key when restored later via "Missed N".
        if let index = missed.firstIndex(where: { $0.item?.request.key == key }),
           var item = missed[index].item {
            let old = missed.remove(at: index)
            item.merge(request, now: receivedAt)
            let card = BoardCard(id: old.id, content: .single(item), arrival: now)
            let placement: BoardPlacement
            switch card.zone {
            case .decide:
                decide.insert(card, at: decideInsertIndex(for: card))
                placement = .decide
            case .feed:
                place(card)
                enforceCap()
                placement = .feed
            }
            return BoardReceipt(itemID: item.id, cardID: card.id, disposition: .merged,
                                placement: placement, count: item.count, isNewCard: true)
        }
        return nil
    }

    /// If the group card for the same grouping key is still accepting, put it in there.
    private mutating func absorbIntoGroup(_ item: NotificationItem, groupingKey: String, now: TimeInterval) -> BoardReceipt? {
        for location in [CardList.feed, .held] {
            let list = cards(location)
            guard let index = list.firstIndex(where: {
                guard let group = $0.group, group.groupingKey == groupingKey else { return false }
                return now - group.lastArrival <= config.groupAbsorbWindow
            }), var group = list[index].group else { continue }
            group.members.append(item)
            group.lastArrival = now
            let cardID = list[index].id
            updateGroup(group, cardIndex: index, in: location)
            return BoardReceipt(itemID: item.id, cardID: cardID, disposition: .merged,
                                placement: .group, count: 1, isNewCard: false)
        }
        return nil
    }

    /// If there are 3 or more with the same grouping key within 1.2 seconds, counting this one, gather up the single cards still on the screen side into one group card.
    /// While the order is frozen, the visible feed is left alone and only those that arrived while frozen are grouped together.
    private mutating func formGroupIfBurst(_ item: NotificationItem, groupingKey: String, now: TimeInterval) -> BoardReceipt? {
        var arrivals = burstArrivals[groupingKey, default: []]
        arrivals.removeAll { now - $0.time > config.burstWindow }
        let candidateLists: [CardList] = isFrozen ? [.held] : [.feed, .held]
        let candidates = arrivals.filter { arrival in
            candidateLists.contains { cards($0).contains { $0.id == arrival.id && $0.item != nil } }
        }
        burstArrivals[groupingKey] = arrivals
        guard candidates.count + 1 >= config.burstThreshold else { return nil }

        var members: [NotificationItem] = []
        for arrival in candidates {
            if let card = remove(cardID: arrival.id), let member = card.item {
                members.append(member)
                events.append(.left(id: card.id, reason: .grouped))
            }
        }
        members.append(item)
        burstArrivals[groupingKey] = nil

        let label = item.request.source ?? item.request.group ?? "Nudge"
        let group = BurstGroup(groupingKey: groupingKey, label: label, host: item.request.host,
                               members: members, lastArrival: now)
        let card = BoardCard(id: UUID(), content: .group(group), arrival: now)
        place(card)
        enforceCap()
        return receipt(forNewCard: card.id, itemID: item.id, placement: .group, count: 1)
    }

    private mutating func updateGroup(_ group: BurstGroup, cardIndex index: Int, in location: CardList) {
        var card = cards(location)[index]
        let oldPriority = card.priority
        card.content = .group(group)
        card.remaining = card.duration
        if location == .feed, card.priority != oldPriority, !isFrozen {
            feed.remove(at: index)
            insertIntoFeed(card)
        } else {
            setCard(card, at: index, in: location)
        }
    }

    // MARK: - Internal: placement

    private enum CardList { case decide, feed, held }

    private func cards(_ list: CardList) -> [BoardCard] {
        switch list {
        case .decide: return decide
        case .feed: return feed
        case .held: return held
        }
    }

    private mutating func setCard(_ card: BoardCard, at index: Int, in list: CardList) {
        switch list {
        case .decide: decide[index] = card
        case .feed: feed[index] = card
        case .held: held[index] = card
        }
    }

    private mutating func remove(cardID: UUID) -> BoardCard? {
        if let i = decide.firstIndex(where: { $0.id == cardID }) { return decide.remove(at: i) }
        if let i = feed.firstIndex(where: { $0.id == cardID }) { return feed.remove(at: i) }
        if let i = held.firstIndex(where: { $0.id == cardID }) { return held.remove(at: i) }
        return nil
    }

    /// Puts it in the top area. shown if it lands in an expanded slot, queued if it is behind "N more".
    private mutating func receiveIntoDecide(_ card: BoardCard) -> BoardReceipt {
        decide.insert(card, at: decideInsertIndex(for: card))
        let shown = isExpandedInDecide(id: card.id)
        return BoardReceipt(itemID: card.id, cardID: card.id, disposition: shown ? .shown : .queued,
                            placement: .decide, count: 1, isNewCard: true)
    }

    /// The top area holds both durationMs: 0 banners and questions, oldest first.
    private func decideInsertIndex(for card: BoardCard) -> Int {
        decide.firstIndex { $0.arrival > card.arrival } ?? decide.count
    }

    /// If frozen, into the waiting queue; otherwise into its place in the feed.
    private mutating func place(_ card: BoardCard) {
        if isFrozen {
            held.append(card)
        } else {
            insertIntoFeed(card)
        }
    }

    /// Higher priority goes to the front of the feed. Within the same priority band, lifo goes to the front of the band and fifo to the back.
    private mutating func insertIntoFeed(_ card: BoardCard) {
        let index: Int
        switch card.order {
        case .lifo:
            index = feed.firstIndex { $0.priority <= card.priority } ?? feed.count
        case .fifo:
            index = feed.firstIndex { $0.priority < card.priority } ?? feed.count
        }
        feed.insert(card, at: index)
    }

    private mutating func unfreeze() {
        freezeEndsAt = nil
        let waiting = held
        held.removeAll()
        for card in waiting {
            insertIntoFeed(card)
        }
        enforceCap()
    }

    /// If the feed and waiting queue together exceed the cap, drop the longest-standing ones first, excluding the front card.
    private mutating func enforceCap() {
        while feed.count + held.count > config.feedCap {
            let candidates = feed.dropFirst().map { ($0.id, $0.arrival) } + held.map { ($0.id, $0.arrival) }
            guard let oldest = candidates.min(by: { $0.1 < $1.1 }), let card = remove(cardID: oldest.0) else { return }
            leave(card, reason: .overflow)
        }
    }

    private mutating func appendMissed(_ card: BoardCard) {
        missed.append(card)
        events.append(.missed(id: card.id))
        if missed.count > config.missedCap {
            missed.removeFirst(missed.count - config.missedCap)
        }
    }

    /// Decides whether a departing card counts as missed. Those closed by a person or taken into a group do not.
    private mutating func leave(_ card: BoardCard, reason: BoardLeaveReason) {
        events.append(.left(id: card.id, reason: reason))
        guard reason == .timeout || reason == .overflow, card.isMissable else { return }
        let threshold = min(config.seenThreshold, card.duration ?? config.seenThreshold)
        if card.seen + 1e-9 < threshold {
            appendMissed(card)
        }
    }

    /// Adds seen time to the cards fully visible while the user is present.
    private mutating func accrueSeen(_ dt: TimeInterval) {
        guard userPresent else { return }
        let visibleFeed = expanded ? min(config.hoverExpandMax, feed.count) : min(1, feed.count)
        for i in 0..<visibleFeed {
            feed[i].seen += dt
        }
        let visibleDecide = decideShowsAll ? decide.count : min(config.decideExpandedMax, decide.count)
        for i in 0..<visibleDecide {
            decide[i].seen += dt
        }
    }

    private func receipt(forNewCard cardID: UUID, itemID: UUID, placement: BoardPlacement, count: Int) -> BoardReceipt {
        let shown = feed.first?.id == cardID || (expanded && feed.prefix(config.hoverExpandMax).contains { $0.id == cardID })
        return BoardReceipt(itemID: itemID, cardID: cardID, disposition: shown ? .shown : .queued,
                            placement: placement, count: count, isNewCard: true)
    }
}
