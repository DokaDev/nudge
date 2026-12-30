import Foundation

/// The kind of notification. It decides the display style, colour and icon.
public enum NotifyKind: String, Sendable, Codable, CaseIterable, Equatable {
    case action
    case failure
    case done
    case info
}

/// How to order items of equal priority in the banner stack (feed).
/// fifo puts the earlier arrival first, lifo the newer one. The kind decides the default (NotifyKind.defaultOrder).
public enum NotifyOrder: String, Sendable, Codable, CaseIterable, Equatable {
    case fifo
    case lifo
}

extension NotifyKind {
    /// Feed priority. Higher goes first (decided 2026-12-23: failure > action > done, info).
    public var feedPriority: Int {
        switch self {
        case .failure: return 3
        case .action: return 2
        case .done, .info: return 1
        }
    }

    /// Decided 2026-12-23: action and failure oldest first (fifo), done and info newest first (lifo).
    public var defaultOrder: NotifyOrder {
        switch self {
        case .action, .failure: return .fifo
        case .done, .info: return .lifo
        }
    }

    /// Kinds collected under "Missed" if missed. Only action and failure, which a person has to see.
    public var countsAsMissable: Bool {
        self == .action || self == .failure
    }

    /// Which is more severe, for deciding a group card's colour and duration. failure > action > done > info.
    public var severity: Int {
        switch self {
        case .failure: return 4
        case .action: return 3
        case .done: return 2
        case .info: return 1
        }
    }
}

/// How it is put on screen. banner and cursor are drawn by Nudge itself and each has its own queue.
/// system is sent to macOS Notification Centre (UserNotifications) (added 2026-12-28). Only usable when running as Nudge.app,
/// and macOS handles queueing and stacking.
public enum DisplayStyle: String, Sendable, Codable, CaseIterable, Equatable, Hashable {
    case banner
    case cursor
    case system
}

/// Icons bundled with the app. The name is the same as the request's icon value.
/// Only nudge is bundled. All other icons come from the user icon folder.
public enum BuiltInIcon: String, Sendable, Codable, CaseIterable, Equatable {
    case nudge
}

/// The icon name of the service that sent the notification. Either a bundled icon (BuiltInIcon) or one in the user icon folder.
/// If omitted, Nudge's bell is used. IconCatalogue handles the name rules and selection.
public struct NotifyIcon: RawRepresentable, Sendable, Codable, Hashable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ builtIn: BuiltInIcon) {
        self.rawValue = builtIn.rawValue
    }

    /// The value if it is a bundled icon, nil for a user icon.
    public var builtIn: BuiltInIcon? { BuiltInIcon(rawValue: rawValue) }

    public static let nudge = NotifyIcon(.nudge)
}

/// A validated notification request.
public struct NotifyRequest: Sendable, Equatable {
    public static let titleMaxLength = 120
    public static let bodyMaxLength = 500
    public static let refMaxLength = 32

    public var title: String
    public var body: String?
    public var kind: NotifyKind
    /// The style stated in the request. If nil, chosen by kind.
    public var style: DisplayStyle?
    /// Styles to send at once. Not specified together with the existing style.
    public var styles: [DisplayStyle]?
    /// Display time (milliseconds). nil is the default, 0 means no automatic closing.
    public var durationMs: Int?
    public static let maxDurationMs = 86_400_000
    /// Only http/https survives.
    public var url: URL?
    /// The same key is merged.
    public var key: String?
    public var source: String?
    /// A short reference such as an identifier (e.g. app-1). Shown on the right of the title row, apart from the body.
    public var ref: String?
    public var icon: NotifyIcon
    /// Ordering among equal priority in the feed. If nil, the kind's default.
    public var order: NotifyOrder?
    /// Burst grouping key. If nil, grouped by source and host.
    public var group: String?
    /// Name of the sending machine. nil means this Mac (local).
    public var host: String?
    public static let groupMaxLength = 64
    public static let hostMaxLength = 64
    /// Buttons and expiry if it is a question. nil for an ordinary notification (added 2026-12-23).
    public var question: QuestionSpec?
    /// The case being tried from the settings window. Only set inside the app, never by a sender.
    public internal(set) var test: NotificationTest?

    public init(
        title: String,
        body: String? = nil,
        kind: NotifyKind = .info,
        style: DisplayStyle? = nil,
        url: URL? = nil,
        key: String? = nil,
        source: String? = nil,
        ref: String? = nil,
        icon: NotifyIcon = .nudge,
        styles: [DisplayStyle]? = nil,
        durationMs: Int? = nil,
        order: NotifyOrder? = nil,
        group: String? = nil,
        host: String? = nil,
        question: QuestionSpec? = nil
    ) {
        self.title = title
        self.body = body
        self.kind = kind
        self.style = style
        self.styles = styles
        self.durationMs = durationMs
        self.url = url
        self.key = key
        self.source = source
        self.ref = ref
        self.icon = icon
        self.order = order
        self.group = group
        self.host = host
        self.question = question
    }

    public var isQuestion: Bool { question != nil }

    /// The feed order actually used.
    public var resolvedOrder: NotifyOrder { order ?? kind.defaultOrder }

    /// Whether the banner goes to the top area (Decide). durationMs: 0 banners and questions.
    public var isSticky: Bool { durationMs == 0 || question != nil }

    /// Burst grouping key. group if present, otherwise source and host.
    /// With neither source nor group it is not grouped (grouping notifications from unknown senders would leave no way to title it).
    /// Questions are not grouped.
    public var groupingKey: String? {
        if question != nil { return nil }
        if let group { return "group:" + group }
        guard let source else { return nil }
        return "source:" + source + "@" + (host ?? "local")
    }

    /// The display style actually used.
    public var resolvedStyle: DisplayStyle {
        DisplayRouting.style(kind: kind, explicit: style)
    }

    public var resolvedStyles: [DisplayStyle] {
        guard let styles, !styles.isEmpty else { return [resolvedStyle] }
        var seen = Set<DisplayStyle>()
        return styles.filter { seen.insert($0).inserted }
    }

    /// Split by style when queued. A reminder also replays only that style.
    public func forStyle(_ style: DisplayStyle) -> NotifyRequest {
        var copy = self
        copy.styles = nil
        copy.style = style
        return copy
    }

    public func autoDismissInterval(for style: DisplayStyle) -> TimeInterval? {
        // A question banner is not closed by time (expiry is counted separately).
        if question != nil, style == .banner { return nil }
        // System notifications are closed by macOS.
        if style == .system { return nil }
        guard let durationMs else {
            return DisplayRouting.autoDismissInterval(kind: kind, style: style)
        }
        return durationMs == 0 ? nil : TimeInterval(durationMs) / 1_000
    }
}

/// Display information per kind. The app turns it into NSColor (Core does not depend on AppKit).
public struct KindAppearance: Sendable, Equatable {
    public enum Tint: String, Sendable, Equatable {
        case orange, red, green, blue
    }

    public let symbolName: String
    public let tint: Tint
    public let label: String

    public static func of(_ kind: NotifyKind) -> KindAppearance {
        switch kind {
        case .action:
            return KindAppearance(symbolName: "hand.raised.fill", tint: .orange, label: "Needs you")
        case .failure:
            return KindAppearance(symbolName: "xmark.octagon.fill", tint: .red, label: "Failed")
        case .done:
            return KindAppearance(symbolName: "checkmark.circle.fill", tint: .green, label: "Done")
        case .info:
            return KindAppearance(symbolName: "info.circle.fill", tint: .blue, label: "Info")
        }
    }
}
