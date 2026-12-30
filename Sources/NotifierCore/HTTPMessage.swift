import Foundation

/// The HTTP statuses this app uses.
public enum HTTPStatus: Int, Sendable, Equatable {
    case ok = 200
    case badRequest = 400
    case forbidden = 403
    case notFound = 404
    case methodNotAllowed = 405
    case requestTimeout = 408
    case lengthRequired = 411
    case payloadTooLarge = 413
    case unsupportedMediaType = 415
    case tooManyRequests = 429
    case headerFieldsTooLarge = 431
    case internalServerError = 500
    case notImplemented = 501

    public var reason: String {
        switch self {
        case .ok: return "OK"
        case .badRequest: return "Bad Request"
        case .forbidden: return "Forbidden"
        case .notFound: return "Not Found"
        case .methodNotAllowed: return "Method Not Allowed"
        case .requestTimeout: return "Request Timeout"
        case .lengthRequired: return "Length Required"
        case .payloadTooLarge: return "Payload Too Large"
        case .unsupportedMediaType: return "Unsupported Media Type"
        case .tooManyRequests: return "Too Many Requests"
        case .headerFieldsTooLarge: return "Request Header Fields Too Large"
        case .internalServerError: return "Internal Server Error"
        case .notImplemented: return "Not Implemented"
        }
    }
}

/// A fully read HTTP request.
public struct HTTPRequest: Sendable, Equatable {
    public var method: String
    /// The path without the query.
    public var path: String
    /// Names are lower case.
    public var headers: [String: String]
    public var body: Data
    /// The query string after ? (nil if none). Used by GET /notify/<id>?wait=N.
    public var query: String?

    public init(method: String, path: String, headers: [String: String], body: Data, query: String? = nil) {
        self.method = method
        self.path = path
        self.headers = headers
        self.body = body
        self.query = query
    }

    /// The value of name in the query (the first one). Percent-encoding is decoded.
    public func queryValue(_ name: String) -> String? {
        guard let query else { return nil }
        for pair in query.split(separator: "&", omittingEmptySubsequences: true) {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.first.map(String.init) == name else { continue }
            let value = parts.count > 1 ? String(parts[1]) : ""
            return value.removingPercentEncoding ?? value
        }
        return nil
    }

    public func header(_ name: String) -> String? {
        headers[name.lowercased()]
    }
}

public enum HTTPParseResult: Sendable, Equatable {
    /// More needs to be read.
    case incomplete
    case complete(HTTPRequest)
    case failure(HTTPStatus, String)
}

/// A minimal HTTP/1.1 parser. Reads the body according to Content-Length. chunked is not accepted.
public enum HTTPRequestParser {
    public static let maxHeaderBytes = 16 * 1024
    public static let maxBodyBytes = 64 * 1024

    private static let headerTerminator: [UInt8] = [13, 10, 13, 10] // \r\n\r\n

    /// Interprets the request from the bytes received so far.
    /// If the connection has ended while still .incomplete, the caller answers with a 400 for a "truncated request".
    public static func parse(
        _ buffer: Data,
        maxHeaderBytes: Int = maxHeaderBytes,
        maxBodyBytes: Int = maxBodyBytes
    ) -> HTTPParseResult {
        let bytes = [UInt8](buffer)

        guard let terminatorStart = find(headerTerminator, in: bytes) else {
            if bytes.count > maxHeaderBytes {
                return .failure(.headerFieldsTooLarge, "Headers are too long")
            }
            return .incomplete
        }
        if terminatorStart > maxHeaderBytes {
            return .failure(.headerFieldsTooLarge, "Headers are too long")
        }

        guard let headText = String(bytes: bytes[0..<terminatorStart], encoding: .utf8)
                ?? String(bytes: bytes[0..<terminatorStart], encoding: .isoLatin1)
        else {
            return .failure(.badRequest, "Cannot read the headers")
        }

        var lines = headText.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return .failure(.badRequest, "Missing request line") }
        let requestLine = lines.removeFirst()
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count == 3 else {
            return .failure(.badRequest, "Malformed request line")
        }
        let method = String(parts[0]).uppercased()
        let target = String(parts[1])
        let version = String(parts[2]).uppercased()
        guard version == "HTTP/1.1" || version == "HTTP/1.0" else {
            return .failure(.badRequest, "Only HTTP/1.0 or HTTP/1.1 is accepted")
        }

        var headers: [String: String] = [:]
        for line in lines where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else {
                return .failure(.badRequest, "Malformed header")
            }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else {
                return .failure(.badRequest, "Empty header name")
            }
            if name == "content-length", let existing = headers[name], existing != value {
                return .failure(.badRequest, "Multiple Content-Length headers")
            }
            headers[name] = value
        }

        if headers["transfer-encoding"] != nil {
            return .failure(.notImplemented, "Transfer-Encoding is not supported. Use Content-Length")
        }

        var contentLength = 0
        if let raw = headers["content-length"] {
            guard !raw.isEmpty, raw.allSatisfy(\.isASCII), raw.allSatisfy(\.isNumber),
                  let n = Int(raw), n >= 0
            else {
                return .failure(.badRequest, "Invalid Content-Length")
            }
            contentLength = n
        } else if method == "POST" || method == "PUT" || method == "PATCH" {
            return .failure(.lengthRequired, "Content-Length is required")
        }

        if contentLength > maxBodyBytes {
            return .failure(.payloadTooLarge, "The body must be \(maxBodyBytes / 1024)KB or less")
        }

        let bodyStart = terminatorStart + headerTerminator.count
        let available = bytes.count - bodyStart
        if available < contentLength {
            return .incomplete
        }

        let body = Data(bytes[bodyStart..<(bodyStart + contentLength)])
        let targetParts = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let path = targetParts.first.map(String.init) ?? target
        let query = targetParts.count > 1 ? String(targetParts[1]) : nil

        return .complete(HTTPRequest(method: method, path: path, headers: headers, body: body, query: query))
    }

    private static func find(_ needle: [UInt8], in haystack: [UInt8]) -> Int? {
        guard haystack.count >= needle.count else { return nil }
        var i = 0
        let last = haystack.count - needle.count
        while i <= last {
            if haystack[i] == needle[0] {
                var matched = true
                for j in 1..<needle.count where haystack[i + j] != needle[j] {
                    matched = false
                    break
                }
                if matched { return i }
            }
            i += 1
        }
        return nil
    }
}

/// A JSON response.
public struct HTTPResponse: Sendable, Equatable {
    public var status: HTTPStatus
    public var body: Data

    public init(status: HTTPStatus, body: Data) {
        self.status = status
        self.body = body
    }

    public static func json<T: Encodable>(_ status: HTTPStatus, _ value: T) -> HTTPResponse {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = (try? encoder.encode(value)) ?? Data(#"{"ok":false,"error":"encoding"}"#.utf8)
        return HTTPResponse(status: status, body: data)
    }

    public static func error(_ status: HTTPStatus, _ message: String) -> HTTPResponse {
        json(status, APIResponse(ok: false, error: message))
    }

    /// The bytes of the status line, headers and body combined. Always Connection: close.
    public func serialised() -> Data {
        var head = "HTTP/1.1 \(status.rawValue) \(status.reason)\r\n"
        head += "Content-Type: application/json; charset=utf-8\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Cache-Control: no-store\r\n"
        head += "Connection: close\r\n"
        head += "\r\n"
        var data = Data(head.utf8)
        data.append(body)
        return data
    }
}

/// The response JSON shape. nil fields are omitted.
public struct APIResponse: Sendable, Equatable, Encodable {
    public var ok: Bool
    public var error: String?
    public var id: String?
    public var status: String?
    public var style: String?
    public var count: Int?
    public var pending: Int?
    public var name: String?
    public var version: String?
    public var port: Int?
    public var results: [APIResponse]?
    /// A problem worth reporting although the request was accepted (e.g. an unknown icon replaced with nudge). A styles request also has only one, at the top level.
    public var warning: String?
    /// Where it was placed in the banner area (decide, feed, group, missed), or cursor. Added 2026-12-23.
    public var placement: String?
    /// The feature list reported by /health. Added 2026-12-23.
    public var capabilities: [String]?
    /// The question's state (open, answered, expired, withdrawn). Added 2026-12-23.
    public var state: String?
    /// The answer to an answered question. Added 2026-12-23.
    public var answer: APIAnswer?

    public init(
        ok: Bool,
        error: String? = nil,
        id: String? = nil,
        status: String? = nil,
        style: String? = nil,
        count: Int? = nil,
        pending: Int? = nil,
        name: String? = nil,
        version: String? = nil,
        port: Int? = nil,
        results: [APIResponse]? = nil,
        warning: String? = nil,
        placement: String? = nil,
        capabilities: [String]? = nil,
        state: String? = nil,
        answer: APIAnswer? = nil
    ) {
        self.ok = ok
        self.error = error
        self.id = id
        self.status = status
        self.style = style
        self.count = count
        self.pending = pending
        self.name = name
        self.version = version
        self.port = port
        self.results = results
        self.warning = warning
        self.placement = placement
        self.capabilities = capabilities
        self.state = state
        self.answer = answer
    }

    /// Attaches the question state (state, plus answer if answered).
    public mutating func attach(_ status: QuestionStatus) {
        state = status.state.rawValue
        answer = status.answer.map(APIAnswer.init)
    }

    /// The response to GET and DELETE /notify/<id>.
    public static func question(_ status: QuestionStatus) -> APIResponse {
        var response = APIResponse(ok: true, id: status.id.uuidString.lowercased())
        response.attach(status)
        return response
    }
}

/// The answer in the response JSON. at is ISO 8601 (UTC, milliseconds).
public struct APIAnswer: Sendable, Equatable, Encodable {
    public var button: String
    public var label: String
    public var at: String

    public init(button: String, label: String, at: String) {
        self.button = button
        self.label = label
        self.at = at
    }

    public init(_ answer: QuestionAnswer) {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        self.init(button: answer.button, label: answer.label, at: formatter.string(from: answer.at))
    }
}
