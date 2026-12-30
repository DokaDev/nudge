import AppKit
import NotifierCore
import SwiftUI

/// Bundle id of the System Settings app. When it quits, close the guide card.
private let systemSettingsBundleID = "com.apple.systempreferences"

/// System notification permission guide card (decided 2026-12-28: like modern apps, ask for permission and guide the user to that spot in System Settings).
/// Opens the Nudge notification screen in System Settings and shows a glass card, which does not steal focus, at the top right of the display holding that screen.
/// While shown, it rereads the permission every second; once enabled, it briefly shows "Notifications are on" and closes.
/// Closes after 3 minutes or when System Settings quits. Only one is shown at a time.
@MainActor
final class PermissionGuideController {
    static let width: CGFloat = 320
    private static let cornerRadius: CGFloat = 18
    private static let screenMargin: CGFloat = 16

    private let readState: @MainActor () async -> SystemNotificationPermissionState
    private let openSettings: @MainActor () -> Void
    private let onGranted: @MainActor () -> Void

    private let model = PermissionGuideModel()
    private var panel: FloatingPanel?
    private var pollTask: Task<Void, Never>?
    private var terminateObserver: NSObjectProtocol?
    private var startedAt = Date()
    /// The frame of the screen the card is currently on. On each read, find the System Settings window's screen again and move only if it has changed.
    private var placedScreenFrame: NSRect?

    /// readState: rereads the permission (the cheap UNUserNotificationCenter.notificationSettings).
    /// openSettings: opens the Nudge notification screen in System Settings. onGranted: when enabled (redraws the settings window state).
    init(readState: @escaping @MainActor () async -> SystemNotificationPermissionState,
         openSettings: @escaping @MainActor () -> Void,
         onGranted: @escaping @MainActor () -> Void) {
        self.readState = readState
        self.openSettings = openSettings
        self.onGranted = onGranted
    }

    var isShowing: Bool { panel != nil }

    /// Opens System Settings and shows the card. If already shown, just reopens settings and restarts the timer.
    func show() {
        openSettings()
        startedAt = Date()
        if panel != nil {
            place()
            return
        }
        model.succeeded = false
        let panel = makePanel()
        self.panel = panel
        placedScreenFrame = nil
        place()
        panel.orderFrontRegardless()
        panel.invalidateShadow()
        observeSettingsTermination()
        startPolling()
        Log.info("Showed the notification permission guide card")
    }

    func close() {
        pollTask?.cancel()
        pollTask = nil
        if let terminateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(terminateObserver)
        }
        terminateObserver = nil
        panel?.orderOut(nil)
        panel = nil
    }

    // MARK: - Internal

    private func makePanel() -> FloatingPanel {
        let root = PermissionGuideView(
            model: model,
            onOpenSettings: { [weak self] in self?.reopenSettings() },
            onClose: { [weak self] in self?.close() }
        )
        let hosting = FirstMouseHostingView(rootView: root)
        hosting.translatesAutoresizingMaskIntoConstraints = false
        let size = hosting.fittingSize
        let background = GlassBackground.make(cornerRadius: Self.cornerRadius, content: hosting)
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        container.addSubview(background)
        NSLayoutConstraint.activate([
            background.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            background.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            background.topAnchor.constraint(equalTo: container.topAnchor),
            background.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        let panel = FloatingPanel(size: size)
        panel.contentView = container
        panel.setContentSize(size)
        return panel
    }

    private func reopenSettings() {
        openSettings()
        startedAt = Date()
        place()
    }

    /// The top right of the screen holding the System Settings window (failing that, the screen with the menu bar).
    private func place() {
        guard let screen = settingsScreen() ?? NSScreen.main ?? NSScreen.screens.first else { return }
        move(to: screen)
    }

    /// Called on every read. Follows the System Settings window if it moves to another screen. If the window cannot be found (minimised, another Space), stays put.
    private func followSettingsScreen() {
        guard let screen = settingsScreen(), screen.frame != placedScreenFrame else { return }
        move(to: screen)
    }

    private func move(to screen: NSScreen) {
        guard let panel else { return }
        placedScreenFrame = screen.frame
        let visible = screen.visibleFrame
        let size = panel.frame.size
        let origin = NSPoint(x: (visible.maxX - size.width - Self.screenMargin).rounded(),
                             y: (visible.maxY - size.height - Self.screenMargin).rounded())
        panel.setFrameOrigin(origin)
    }

    /// The screen holding the normal window (layer 0) of System Settings. Window positions and owner pids in the window list are readable without Screen Recording permission (only window names need it).
    private func settingsScreen() -> NSScreen? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: systemSettingsBundleID).first,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        let pid = app.processIdentifier
        // The window list has its origin at the top left of the main screen and grows downwards. AppKit's origin is the bottom left of the main screen.
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        for window in windows {
            guard (window[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) == pid,
                  (window[kCGWindowLayer as String] as? Int) == 0,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  rect.width > 100, rect.height > 100 else { continue }
            let centre = NSPoint(x: rect.midX, y: primaryHeight - rect.midY)
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(centre) }) { return screen }
        }
        return nil
    }

    private func observeSettingsTermination() {
        terminateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == systemSettingsBundleID else { return }
            MainActor.assumeIsolated {
                Log.info("Closed the notification permission guide card because System Settings quit")
                self?.close()
            }
        }
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(PermissionGuideTiming.pollInterval))
                guard !Task.isCancelled, let self else { return }
                let state = await self.readState()
                guard !Task.isCancelled, self.panel != nil else { return }
                self.followSettingsScreen()
                switch PermissionGuideTiming.step(elapsed: Date().timeIntervalSince(self.startedAt), state: state) {
                case .keepWaiting:
                    continue
                case .close:
                    Log.info("Closed the notification permission guide card (timed out)")
                    self.close()
                    return
                case .showSuccess:
                    Log.info("System notifications turned on (guide card)")
                    self.model.succeeded = true
                    self.onGranted()
                    try? await Task.sleep(for: .seconds(PermissionGuideTiming.successHold))
                    guard !Task.isCancelled else { return }
                    self.close()
                    return
                }
            }
        }
    }
}

/// State of the card screen.
@MainActor
@Observable
final class PermissionGuideModel {
    var succeeded = false
    let appIcon: NSImage = NSApp.applicationIconImage
}

/// Guide card contents. The success screen is overlaid within the same size so the panel size does not change.
struct PermissionGuideView: View {
    let model: PermissionGuideModel
    var onOpenSettings: () -> Void
    var onClose: () -> Void

    var body: some View {
        ZStack {
            steps
                .opacity(model.succeeded ? 0 : 1)
                .allowsHitTesting(!model.succeeded)
            success
                .opacity(model.succeeded ? 1 : 0)
                .accessibilityHidden(!model.succeeded)
        }
        .padding(16)
        .frame(width: PermissionGuideController.width)
        .animation(.easeInOut(duration: 0.25), value: model.succeeded)
        // This panel never becomes key, so stop controls being drawn in inactive colours (same as the banner buttons).
        .environment(\.controlActiveState, .key)
        .environment(\.appearsActive, true)
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(nsImage: model.appIcon)
                    .resizable()
                    .frame(width: 40, height: 40)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Turn on notifications for Nudge")
                        .font(.headline)
                    Text("System Settings > Notifications > Nudge")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    step(1, "Find Nudge in the list (already selected)")
                    step(2, "Turn on Allow notifications")
                    step(3, "For alerts that stay, choose Alerts")
                }
                Spacer(minLength: 0)
                ToggleIllustration()
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button(action: onClose) {
                    Text("Close")
                        .font(.system(size: NSFont.systemFontSize))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .contentShape(Capsule())
                        .glassEffect(.regular.interactive(), in: Capsule())
                }
                .buttonStyle(.plain)
                Button(action: onOpenSettings) {
                    Text("Open Settings again")
                        .font(.system(size: NSFont.systemFontSize, weight: .semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                }
                .buttonStyle(AccentCapsuleStyle())
            }
            .padding(.vertical, 3)
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(number).")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var success: some View {
        VStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 34))
                .foregroundStyle(.green)
                .accessibilityHidden(true)
            Text("Notifications are on")
                .font(.headline)
        }
    }
}

/// A small picture of a switch turning on. With "Reduce motion" on, it stays still in the on position.
private struct ToggleIllustration: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var on = false

    var body: some View {
        let isOn = reduceMotion || on
        ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule()
                .fill(isOn ? AccentCapsuleStyle.accent : Color.secondary.opacity(0.35))
            Circle()
                .fill(.white)
                .shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
                .padding(2)
        }
        .frame(width: 38, height: 22)
        .accessibilityHidden(true)
        .task(id: reduceMotion) {
            guard !reduceMotion else { return }
            on = false
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(on ? 1.6 : 0.9))
                guard !Task.isCancelled else { return }
                withAnimation(.spring(duration: 0.35)) { on.toggle() }
            }
        }
    }
}
