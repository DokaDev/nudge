import Foundation

// System notifications (system in styles, decided 2026-12-28). Only the pure rules of the side sending to macOS Notification Centre live here.
// Calling UserNotifications is the app's job (Sources/Nudge/SystemNotifier.swift); this file does not depend on AppKit or UN.

/// Whether system notifications can be sent at present.
public enum SystemNotificationAvailability: Sendable, Equatable {
    /// Running as Nudge.app and not refused (including not yet asked; it asks on first use).
    case available
    /// Running as an executable without a bundle. UserNotifications needs an app bundle.
    case notBundled
    /// The user turned off Nudge notifications in System Settings.
    case denied

    public static let notBundledWarning = "system notifications need Nudge.app"
    public static let deniedWarning = "macOS notifications are turned off for Nudge (System Settings > Notifications)"

    var warning: String? {
        switch self {
        case .available: return nil
        case .notBundled: return Self.notBundledWarning
        case .denied: return Self.deniedWarning
        }
    }
}

/// The result of amending a request when system cannot be sent.
public struct SystemStyleAdaptation: Sendable, Equatable {
    public var request: NotifyRequest
    /// Text to add to warning in the response JSON. nil if nothing was changed.
    public var warning: String?
}

public enum SystemNotificationRules {
    /// If system cannot be sent, removes system from styles and adds a warning. If system was the only one, changes it to banner.
    /// Requests that did not choose system, and any request when sending is possible, are returned unchanged.
    public static func adapt(_ request: NotifyRequest, availability: SystemNotificationAvailability) -> SystemStyleAdaptation {
        guard availability != .available, request.resolvedStyles.contains(.system) else {
            return SystemStyleAdaptation(request: request, warning: nil)
        }
        var copy = request
        if copy.style == .system {
            copy.style = .banner
        }
        if let styles = copy.styles {
            let rest = styles.filter { $0 != .system }
            if rest.isEmpty {
                // The request used styles, so keep styles to preserve the response shape (the results array).
                copy.styles = [.banner]
            } else {
                copy.styles = rest
            }
        }
        return SystemStyleAdaptation(request: copy, warning: availability.warning)
    }

    /// Notification Centre grouping (threadIdentifier). group if present, else source and host, else everything under nudge.
    /// The same rule as the banner burst grouping key (groupingKey), except that questions go into the same group too.
    public static func threadIdentifier(for request: NotifyRequest) -> String {
        if let group = request.group { return "group:" + group }
        if let source = request.source { return "source:" + source + "@" + (request.host ?? "local") }
        if let host = request.host { return "host:" + host }
        return "nudge"
    }

    /// The small line under the title. ref if present, otherwise source and host.
    public static func subtitle(for request: NotifyRequest) -> String? {
        if let ref = request.ref { return ref }
        switch (request.source, request.host) {
        case let (source?, host?): return "\(source) (\(host))"
        case let (source?, nil): return source
        case let (nil, host?): return host
        case (nil, nil): return nil
        }
    }

    /// The key is used as the identifier so the same key replaces the earlier notification. Questions use the question id, others the notification id.
    public static func identifier(for request: NotifyRequest, id: UUID) -> String {
        if request.question == nil, let key = request.key { return "key:" + key }
        return identifier(forID: id)
    }

    /// Identifier for notifications without a key and for questions. Also used to find a question when withdrawing it.
    public static func identifier(forID id: UUID) -> String {
        id.uuidString.lowercased()
    }

    /// Interruption level per kind. action and failure are time sensitive (if permitted), otherwise active.
    /// done and info are active too (the banner appears, only without sound). They were passive at first, but no banner appeared at all,
    /// so the settings window's test notification could not be seen (changed 2026-12-29).
    public static func interruption(for kind: NotifyKind, timeSensitiveAllowed: Bool) -> SystemInterruptionLevel {
        switch kind {
        case .action, .failure: return timeSensitiveAllowed ? .timeSensitive : .active
        case .done, .info: return .active
        }
    }

    /// Only action and failure make a sound.
    public static func playsSound(for kind: NotifyKind) -> Bool {
        kind == .action || kind == .failure
    }

    /// The category for a set of question buttons. The same button set (id, label, role) reuses the same category.
    public static func category(for spec: QuestionSpec) -> SystemNotificationCategory {
        let buttons = Array(spec.buttons.prefix(SystemNotificationCategory.maxActions))
        let signature = buttons.map { "\($0.id)\u{1F}\($0.label)\u{1F}\($0.role?.rawValue ?? "")" }.joined(separator: "\u{1E}")
        let actions = buttons.map {
            SystemNotificationAction(identifier: SystemNotificationAction.identifierPrefix + $0.id,
                                     title: $0.label,
                                     destructive: $0.role == .destructive)
        }
        return SystemNotificationCategory(identifier: "nudge.question." + stableHash(signature), actions: actions)
    }

    /// Categories of the preset button sets (ok, okCancel, yesNo, yesNoCancel). Registered once at startup.
    /// Category registration is asynchronous, so this makes it less likely that a notification with a first-time set appears without action buttons.
    public static var presetCategories: [SystemNotificationCategory] {
        QuestionButtonPreset.allCases.map { category(for: QuestionSpec(buttons: $0.buttons)) }
    }

    /// Whether to show a banner instead when the system notification could not be sent after all (permission refused, send error).
    /// - otherStyles: the styles other than system chosen in the same request.
    /// - Question: if still open with no card to answer on, show a card (so that there is still somewhere to answer).
    /// - Otherwise: show a banner only if system alone was chosen (if already shown some other way, leave it).
    public static func needsBannerFallback(otherStyles: [DisplayStyle], isQuestion: Bool,
                                           questionOpen: Bool, hasLiveCard: Bool) -> Bool {
        if isQuestion { return questionOpen && !hasLiveCard }
        return otherStyles.isEmpty
    }

    /// Extracts the button id from a notification action identifier. nil if not a question button action (default click, dismiss etc.).
    public static func buttonID(fromActionIdentifier identifier: String) -> String? {
        guard identifier.hasPrefix(SystemNotificationAction.identifierPrefix) else { return nil }
        let id = String(identifier.dropFirst(SystemNotificationAction.identifierPrefix.count))
        return id.isEmpty ? nil : id
    }

    /// Turns one request into the content to send to Notification Centre.
    /// - id: notification id (the question id for a question). Used as the identifier when there is no key.
    public static func plan(for request: NotifyRequest, id: UUID, timeSensitiveAllowed: Bool) -> SystemNotificationPlan {
        SystemNotificationPlan(
            identifier: identifier(for: request, id: id),
            title: request.title,
            subtitle: subtitle(for: request),
            body: request.body,
            threadIdentifier: threadIdentifier(for: request),
            interruption: interruption(for: request.kind, timeSensitiveAllowed: timeSensitiveAllowed),
            playsSound: playsSound(for: request.kind),
            url: request.url,
            questionID: request.question == nil ? nil : id,
            category: request.question.map(category(for:)),
            icon: request.icon
        )
    }

    /// A short hash that does not change between runs (FNV-1a 64). Swift's hashValue differs on every run, so it cannot be used for category ids.
    static func stableHash(_ text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }
}

/// Same meaning as UNNotificationInterruptionLevel. Core does not depend on UserNotifications.
public enum SystemInterruptionLevel: String, Sendable, Equatable {
    case passive
    case active
    case timeSensitive
}

/// The notification action corresponding to one question button.
public struct SystemNotificationAction: Sendable, Hashable {
    public static let identifierPrefix = "nudge.button."
    public var identifier: String
    public var title: String
    public var destructive: Bool
}

/// The notification category corresponding to one set of question buttons.
public struct SystemNotificationCategory: Sendable, Equatable, Hashable {
    /// Matches the cap on actions shown by a macOS notification (question buttons are also at most 4).
    public static let maxActions = 4
    public var identifier: String
    public var actions: [SystemNotificationAction]
}

/// The content to send to Notification Centre.
public struct SystemNotificationPlan: Sendable, Equatable {
    public var identifier: String
    public var title: String
    public var subtitle: String?
    public var body: String?
    public var threadIdentifier: String
    public var interruption: SystemInterruptionLevel
    public var playsSound: Bool
    /// Opened when clicked.
    public var url: URL?
    /// The id if it is a question. Used to send button answers to the question ledger.
    public var questionID: UUID?
    public var category: SystemNotificationCategory?
    /// The icon to attach as a thumbnail.
    public var icon: NotifyIcon
}

/// The rule for moving values left in the old default domain ("Nudge", of the executable without a bundle) to the settings domain.
/// When running as Nudge.app, UserDefaults.standard becomes uk.dokalab.nudge, so the old Do Not Disturb value could no longer be read.
public enum LegacyDefaultsMigration {
    /// The old domain name: the one used by UserDefaults.standard of the executable without a bundle (~/Library/Preferences/Nudge.plist).
    public static let legacyDomain = "Nudge"
    /// Marker that the move is done. Set to 1 in the settings domain.
    public static let markerKey = "migratedLegacyDefaults"

    /// Keys to move. None if already moved. Keys already in the settings domain are not overwritten (the newer value wins).
    public static func keysToCopy(legacyKeys: [String], existingKeys: Set<String>, alreadyMigrated: Bool) -> [String] {
        guard !alreadyMigrated else { return [] }
        return legacyKeys.filter { $0 != markerKey && !existingKeys.contains($0) }.sorted()
    }
}

/// Whether the executable is running inside an app bundle (Nudge.app/Contents/MacOS/Nudge).
public enum AppBundleDetection {
    public static func isAppBundle(bundlePath: String, bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else { return false }
        return (bundlePath as NSString).pathExtension.lowercased() == "app"
    }
}
