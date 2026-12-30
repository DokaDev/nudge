import Foundation

/// Where a request is routed.
public enum Route: Sendable, Equatable {
    case health
    case notify(Data)
    /// GET /notify/<id>[?wait=N]. Reads the state of a question (waiting up to wait seconds).
    case questionStatus(UUID, wait: Int)
    /// DELETE /notify/<id>. Withdraws a question.
    case withdrawQuestion(UUID)
    case reject(HTTPStatus, String)
}

public enum Router {
    /// Names allowed in the Host header. Blocks browser requests arriving via DNS rebinding.
    public static let allowedHosts: Set<String> = ["127.0.0.1", "localhost", "[::1]"]

    public static func route(_ request: HTTPRequest) -> Route {
        guard let host = request.header("host"), isAllowedHost(host) else {
            return .reject(.forbidden, "The Host header must be 127.0.0.1 or localhost")
        }
        switch request.path {
        case "/health":
            guard request.method == "GET" || request.method == "HEAD" else {
                return .reject(.methodNotAllowed, "Only GET /health is accepted")
            }
            return .health
        case "/notify":
            guard request.method == "POST" else {
                return .reject(.methodNotAllowed, "Only POST /notify is accepted")
            }
            // Requiring application/json forces browsers to send a preflight request,
            // and this server does not allow CORS, so web pages cannot send notifications on the sly.
            guard let contentType = request.header("content-type"),
                  isJSONContentType(contentType)
            else {
                return .reject(.unsupportedMediaType, "Content-Type: application/json is required")
            }
            return .notify(request.body)
        default:
            if request.path.hasPrefix("/notify/") {
                return routeQuestion(request)
            }
            return .reject(.notFound, "No such path. Use POST /notify, GET /health, or GET or DELETE /notify/<id>")
        }
    }

    /// /notify/<id>. id is the id (UUID) from the POST /notify response.
    private static func routeQuestion(_ request: HTTPRequest) -> Route {
        let raw = String(request.path.dropFirst("/notify/".count))
        guard !raw.contains("/"), let id = UUID(uuidString: raw) else {
            return .reject(.notFound, "No such question")
        }
        switch request.method {
        case "GET":
            var wait = 0
            if let value = request.queryValue("wait") {
                guard let n = Int(value), n >= 0, n <= QuestionCentre.maxWaitSeconds else {
                    return .reject(.badRequest, "wait must be a whole number of seconds from 0 to \(QuestionCentre.maxWaitSeconds)")
                }
                wait = n
            }
            return .questionStatus(id, wait: wait)
        case "DELETE":
            return .withdrawQuestion(id)
        default:
            return .reject(.methodNotAllowed, "Only GET or DELETE /notify/<id> is accepted")
        }
    }

    /// Looks only at the name in values such as "127.0.0.1:47817", "localhost" or "[::1]:47817".
    public static func isAllowedHost(_ raw: String) -> Bool {
        let value = raw.trimmingCharacters(in: .whitespaces).lowercased()
        let name: String
        if value.hasPrefix("[") {
            guard let close = value.firstIndex(of: "]") else { return false }
            name = String(value[...close])
        } else if let colon = value.firstIndex(of: ":") {
            name = String(value[..<colon])
        } else {
            name = value
        }
        return allowedHosts.contains(name)
    }

    public static func isJSONContentType(_ raw: String) -> Bool {
        let mediaType = raw.split(separator: ";", maxSplits: 1).first.map {
            $0.trimmingCharacters(in: .whitespaces).lowercased()
        } ?? ""
        return mediaType == "application/json"
    }
}
