import Foundation

/// One recent notification shown in the menu.
public struct RecentEntry: Sendable, Equatable, Identifiable {
    public let id: UUID
    /// The request exactly as received (for merged entries, the last request).
    /// Decided 2026-12-17: for the menu's "Show Again" to show it again with the same style, kind, icon, body, link, ref, key and
    /// display time as the first time, the whole request is needed. On-screen fields are also read from here so there are not two copies.
    public var request: NotifyRequest
    public var count: Int
    public var date: Date
    /// Whether it was not shown because of Do Not Disturb.
    public var suppressed: Bool
    /// Result of a finished question (e.g. "Answered: Yes", "Expired"). nil for ordinary notifications and open questions.
    public var outcome: String? = nil

    public var title: String { request.title }
    public var body: String? { request.body }
    public var kind: NotifyKind { request.kind }
    public var url: URL? { request.url }
    public var key: String? { request.key }
    public var source: String? { request.source }
    public var isQuestion: Bool { request.question != nil }
}

/// The recent notification list (newest first). The same key is merged into one and moved to the front.
public struct RecentList: Sendable, Equatable {
    public let capacity: Int
    public private(set) var entries: [RecentEntry] = []

    public init(capacity: Int = 10) {
        self.capacity = max(1, capacity)
    }

    @discardableResult
    public mutating func record(
        _ request: NotifyRequest,
        now: Date = Date(),
        suppressed: Bool = false,
        id: UUID = UUID()
    ) -> RecentEntry {
        var count = 1
        var entryID = id
        // Questions are not merged by key (each question's answer is recorded separately).
        if request.question == nil, let key = request.key,
           let index = entries.firstIndex(where: { $0.key == key && !$0.isQuestion }) {
            count = entries[index].count + 1
            entryID = entries[index].id
            entries.remove(at: index)
        }
        let entry = RecentEntry(
            id: entryID,
            request: request,
            count: count,
            date: now,
            suppressed: suppressed
        )
        entries.insert(entry, at: 0)
        if entries.count > capacity {
            entries.removeLast(entries.count - capacity)
        }
        return entry
    }

    /// Records the result of a finished question. Order and count are unchanged. false if it has dropped off the list.
    @discardableResult
    public mutating func setOutcome(id: UUID, outcome: String) -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return false }
        entries[index].outcome = outcome
        return true
    }

    public func entry(id: UUID) -> RecentEntry? {
        entries.first { $0.id == id }
    }

    /// The request to show again via "Show Again". nil if the entry has dropped off the list.
    /// Read-only, so count, order and the Do Not Disturb mark do not change (decided 2026-12-17).
    public func requestToShowAgain(id: UUID) -> NotifyRequest? {
        entries.first { $0.id == id }?.request
    }
}

/// Where a notification came from. It decides whether it is recorded in the recent list and whether Do Not Disturb applies.
public enum DeliveryOrigin: Sendable, Equatable {
    /// A newly arrived notification, such as via HTTP, a test notification or "remind me in 10 minutes".
    case received
    /// A notification for which the user chose "Show Again" in the recent notifications menu.
    case showAgain
    /// A case tried from the settings window. Like Show Again, the user asked for it directly, so it bypasses Do Not Disturb,
    /// and it is not recorded, so that trying a few does not push real notifications out of the list.
    case settingsTest

    /// Decided 2026-12-17: Show Again concerns a notification already in the list, so it is not recorded again.
    /// Recording it would raise ×N and change the order, altering the list the user saw merely by touching it.
    public var recordsInRecents: Bool {
        switch self {
        case .received: return true
        case .showAgain, .settingsTest: return false
        }
    }

    /// Decided 2026-12-17: Show Again is asked for directly by the user, so it bypasses Do Not Disturb.
    /// So a notification received but not shown during Do Not Disturb can also be seen this way.
    public var respectsDoNotDisturb: Bool {
        switch self {
        case .received: return true
        case .showAgain, .settingsTest: return false
        }
    }

    /// Whether to record this notification, and whether to withhold it, given the current Do Not Disturb state.
    /// The two decisions are made and returned separately. Nesting one inside the other would let the non-recording path skip Do Not Disturb too,
    /// so they are bundled here: whatever the combination, the app only has to follow this result.
    public func plan(doNotDisturb: Bool) -> DeliveryPlan {
        DeliveryPlan(records: recordsInRecents, suppresses: doNotDisturb && respectsDoNotDisturb)
    }
}

/// The result of `DeliveryOrigin.plan(doNotDisturb:)`.
public struct DeliveryPlan: Sendable, Equatable {
    /// Record in the recent list.
    public var records: Bool
    /// Do not show on screen.
    public var suppresses: Bool

    public init(records: Bool, suppresses: Bool) {
        self.records = records
        self.suppresses = suppresses
    }
}
