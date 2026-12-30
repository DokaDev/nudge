import Foundation

/// One notification in the queue.
public struct NotificationItem: Sendable, Equatable, Identifiable {
    public let id: UUID
    public var request: NotifyRequest
    public let style: DisplayStyle
    /// Number of times merged under the same key (starts at 1).
    public var count: Int
    public let receivedAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        request: NotifyRequest,
        style: DisplayStyle,
        count: Int = 1,
        receivedAt: Date,
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.request = request
        self.style = style
        self.count = count
        self.receivedAt = receivedAt
        self.updatedAt = updatedAt ?? receivedAt
    }

    /// Replaces the contents with a new request of the same key and raises the count.
    mutating func merge(_ newer: NotifyRequest, now: Date) {
        request = newer
        count += 1
        updatedAt = now
    }
}

/// The result of queueing.
public enum EnqueueOutcome: Sendable, Equatable {
    /// A visible slot is free, so it must be shown straight away.
    case showNow(NotificationItem)
    /// Merged into a currently visible notification (in the cursor lane, one of the stacked ones). The on-screen contents must change.
    case mergedIntoCurrent(NotificationItem)
    /// Merged into a waiting notification. position starts at 1.
    case mergedIntoPending(NotificationItem, position: Int)
    /// Joined the end of the queue. position starts at 1.
    case queued(NotificationItem, position: Int)

    public var item: NotificationItem {
        switch self {
        case .showNow(let i), .mergedIntoCurrent(let i): return i
        case .mergedIntoPending(let i, _), .queued(let i, _): return i
        }
    }
}

/// The banner lane and the cursor lane. The banner lane shows one at a time; the cursor lane shows up to cursorCapacity together.
/// The same key is only looked for and merged within the lane the notification is heading to.
public struct NotificationScheduler: Sendable, Equatable {
    /// Maximum number of cursor toasts stacked together below the cursor (decided 2026-12-24: stack them instead of overwriting one at a time).
    public static let cursorCapacity = 4

    public struct Lane: Sendable, Equatable {
        /// Maximum number visible together.
        public let capacity: Int
        /// The notifications now visible. The earliest shown is first (nearest to the cursor on screen).
        public var visible: [NotificationItem] = []
        public var pending: [NotificationItem] = []

        public init(capacity: Int = 1) {
            self.capacity = max(1, capacity)
        }

        /// The notification visible at the front ("what is showing now" for a lane that shows only one).
        public var current: NotificationItem? { visible.first }
    }

    public private(set) var banner = Lane()
    public private(set) var cursor = Lane(capacity: NotificationScheduler.cursorCapacity)

    public init() {}

    public func lane(_ style: DisplayStyle) -> Lane {
        switch style {
        // system is queued by macOS Notification Centre, so it never reaches this scheduler. It is merely returned as the banner lane.
        case .banner, .system: return banner
        case .cursor: return cursor
        }
    }

    public func current(_ style: DisplayStyle) -> NotificationItem? {
        lane(style).current
    }

    /// All notifications now visible, in the order shown.
    public func visible(_ style: DisplayStyle) -> [NotificationItem] {
        lane(style).visible
    }

    public func pendingCount(_ style: DisplayStyle) -> Int {
        lane(style).pending.count
    }

    public mutating func enqueue(
        _ request: NotifyRequest,
        now: Date = Date(),
        id: UUID = UUID()
    ) -> EnqueueOutcome {
        let style = request.resolvedStyle
        var lane = self.lane(style)
        let outcome = Self.enqueue(request, style: style, into: &lane, now: now, id: id)
        setLane(style, lane)
        return outcome
    }

    /// Puts one request into every selected lane once. Each lane's ID and merging are independent.
    public mutating func enqueueAll(_ request: NotifyRequest, now: Date = Date()) -> [EnqueueOutcome] {
        request.resolvedStyles.map { enqueue(request.forStyle($0), now: now) }
    }

    /// One visible notification has finished. Removes it only if id is among those now visible, and fills the free slot with the first one waiting.
    /// The order and timing of other visible notifications are left alone.
    /// - Returns: the notification that must newly be shown (nil if none). It is appended to the back of the stack.
    @discardableResult
    public mutating func finish(_ style: DisplayStyle, id: UUID) -> NotificationItem? {
        var lane = self.lane(style)
        guard let index = lane.visible.firstIndex(where: { $0.id == id }) else { return nil }
        lane.visible.remove(at: index)
        var promoted: NotificationItem?
        if !lane.pending.isEmpty, lane.visible.count < lane.capacity {
            let next = lane.pending.removeFirst()
            lane.visible.append(next)
            promoted = next
        }
        setLane(style, lane)
        return promoted
    }

    /// Drops the waiting cursor toasts tried from the settings window (of one case, or all if test is nil).
    /// Returns the ids of those now visible, which the screen side takes away and reports with finish as usual.
    public mutating func removeTests(_ test: NotificationTest? = nil) -> [UUID] {
        cursor.pending.removeAll { $0.request.isTry(of: test) }
        return cursor.visible.filter { $0.request.isTry(of: test) }.map(\.id)
    }

    /// Empties every lane.
    public mutating func clearAll() {
        banner = Lane()
        cursor = Lane(capacity: Self.cursorCapacity)
    }

    private mutating func setLane(_ style: DisplayStyle, _ lane: Lane) {
        switch style {
        case .banner, .system: banner = lane
        case .cursor: cursor = lane
        }
    }

    private static func enqueue(
        _ request: NotifyRequest,
        style: DisplayStyle,
        into lane: inout Lane,
        now: Date,
        id: UUID
    ) -> EnqueueOutcome {
        if let key = request.key {
            // Merge in place wherever it sits in the stack (the order is unchanged).
            if let index = lane.visible.firstIndex(where: { $0.request.key == key }) {
                lane.visible[index].merge(request, now: now)
                return .mergedIntoCurrent(lane.visible[index])
            }
            if let index = lane.pending.firstIndex(where: { $0.request.key == key }) {
                lane.pending[index].merge(request, now: now)
                return .mergedIntoPending(lane.pending[index], position: index + 1)
            }
        }
        let item = NotificationItem(id: id, request: request, style: style, receivedAt: now)
        if lane.visible.count < lane.capacity {
            lane.visible.append(item)
            return .showNow(item)
        }
        if request.test != nil {
            // The user is waiting to see it, so it takes the next free slot.
            lane.pending.insert(item, at: 0)
            return .queued(item, position: 1)
        }
        lane.pending.append(item)
        return .queued(item, position: lane.pending.count)
    }
}
