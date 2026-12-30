import Foundation

/// A single VoiceOver announcement.
public struct Announcement: Sendable, Equatable {
    public var text: String
    /// Questions and failure are announced with high priority.
    public var highPriority: Bool

    public init(text: String, highPriority: Bool) {
        self.text = text
        self.highPriority = highPriority
    }
}

/// Limits new-card announcements to one every 2 seconds. Those arriving in between are appended to the next announcement as "and N more".
/// Time is passed in from a monotonic clock (seconds), and the app runs the timer to match nextFlush.
public struct AnnouncementThrottle: Sendable, Equatable {
    public let interval: TimeInterval
    private var lastSpokenAt: TimeInterval?
    private var waiting: [Announcement] = []

    public init(interval: TimeInterval = 2) {
        self.interval = interval
    }

    /// A new announcement. Returns it if it may be spoken now, otherwise holds it.
    public mutating func submit(_ announcement: Announcement, now: TimeInterval) -> Announcement? {
        waiting.append(announcement)
        return flush(now: now)
    }

    /// If it is time to speak, merges the held announcements into one and returns it.
    public mutating func flush(now: TimeInterval) -> Announcement? {
        guard !waiting.isEmpty else { return nil }
        if let lastSpokenAt, now - lastSpokenAt < interval { return nil }
        lastSpokenAt = now
        let batch = waiting
        waiting.removeAll()
        // If any has high priority, put it first.
        let lead = batch.first { $0.highPriority } ?? batch[0]
        let extra = batch.count - 1
        let text = extra > 0 ? "\(lead.text), and \(extra) more notification\(extra == 1 ? "" : "s")" : lead.text
        return Announcement(text: text, highPriority: batch.contains { $0.highPriority })
    }

    /// The next time at which held announcements may be spoken. nil if there are none.
    public var nextFlush: TimeInterval? {
        guard !waiting.isEmpty else { return nil }
        return (lastSpokenAt ?? 0) + interval
    }
}
