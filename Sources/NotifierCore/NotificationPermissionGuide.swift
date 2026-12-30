import Foundation

// System notification permission guide (decided 2026-12-28: like current apps, ask for permission while guiding to the right place in System Settings).
// Only the settings window's status text and button, and the timing rules of the guide card, live here. UserNotifications and AppKit are handled by the app.

/// The permission state seen by the settings window and the guide card.
public enum SystemNotificationPermissionState: Sendable, Equatable {
    /// Unusable because this is an executable without a bundle (not Nudge.app).
    case unavailable
    /// Not read yet (just after launch).
    case checking
    /// Not asked yet.
    case notRequested
    /// Turned off in System Settings, or refused when first asked.
    case denied
    /// Allowed. The alert style is banner (goes away after a moment).
    case allowed
    /// Allowed. The alert style is "None", so nothing appears on screen and notifications only collect in Notification Centre.
    case allowedNoBanners
    /// Allowed. The alert style is "Alerts" (stays until closed).
    case allowedAlerts
    /// Delivered quietly (provisional permission).
    case provisional

    /// Whether it can send.
    public var isGranted: Bool {
        switch self {
        case .allowed, .allowedNoBanners, .allowedAlerts, .provisional: return true
        case .unavailable, .checking, .notRequested, .denied: return false
        }
    }
}

/// What to do when the settings window button is pressed.
public enum SystemNotificationSettingsAction: Sendable, Equatable {
    /// Nothing to do (no bundle, still reading, already allowed).
    case none
    /// Show the macOS permission prompt. If refused, carry on to the guide.
    case requestPermission
    /// Open Nudge's notification pane in System Settings and show the guide card.
    case showGuide
}

/// What the settings window says about system notifications: the "macOS Notifications" row, and the note beside the System notification button of "Try it".
public struct SystemNotificationSettingsPresentation: Sendable, Equatable {
    public var statusText: String
    public var detailText: String?
    /// nil once allowed, as there is nothing left to ask for.
    public var buttonTitle: String?
    public var action: SystemNotificationSettingsAction
    /// Whether a system notification can be tried.
    public var canTry: Bool
    /// Why it cannot be tried, or why it may not be seen on screen. nil if it simply appears.
    public var tryNote: String?

    public var buttonEnabled: Bool { action != .none }
}

public enum SystemNotificationPermissionRules {
    /// Settings window text and button for each state.
    public static func presentation(for state: SystemNotificationPermissionState) -> SystemNotificationSettingsPresentation {
        switch state {
        case .unavailable:
            return .init(statusText: "Unavailable (not running as Nudge.app)",
                         detailText: "Run Nudge.app to use macOS notifications.",
                         buttonTitle: "Allow notifications…", action: .none,
                         canTry: false, tryNote: "Only available in Nudge.app.")
        case .checking:
            return .init(statusText: "Checking…", detailText: nil,
                         buttonTitle: "Allow notifications…", action: .none,
                         canTry: false, tryNote: "Checking permission…")
        case .notRequested:
            return .init(statusText: "Not requested",
                         detailText: "macOS asks once. If you say no, Nudge shows where to turn it on.",
                         buttonTitle: "Allow notifications…", action: .requestPermission,
                         canTry: true, tryNote: "macOS asks for permission first.")
        case .denied:
            return .init(statusText: "Turned off in System Settings",
                         detailText: "Nudge opens System Settings > Notifications > Nudge and shows what to switch on.",
                         buttonTitle: "Show me how", action: .showGuide,
                         canTry: false, tryNote: "Turned off in System Settings.")
        case .allowed:
            return .init(statusText: "Allowed",
                         detailText: "Banners go away on their own. For alerts that stay, choose Alerts in System Settings.",
                         buttonTitle: nil, action: .none, canTry: true, tryNote: nil)
        case .allowedNoBanners:
            return .init(statusText: "Allowed (no banners)",
                         detailText: "Notifications only collect in Notification Centre. To see them on screen, choose Banners or Alerts in System Settings.",
                         buttonTitle: nil, action: .none,
                         canTry: true, tryNote: "Banners are off, so it only appears in Notification Centre.")
        case .allowedAlerts:
            return .init(statusText: "Allowed (alerts)", detailText: nil,
                         buttonTitle: nil, action: .none, canTry: true, tryNote: nil)
        case .provisional:
            return .init(statusText: "Allowed (delivered quietly)",
                         detailText: "Notifications go to Notification Centre without a banner.",
                         buttonTitle: nil, action: .none,
                         canTry: true, tryNote: "Delivered quietly, so it only appears in Notification Centre.")
        }
    }

    /// Whether to show the guide after the permission prompt (or when about to send a system notification request).
    /// Only when not allowed and not yet shown during this run. Not shown without a bundle or while reading, as Nudge is absent from System Settings or the state is unknown.
    /// If it is still not requested, guide only when the permission prompt was simply dismissed. If the permission request ended in an error (requestFailed),
    /// Nudge may be missing from the System Settings list, so it is not shown, to avoid keeping the user waiting 3 minutes for a switch that does not exist.
    public static func shouldOfferGuide(after state: SystemNotificationPermissionState, alreadyOfferedThisLaunch: Bool,
                                        requestFailed: Bool = false) -> Bool {
        guard !alreadyOfferedThisLaunch else { return false }
        switch state {
        case .denied: return true
        case .notRequested: return !requestFailed
        case .unavailable, .checking, .allowed, .allowedNoBanners, .allowedAlerts, .provisional: return false
        }
    }
}

/// Timing rules of the guide card. Re-reads the permission every second; once on, shows "on" briefly and then closes.
public enum PermissionGuideTiming {
    /// Interval for re-reading the permission (seconds).
    public static let pollInterval: TimeInterval = 1
    /// How long "Notifications are on" is shown after switching on (seconds).
    public static let successHold: TimeInterval = 1.5
    /// How long before it closes by itself if nothing happens (seconds).
    public static let autoClose: TimeInterval = 180

    public enum Step: Sendable, Equatable {
        /// Keep waiting.
        case keepWaiting
        /// Switched on. Change to "on" and close after successHold.
        case showSuccess
        /// Waited too long. Close.
        case close
    }

    /// What to do on each read. Being switched on takes precedence over timing out.
    public static func step(elapsed: TimeInterval, state: SystemNotificationPermissionState) -> Step {
        if state.isGranted { return .showSuccess }
        if elapsed >= autoClose { return .close }
        return .keepWaiting
    }
}
