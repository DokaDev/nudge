import Foundation

/// Time ring (decided 2026-12-24, option A). The bar under the card made it hard to judge how much was left, so it was replaced with a small circular countdown.
/// Only calculations independent of the screen live here. Drawing is done by the app's TimeRingView.
extension BoardTimeRing {
    /// The current value for a clock that never pauses (cursor toast). Runs for duration from when the toast appeared (or was recounted on merging).
    /// Times are seconds on the same base (e.g. systemUptime). No ring if duration is 0 or less.
    public static func countdown(cardID: UUID, startedAt: TimeInterval, duration: TimeInterval, now: TimeInterval) -> BoardTimeRing? {
        guard duration > 0 else { return nil }
        let elapsed = max(0, now - startedAt)
        return BoardTimeRing(cardID: cardID, remaining: max(0, duration - elapsed), total: duration, isRunning: true)
    }
}

/// How to move the ring. A continuous animation is applied only when the arc shrinks noticeably; otherwise it changes in steps.
public enum TimeRingMotion: Sendable, Equatable {
    /// Stays where it is (paused, finished).
    case still
    /// Shrinks evenly from the current arc to 0 over the remaining time.
    case continuous
    /// Changes the arc once every interval seconds.
    case steps(interval: TimeInterval)

    /// If it shrinks more slowly than this (arc length in pt per second), it changes in steps instead of animating continuously.
    public static let continuousMinSpeed: Double = 1
    /// Arc length (pt) removed per step. It is one Retina pixel, so finer changes would not be visible.
    public static let stepLength: Double = 0.5
    /// Shortest interval between steps (seconds). Every 1 second under Reduce Motion too.
    public static let minStepInterval: TimeInterval = 1

    /// Circumference (pt) of the circle through the middle of the line. diameter is the outer diameter; the line is drawn inwards by its width.
    public static func circumference(diameter: Double, lineWidth: Double) -> Double {
        max(0, diameter - lineWidth) * .pi
    }

    /// Chooses the motion from the ring's current value and the circumference.
    public static func plan(_ ring: BoardTimeRing, circumference: Double, reduceMotion: Bool) -> TimeRingMotion {
        guard ring.isRunning, ring.remaining > 0, ring.total > 0 else { return .still }
        let speed = circumference * ring.fraction / ring.remaining
        let interval = speed > 0 ? max(minStepInterval, stepLength / speed) : ring.remaining
        if reduceMotion || speed < continuousMinSpeed { return .steps(interval: interval) }
        return .continuous
    }
}
