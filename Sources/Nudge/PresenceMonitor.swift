import AppKit
import CoreGraphics

/// Watches whether the user is present. They count as away after more than 30 seconds without input, when the screen is locked, or during sleep (including display sleep).
/// Decided 2026-12-23: time on feed cards only passes while the user is present.
@MainActor
final class PresenceMonitor {
    static let idleThreshold: TimeInterval = 30

    var onChange: ((Bool) -> Void)?
    private(set) var present = true

    private var locked = false
    private var asleep = false
    private var idle = false
    private var pollTimer: Timer?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    init() {
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        observe(workspace, NSWorkspace.willSleepNotification) { $0.asleep = true }
        observe(workspace, NSWorkspace.didWakeNotification) { $0.asleep = false }
        observe(workspace, NSWorkspace.screensDidSleepNotification) { $0.asleep = true }
        observe(workspace, NSWorkspace.screensDidWakeNotification) { $0.asleep = false }
        observe(distributed, Notification.Name("com.apple.screenIsLocked")) { $0.locked = true }
        observe(distributed, Notification.Name("com.apple.screenIsUnlocked")) { $0.locked = false }
    }

    /// Read the idle time every second only when there is something to watch (cards in the feed).
    func setActive(_ active: Bool) {
        if active {
            guard pollTimer == nil else { return }
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.pollIdle() }
            }
            timer.tolerance = 0.3
            RunLoop.main.add(timer, forMode: .common)
            pollTimer = timer
            pollIdle()
        } else {
            pollTimer?.invalidate()
            pollTimer = nil
        }
    }

    private func pollIdle() {
        // kCGAnyInputEventType (~0): any input from the keyboard, mouse or trackpad.
        let anyInput = CGEventType(rawValue: ~0) ?? .mouseMoved
        let seconds = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
        idle = seconds > Self.idleThreshold
        evaluate()
    }

    private func observe(_ centre: NotificationCenter, _ name: Notification.Name, _ change: @escaping @MainActor @Sendable (PresenceMonitor) -> Void) {
        let token = centre.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                change(self)
                Log.info("Presence notification: \(name.rawValue)")
                self.evaluate()
            }
        }
        observers.append((centre, token))
    }

    private func evaluate() {
        let now = !locked && !asleep && !idle
        guard now != present else { return }
        present = now
        Log.info("User \(now ? "returned" : "away") (locked \(locked), asleep \(asleep), idle \(idle))")
        onChange?(now)
    }
}
