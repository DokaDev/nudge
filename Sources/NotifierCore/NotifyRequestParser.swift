import Foundation
import CoreFoundation

/// Request body validation failure. message goes out as error in the response JSON.
public enum NotifyValidationError: Error, Sendable, Equatable {
    case invalidJSON
    case notAnObject
    case missingTitle
    case titleTooLong(Int)
    case bodyTooLong(Int)
    case refTooLong(Int)
    case invalidKind(String)
    case invalidStyle(String)
    case invalidStyles
    case conflictingStyles
    case invalidDuration
    case persistentCursor
    case wrongType(field: String)
    case invalidOrder(String)
    case groupTooLong(Int)
    case hostTooLong(Int)
    case invalidButtons(String)
    case invalidExpires
    case invalidWait
    case questionWithDuration
    case questionCursorOnly
    case questionFieldWithoutButtons(String)

    public var message: String {
        switch self {
        case .invalidJSON:
            return "The body is not valid JSON"
        case .notAnObject:
            return "The body must be a JSON object"
        case .missingTitle:
            return "title must be a non-empty string"
        case .titleTooLong(let n):
            return "title must be \(NotifyRequest.titleMaxLength) characters or fewer (currently \(n))"
        case .bodyTooLong(let n):
            return "body must be \(NotifyRequest.bodyMaxLength) characters or fewer (currently \(n))"
        case .refTooLong(let n):
            return "ref must be \(NotifyRequest.refMaxLength) characters or fewer (currently \(n))"
        case .invalidKind(let v):
            return "kind must be one of action, failure, done or info (got: \(v))"
        case .invalidStyle(let v):
            return "style must be one of banner, cursor or system (got: \(v))"
        case .invalidStyles:
            return "styles must be an array of strings containing at least one of banner, cursor or system"
        case .conflictingStyles:
            return "style and styles cannot be used together"
        case .invalidDuration:
            return "durationMs must be an integer from 0 to \(NotifyRequest.maxDurationMs) (0: no automatic closing)"
        case .persistentCursor:
            return "durationMs: 0 can only be used with banners. Specify styles: [\"banner\"] or style: \"banner\""
        case .wrongType(let field):
            return "\(field) must be a string"
        case .invalidOrder(let v):
            return "order must be one of fifo or lifo (got: \(v))"
        case .groupTooLong(let n):
            return "group must be \(NotifyRequest.groupMaxLength) characters or fewer (currently \(n))"
        case .hostTooLong(let n):
            return "host must be \(NotifyRequest.hostMaxLength) characters or fewer (currently \(n))"
        case .invalidButtons(let detail):
            return "buttons must be one of ok, okCancel, yesNo or yesNoCancel, or an array of 1 to \(QuestionButton.maxCount) {id, label, role} objects: \(detail)"
        case .invalidExpires:
            return "expiresInMs must be an integer from \(QuestionSpec.minExpiresInMs) to \(QuestionSpec.maxExpiresInMs)"
        case .invalidWait:
            return "wait must be a whole number of seconds from 0 to \(QuestionCentre.maxWaitSeconds)"
        case .questionWithDuration:
            return "durationMs cannot be used with a question (buttons). A question stays until it is answered or expires (expiresInMs)"
        case .questionCursorOnly:
            return "A question (buttons) is shown as a banner or system notification. It cannot be sent with only style: \"cursor\" or styles: [\"cursor\"]"
        case .questionFieldWithoutButtons(let field):
            return "\(field) can only be used together with a question (buttons)"
        }
    }
}

/// A validated request, plus the warning for any problem let through rather than rejected.
public struct ParsedNotifyRequest: Sendable, Equatable {
    public var request: NotifyRequest
    /// warning in the response JSON. For now only filled in for an unknown icon.
    public var warning: String?
    /// Maximum time to hold the response (seconds). Only used for questions. 0 means answer straight away.
    public var wait: Int

    public init(request: NotifyRequest, warning: String? = nil, wait: Int = 0) {
        self.request = request
        self.warning = warning
        self.wait = wait
    }
}

public enum NotifyRequestParser {
    /// Validates the JSON body into a NotifyRequest. The warning is discarded.
    public static func parse(_ data: Data, customIcons: Set<String> = []) -> Result<NotifyRequest, NotifyValidationError> {
        parseWithWarning(data, customIcons: customIcons).map(\.request)
    }

    /// Validates the JSON body into a NotifyRequest.
    /// - url is kept only if it is http/https with a host; anything else is silently discarded.
    /// - null and empty (including whitespace-only) optional fields are treated as absent.
    /// - icon is chosen from the app icons and customIcons (user icon names passed in by the app).
    ///   An unknown name is not rejected: it is changed to nudge and warning is filled in. A non-string is rejected as now.
    public static func parseWithWarning(
        _ data: Data,
        customIcons: Set<String> = []
    ) -> Result<ParsedNotifyRequest, NotifyValidationError> {
        let raw: Any
        do {
            raw = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            return .failure(.invalidJSON)
        }
        guard let object = raw as? [String: Any] else {
            return .failure(.notAnObject)
        }

        // title
        guard let titleValue = object["title"], !(titleValue is NSNull) else {
            return .failure(.missingTitle)
        }
        guard let titleRaw = titleValue as? String else {
            return .failure(.wrongType(field: "title"))
        }
        let title = titleRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return .failure(.missingTitle) }
        guard title.count <= NotifyRequest.titleMaxLength else {
            return .failure(.titleTooLong(title.count))
        }

        // Optional string fields
        let body: String?
        let kindRaw: String?
        let styleRaw: String?
        let urlRaw: String?
        let key: String?
        let source: String?
        let ref: String?
        let iconRaw: String?
        let orderRaw: String?
        let group: String?
        let host: String?
        switch optionalString(object, "body") {
        case .failure(let e): return .failure(e)
        case .success(let v): body = v
        }
        switch optionalString(object, "kind") {
        case .failure(let e): return .failure(e)
        case .success(let v): kindRaw = v
        }
        switch optionalString(object, "style") {
        case .failure(let e): return .failure(e)
        case .success(let v): styleRaw = v
        }
        switch optionalString(object, "url") {
        case .failure(let e): return .failure(e)
        case .success(let v): urlRaw = v
        }
        switch optionalString(object, "key") {
        case .failure(let e): return .failure(e)
        case .success(let v): key = v
        }
        switch optionalString(object, "source") {
        case .failure(let e): return .failure(e)
        case .success(let v): source = v
        }
        switch optionalString(object, "ref") {
        case .failure(let e): return .failure(e)
        case .success(let v): ref = v
        }
        switch optionalString(object, "icon") {
        case .failure(let e): return .failure(e)
        case .success(let v): iconRaw = v
        }
        switch optionalString(object, "order") {
        case .failure(let e): return .failure(e)
        case .success(let v): orderRaw = v
        }
        switch optionalString(object, "group") {
        case .failure(let e): return .failure(e)
        case .success(let v): group = v
        }
        switch optionalString(object, "host") {
        case .failure(let e): return .failure(e)
        case .success(let v): host = v
        }
        if let group, group.count > NotifyRequest.groupMaxLength {
            return .failure(.groupTooLong(group.count))
        }
        if let host, host.count > NotifyRequest.hostMaxLength {
            return .failure(.hostTooLong(host.count))
        }
        var order: NotifyOrder?
        if let orderRaw {
            guard let o = NotifyOrder(rawValue: orderRaw.lowercased()) else {
                return .failure(.invalidOrder(orderRaw))
            }
            order = o
        }

        if let ref, ref.count > NotifyRequest.refMaxLength {
            return .failure(.refTooLong(ref.count))
        }

        if let body, body.count > NotifyRequest.bodyMaxLength {
            return .failure(.bodyTooLong(body.count))
        }

        // Question (buttons). If present, the default kind becomes action and the default style banner.
        let question: QuestionSpec?
        switch parseQuestion(object) {
        case .failure(let e): return .failure(e)
        case .success(let q): question = q
        }
        var wait = 0
        if let raw = object["wait"], !(raw is NSNull) {
            guard let n = integer(raw), n >= 0, n <= QuestionCentre.maxWaitSeconds else {
                return .failure(.invalidWait)
            }
            wait = n
        }

        var kind = question == nil ? NotifyKind.info : NotifyKind.action
        if let kindRaw {
            guard let k = NotifyKind(rawValue: kindRaw.lowercased()) else {
                return .failure(.invalidKind(kindRaw))
            }
            kind = k
        }

        var style: DisplayStyle?
        if let styleRaw {
            guard let s = DisplayStyle(rawValue: styleRaw.lowercased()) else {
                return .failure(.invalidStyle(styleRaw))
            }
            style = s
        }

        let iconResolution = IconCatalogue.resolve(requested: iconRaw, customNames: customIcons)

        var styles: [DisplayStyle]?
        if let raw = object["styles"], !(raw is NSNull) {
            guard let values = raw as? [String], !values.isEmpty else {
                return .failure(.invalidStyles)
            }
            var parsed: [DisplayStyle] = []
            for value in values {
                guard let value = DisplayStyle(rawValue: value.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)) else {
                    return .failure(.invalidStyles)
                }
                if !parsed.contains(value) { parsed.append(value) }
            }
            guard style == nil else { return .failure(.conflictingStyles) }
            styles = parsed
        }

        var durationMs: Int?
        if let raw = object["durationMs"], !(raw is NSNull) {
            guard let number = raw as? NSNumber,
                  CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue.isFinite,
                  number.doubleValue >= 0,
                  number.doubleValue <= Double(NotifyRequest.maxDurationMs),
                  number.doubleValue.rounded(.towardZero) == number.doubleValue else {
                return .failure(.invalidDuration)
            }
            durationMs = number.intValue
        }

        if question != nil {
            if durationMs != nil { return .failure(.questionWithDuration) }
            if style == .cursor { return .failure(.questionCursorOnly) }
            // There must be at least one style that can receive an answer (the buttons of a banner card or system notification).
            if let styles, !styles.contains(.banner), !styles.contains(.system) { return .failure(.questionCursorOnly) }
            // A question with no style set is a banner whatever its kind. style: "system" is left as it is.
            if styles == nil, style != .system { style = .banner }
        }

        let resolvedStyles = styles ?? [DisplayRouting.style(kind: kind, explicit: style)]
        if durationMs == 0, resolvedStyles.contains(.cursor) {
            return .failure(.persistentCursor)
        }

        return .success(ParsedNotifyRequest(
            request: NotifyRequest(
                title: title,
                body: body,
                kind: kind,
                style: style,
                url: urlRaw.flatMap(sanitiseURL),
                key: key,
                source: source,
                ref: ref,
                icon: iconResolution.icon,
                styles: styles,
                durationMs: durationMs,
                order: order,
                group: group,
                host: host,
                question: question
            ),
            warning: iconResolution.warning,
            wait: wait
        ))
    }

    /// Reads buttons and expiresInMs. nil without buttons (ordinary notification); expiresInMs on its own is rejected.
    static func parseQuestion(_ object: [String: Any]) -> Result<QuestionSpec?, NotifyValidationError> {
        let expiresRaw = object["expiresInMs"].flatMap { $0 is NSNull ? nil : $0 }
        guard let raw = object["buttons"], !(raw is NSNull) else {
            if expiresRaw != nil { return .failure(.questionFieldWithoutButtons("expiresInMs")) }
            return .success(nil)
        }

        var buttons: [QuestionButton] = []
        if let name = raw as? String {
            guard let preset = QuestionButtonPreset(name: name.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                return .failure(.invalidButtons("unknown preset \(name)"))
            }
            buttons = preset.buttons
        } else if let array = raw as? [Any] {
            guard !array.isEmpty, array.count <= QuestionButton.maxCount else {
                return .failure(.invalidButtons("the number of buttons must be 1 to \(QuestionButton.maxCount)"))
            }
            for element in array {
                guard let dict = element as? [String: Any] else {
                    return .failure(.invalidButtons("each button must be an object"))
                }
                guard let id = (dict["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty,
                      id.count <= QuestionButton.idMaxLength else {
                    return .failure(.invalidButtons("id must be a non-empty string of \(QuestionButton.idMaxLength) characters or fewer"))
                }
                guard let label = (dict["label"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty,
                      label.count <= QuestionButton.labelMaxLength else {
                    return .failure(.invalidButtons("label must be a non-empty string of \(QuestionButton.labelMaxLength) characters or fewer"))
                }
                var role: QuestionButtonRole?
                if let roleValue = dict["role"], !(roleValue is NSNull) {
                    guard let roleName = roleValue as? String,
                          let parsed = QuestionButtonRole(rawValue: roleName.lowercased()) else {
                        return .failure(.invalidButtons("role must be one of default, cancel or destructive"))
                    }
                    role = parsed
                }
                guard !buttons.contains(where: { $0.id == id }) else {
                    return .failure(.invalidButtons("duplicate id \(id)"))
                }
                buttons.append(QuestionButton(id: id, label: label, role: role))
            }
        } else {
            return .failure(.invalidButtons("not a string or an array"))
        }

        var expiresInMs = QuestionSpec.defaultExpiresInMs
        if let expiresRaw {
            guard let n = integer(expiresRaw), n >= QuestionSpec.minExpiresInMs, n <= QuestionSpec.maxExpiresInMs else {
                return .failure(.invalidExpires)
            }
            expiresInMs = n
        }
        return .success(QuestionSpec(buttons: buttons, expiresInMs: expiresInMs))
    }

    /// Finite, non-boolean integer values only.
    private static func integer(_ raw: Any) -> Int? {
        guard let number = raw as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite,
              number.doubleValue.rounded(.towardZero) == number.doubleValue,
              abs(number.doubleValue) < 1e15 else { return nil }
        return number.intValue
    }

    /// Returns only http/https URLs that have a host.
    public static func sanitiseURL(_ raw: String) -> URL? {
        guard let components = URLComponents(string: raw),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty,
              let url = components.url
        else {
            return nil
        }
        return url
    }

    private static func optionalString(
        _ object: [String: Any],
        _ field: String
    ) -> Result<String?, NotifyValidationError> {
        guard let value = object[field], !(value is NSNull) else { return .success(nil) }
        guard let s = value as? String else { return .failure(.wrongType(field: field)) }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return .success(trimmed.isEmpty ? nil : trimmed)
    }
}
