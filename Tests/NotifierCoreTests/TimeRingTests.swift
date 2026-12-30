import Foundation
import Testing
@testable import NotifierCore

@Suite("Time ring: cursor toast countdown and choosing motion")
struct TimeRingTests {
    private let id = UUID()

    @Test("The toast ring goes from 1 to 0 over duration from when it appears")
    func countdownShrinks() throws {
        var ring = try #require(BoardTimeRing.countdown(cardID: id, startedAt: 100, duration: 4, now: 100))
        #expect(ring.fraction == 1)
        #expect(ring.isRunning)
        #expect(ring.cardID == id)
        ring = try #require(BoardTimeRing.countdown(cardID: id, startedAt: 100, duration: 4, now: 103))
        #expect(abs(ring.fraction - 0.25) < 1e-9)
        #expect(abs(ring.remaining - 1) < 1e-9)
    }

    @Test("Stays at 0 after the end, and a time before the start counts as 1")
    func countdownClamps() throws {
        let after = try #require(BoardTimeRing.countdown(cardID: id, startedAt: 0, duration: 4, now: 9))
        #expect(after.remaining == 0)
        #expect(after.fraction == 0)
        let before = try #require(BoardTimeRing.countdown(cardID: id, startedAt: 10, duration: 4, now: 5))
        #expect(before.fraction == 1)
        #expect(before.total == 4)
    }

    @Test("When merged and counted again (start time moved), it goes back to the start")
    func countdownRestartsOnMerge() throws {
        let old = try #require(BoardTimeRing.countdown(cardID: id, startedAt: 0, duration: 4, now: 3))
        #expect(old.fraction < 0.3)
        let merged = try #require(BoardTimeRing.countdown(cardID: id, startedAt: 3, duration: 4, now: 3))
        #expect(merged.fraction == 1)
    }

    @Test("If duration is 0 or less, there is no ring")
    func countdownWithoutDuration() {
        #expect(BoardTimeRing.countdown(cardID: id, startedAt: 0, duration: 0, now: 0) == nil)
        #expect(BoardTimeRing.countdown(cardID: id, startedAt: 0, duration: -1, now: 0) == nil)
    }

    @Test("The circumference is based on the circle at the middle of the line (diameter 14, line 2 gives radius 6)")
    func circumference() {
        #expect(abs(TimeRingMotion.circumference(diameter: 14, lineWidth: 2) - 12 * Double.pi) < 1e-9)
        #expect(TimeRingMotion.circumference(diameter: 1, lineWidth: 2) == 0)
    }

    @Test("If paused or finished, it stands where it is")
    func stillWhenPausedOrDone() {
        let c = TimeRingMotion.circumference(diameter: 14, lineWidth: 2)
        let paused = BoardTimeRing(cardID: id, remaining: 5, total: 10, isRunning: false)
        #expect(TimeRingMotion.plan(paused, circumference: c, reduceMotion: false) == .still)
        let done = BoardTimeRing(cardID: id, remaining: 0, total: 10, isRunning: true)
        #expect(TimeRingMotion.plan(done, circumference: c, reduceMotion: false) == .still)
    }

    @Test("Short times (cursor 4 seconds, banner 30 seconds) use continuous animation")
    func continuousWhenFast() {
        let c = TimeRingMotion.circumference(diameter: 14, lineWidth: 2)
        let toast = BoardTimeRing(cardID: id, remaining: 4, total: 4, isRunning: true)
        #expect(TimeRingMotion.plan(toast, circumference: c, reduceMotion: false) == .continuous)
        let banner = BoardTimeRing(cardID: id, remaining: 30, total: 30, isRunning: true)
        #expect(TimeRingMotion.plan(banner, circumference: c, reduceMotion: false) == .continuous)
    }

    @Test("If the arc shrinks by less than 1pt per second, update once every 0.5pt (24-hour question)")
    func stepsWhenSlow() throws {
        let c = TimeRingMotion.circumference(diameter: 14, lineWidth: 2)
        let day: TimeInterval = 86_400
        let question = BoardTimeRing(cardID: id, remaining: day, total: day, isRunning: true)
        guard case .steps(let interval) = TimeRingMotion.plan(question, circumference: c, reduceMotion: false) else {
            Issue.record("Should update in steps")
            return
        }
        #expect(abs(interval - TimeRingMotion.stepLength * day / c) < 1e-6)
    }

    @Test("With Reduce Motion, update in steps at intervals of 1 second or more even if fast")
    func stepsUnderReduceMotion() {
        let c = TimeRingMotion.circumference(diameter: 14, lineWidth: 2)
        let toast = BoardTimeRing(cardID: id, remaining: 4, total: 4, isRunning: true)
        #expect(TimeRingMotion.plan(toast, circumference: c, reduceMotion: true) == .steps(interval: 1))
    }
}
