import Foundation

public enum AppConfig {
    public static let appName = "Nudge"
    public static let version = "0.1.0"
    public static let defaultPort: UInt16 = 47817
    /// The capabilities in /health. Senders use them to find out whether they may use new fields.
    public static let capabilities = ["questions", "order", "group", "missed"]
    /// The capabilities reported by this run. system is only added when running as Nudge.app (an executable without a bundle cannot send system notifications).
    public static func capabilities(systemNotifications: Bool) -> [String] {
        systemNotifications ? capabilities + ["system"] : capabilities
    }
    public static let portEnvironmentKey = "NUDGE_PORT"
    /// "1" uses NSVisualEffectView instead of NSGlassEffectView (a way out if problems arise).
    public static let noGlassEnvironmentKey = "NUDGE_NO_GLASS"
    /// One of glass, clear or blur. When given, it takes precedence over NUDGE_NO_GLASS.
    public static let backgroundEnvironmentKey = "NUDGE_BACKGROUND"

    /// Picks the port from the environment variable. The default if empty or invalid.
    public static func port(environment: [String: String]) -> UInt16 {
        guard let raw = environment[portEnvironmentKey]?.trimmingCharacters(in: .whitespaces),
              let value = UInt16(raw), value > 0
        else {
            return defaultPort
        }
        return value
    }

    /// Banner icon shape. app (default): an app-icon style rounded square with a kind badge; symbol: the kind symbol only.
    public enum IconStyle: String, Sendable { case app, symbol }
    public static func iconStyle(environment: [String: String]) -> IconStyle {
        IconStyle(rawValue: (environment["NUDGE_ICON_STYLE"] ?? "").lowercased()) ?? .app
    }

    /// How clear Liquid Glass is (the same value as the clear and tinted choice under Appearance in System Settings). 0 is the clearest.
    /// Applies to Nudge only and leaves System Settings alone. Default 0. "system" follows the system value.
    public static let glassTintEnvironmentKey = "NUDGE_GLASS_TINT"
    public static let defaultGlassTint = 0.0
    public static func glassTintAmount(environment: [String: String]) -> Double? {
        let raw = (environment[glassTintEnvironmentKey] ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        if raw.isEmpty { return defaultGlassTint }
        if raw == "system" { return nil }
        guard let value = Double(raw), value.isFinite else { return defaultGlassTint }
        return min(max(value, 0), 1)
    }

    public static func glassDisabled(environment: [String: String]) -> Bool {
        let raw = environment[noGlassEnvironmentKey]?.lowercased() ?? ""
        return raw == "1" || raw == "true" || raw == "yes"
    }
}

/// Returns per-style results for a styles request, and the existing response shape for an existing style request.
public struct ReceiveBatchResult: Sendable, Equatable {
    public var results: [ReceiveResult]
    public var usesStyles: Bool
    /// The id if it is a question (the same as the id of the banner result). Used by GET /notify/<id> and wait.
    public var questionID: UUID?
    /// Not accepted because the limit on open questions was exceeded (429). results is empty in that case.
    public var rejection: QuestionCapError?
    /// A warning raised while showing it (e.g. system changed to banner because it is running without a bundle). Added to the top-level warning along with the parser's warning.
    public var warning: String?

    public init(results: [ReceiveResult], usesStyles: Bool, questionID: UUID? = nil, rejection: QuestionCapError? = nil,
                warning: String? = nil) {
        self.results = results
        self.usesStyles = usesStyles
        self.questionID = questionID
        self.rejection = rejection
        self.warning = warning
    }

    public static func rejected(_ error: QuestionCapError) -> ReceiveBatchResult {
        ReceiveBatchResult(results: [], usesStyles: false, rejection: error)
    }

    public var apiResponse: APIResponse {
        if !usesStyles, let single = results.first { return single.apiResponse }
        return APIResponse(ok: true, results: results.map(\.apiResponse))
    }

    /// The response with the warning added to the top-level warning. Existing fields are left as they are.
    /// If there is both a parser warning (warning) and one raised while showing (self.warning), they are joined with "; ".
    public func apiResponse(warning: String?) -> APIResponse {
        var response = apiResponse
        let warnings = [warning, self.warning].compactMap { $0 }
        response.warning = warnings.isEmpty ? nil : warnings.joined(separator: "; ")
        return response
    }

    /// The response with the question state (state, answer) attached too. For a styles request the question id also goes at the top level.
    public func apiResponse(warning: String?, question status: QuestionStatus?) -> APIResponse {
        var response = apiResponse(warning: warning)
        if let status {
            response.attach(status)
            if usesStyles { response.id = status.id.uuidString.lowercased() }
        }
        return response
    }
}

/// The result of handling /notify. Sent out as the response JSON.
public struct ReceiveResult: Sendable, Equatable {
    public enum Disposition: String, Sendable, Equatable {
        /// Shown on screen straight away.
        case shown
        /// Joined the queue.
        case queued
        /// Merged into the same key.
        case merged
        /// Not shown because of Do Not Disturb; only kept in the recent list.
        case suppressed
    }

    public var id: UUID
    public var disposition: Disposition
    public var style: DisplayStyle
    public var count: Int
    public var pending: Int
    /// Where it was placed. If nil it is omitted from the response (e.g. done and info not shown because of Do Not Disturb).
    public var placement: BoardPlacement?

    public init(id: UUID, disposition: Disposition, style: DisplayStyle, count: Int, pending: Int,
                placement: BoardPlacement? = nil) {
        self.id = id
        self.disposition = disposition
        self.style = style
        self.count = count
        self.pending = pending
        self.placement = placement
    }

    public init(outcome: EnqueueOutcome, pending: Int) {
        let item = outcome.item
        let disposition: Disposition
        switch outcome {
        case .showNow: disposition = .shown
        case .queued: disposition = .queued
        case .mergedIntoCurrent, .mergedIntoPending: disposition = .merged
        }
        self.init(id: item.id, disposition: disposition, style: item.style, count: item.count, pending: pending,
                  placement: item.style == .cursor ? .cursor : nil)
    }

    public var apiResponse: APIResponse {
        APIResponse(
            ok: true,
            id: id.uuidString.lowercased(),
            status: disposition.rawValue,
            style: style.rawValue,
            count: count,
            pending: pending,
            placement: placement?.rawValue
        )
    }
}
