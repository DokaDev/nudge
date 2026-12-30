import Foundation

/// One "remind me in 10 minutes" reservation.
public struct SnoozeEntry: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let request: NotifyRequest
    public let fireAt: Date
}

/// The reminder reservation ledger. It only does time calculations; the app runs the timer.
public struct SnoozeBook: Sendable, Equatable {
    public static let defaultDelay: TimeInterval = 600

    public private(set) var entries: [SnoozeEntry] = []

    public init() {}

    public static func fireDate(from now: Date, delay: TimeInterval = defaultDelay) -> Date {
        now.addingTimeInterval(max(0, delay))
    }

    /// Adds a reservation. If one with the same key already exists, replaces it with the new one.
    @discardableResult
    public mutating func add(
        _ request: NotifyRequest,
        now: Date = Date(),
        delay: TimeInterval = defaultDelay,
        id: UUID = UUID()
    ) -> SnoozeEntry {
        if let key = request.key {
            entries.removeAll { $0.request.key == key }
        }
        let entry = SnoozeEntry(id: id, request: request, fireAt: Self.fireDate(from: now, delay: delay))
        entries.append(entry)
        entries.sort { $0.fireAt < $1.fireAt }
        return entry
    }

    /// Takes out the reservations that are due (removing them from the ledger). Earliest first.
    public mutating func popDue(now: Date = Date()) -> [SnoozeEntry] {
        let due = entries.filter { $0.fireAt <= now }
        entries.removeAll { $0.fireAt <= now }
        return due
    }

    /// Time of the next reservation.
    public var nextFireDate: Date? {
        entries.first?.fireAt
    }

    /// Time remaining (seconds). nil if none.
    public func secondsUntilNext(now: Date = Date()) -> TimeInterval? {
        nextFireDate.map { max(0, $0.timeIntervalSince(now)) }
    }
}
