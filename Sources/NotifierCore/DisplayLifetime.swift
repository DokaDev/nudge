import Foundation

/// Counts only the time spent on display. The caller passes in the system's monotonically increasing clock.
/// A nil duration is indefinite; pause keeps the remaining time.
public struct DisplayLifetime: Sendable, Equatable {
    private var remaining: TimeInterval?
    private var resumedAt: TimeInterval?

    public init(duration: TimeInterval?, now: TimeInterval, paused: Bool = false) {
        remaining = duration
        resumedAt = paused ? nil : now
    }

    public func remaining(at now: TimeInterval) -> TimeInterval? {
        guard let remaining else { return nil }
        let elapsed = resumedAt.map { max(0, now - $0) } ?? 0
        return max(0, remaining - elapsed)
    }

    public mutating func setPaused(_ paused: Bool, now: TimeInterval) {
        if paused, resumedAt != nil {
            remaining = self.remaining(at: now)
            resumedAt = nil
        } else if !paused, resumedAt == nil {
            resumedAt = now
        }
    }
}
