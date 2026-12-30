import Foundation
import Testing
@testable import NotifierCore

@Suite("HTTP parsing")
struct HTTPParserTests {
    private func raw(_ s: String) -> Data { Data(s.utf8) }

    private func post(body: String, contentLength: Int? = nil, extraHeaders: String = "") -> Data {
        let length = contentLength ?? Data(body.utf8).count
        return raw(
            "POST /notify HTTP/1.1\r\nHost: 127.0.0.1:47817\r\nContent-Type: application/json\r\n"
            + "Content-Length: \(length)\r\n\(extraHeaders)\r\n\(body)"
        )
    }

    @Test("Complete POST")
    func completePost() {
        let result = HTTPRequestParser.parse(post(body: #"{"title":"x"}"#))
        guard case .complete(let request) = result else { Issue.record("Not complete: \(result)"); return }
        #expect(request.method == "POST")
        #expect(request.path == "/notify")
        #expect(request.header("Content-Type") == "application/json")
        #expect(String(data: request.body, encoding: .utf8) == #"{"title":"x"}"#)
    }

    @Test("Incomplete while the headers have not all arrived")
    func partialHeaders() {
        #expect(HTTPRequestParser.parse(raw("POST /notify HTTP/1.1\r\nHost: 127")) == .incomplete)
    }

    @Test("Incomplete if the body is shorter than Content-Length (the app returns 400 when the connection ends)")
    func truncatedBody() {
        #expect(HTTPRequestParser.parse(post(body: #"{"ti"#, contentLength: 20)) == .incomplete)
    }

    @Test("Bytes beyond Content-Length are ignored")
    func extraBytesIgnored() {
        var data = post(body: #"{"title":"x"}"#)
        data.append(raw("GARBAGE"))
        guard case .complete(let request) = HTTPRequestParser.parse(data) else { Issue.record("Not complete"); return }
        #expect(request.body.count == 13)
    }

    @Test("A multi-byte body is counted in bytes")
    func utf8Body() {
        let body = #"{"title":"€€"}"#
        guard case .complete(let request) = HTTPRequestParser.parse(post(body: body)) else {
            Issue.record("Not complete"); return
        }
        #expect(request.body == Data(body.utf8))
    }

    @Test("Over 64KB gives 413")
    func tooLarge() {
        let result = HTTPRequestParser.parse(post(body: "", contentLength: 64 * 1024 + 1))
        guard case .failure(let status, _) = result else { Issue.record("Not a failure"); return }
        #expect(status == .payloadTooLarge)
    }

    @Test("Exactly 64KB is accepted")
    func exactlyMax() {
        let body = String(repeating: "a", count: 64 * 1024)
        guard case .complete(let request) = HTTPRequestParser.parse(post(body: body)) else {
            Issue.record("Not complete"); return
        }
        #expect(request.body.count == 64 * 1024)
    }

    @Test("A POST without Content-Length gives 411")
    func missingLength() {
        let result = HTTPRequestParser.parse(raw("POST /notify HTTP/1.1\r\nHost: localhost\r\n\r\n"))
        guard case .failure(let status, _) = result else { Issue.record("Not a failure"); return }
        #expect(status == .lengthRequired)
    }

    @Test("An invalid Content-Length gives 400", arguments: ["-1", "abc", "1e3", "", "١٢"])
    func badLength(value: String) {
        let result = HTTPRequestParser.parse(raw("POST /notify HTTP/1.1\r\nHost: localhost\r\nContent-Length: \(value)\r\n\r\n"))
        guard case .failure(let status, _) = result else { Issue.record("Not a failure: \(result)"); return }
        #expect(status == .badRequest)
    }

    @Test("chunked gives 501")
    func chunked() {
        let result = HTTPRequestParser.parse(raw("POST /notify HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: chunked\r\n\r\n"))
        guard case .failure(let status, _) = result else { Issue.record("Not a failure"); return }
        #expect(status == .notImplemented)
    }

    @Test("A malformed request line gives 400")
    func badRequestLine() {
        let result = HTTPRequestParser.parse(raw("HELLO\r\n\r\n"))
        guard case .failure(let status, _) = result else { Issue.record("Not a failure"); return }
        #expect(status == .badRequest)
    }

    @Test("Headers that are too long give 431")
    func headerTooLarge() {
        let junk = String(repeating: "x", count: HTTPRequestParser.maxHeaderBytes + 10)
        let result = HTTPRequestParser.parse(raw("GET /health HTTP/1.1\r\nX-Junk: \(junk)"))
        guard case .failure(let status, _) = result else { Issue.record("Not a failure"); return }
        #expect(status == .headerFieldsTooLarge)
    }

    @Test("GET is complete without a body, and the query is removed from the path")
    func getHealth() {
        let result = HTTPRequestParser.parse(raw("GET /health?x=1 HTTP/1.1\r\nHost: localhost\r\n\r\n"))
        guard case .complete(let request) = result else { Issue.record("Not complete"); return }
        #expect(request.path == "/health")
        #expect(request.body.isEmpty)
    }

    @Test("Response serialisation")
    func responseSerialisation() throws {
        let response = HTTPResponse.json(.ok, APIResponse(ok: true, id: "abc"))
        let text = try #require(String(data: response.serialised(), encoding: .utf8))
        #expect(text.hasPrefix("HTTP/1.1 200 OK\r\n"))
        #expect(text.contains("Content-Type: application/json; charset=utf-8\r\n"))
        #expect(text.contains("Content-Length: \(response.body.count)\r\n"))
        #expect(text.contains("Connection: close\r\n"))
        #expect(text.hasSuffix(#"{"id":"abc","ok":true}"#))
    }

    @Test("An error response has ok false and error")
    func errorResponse() throws {
        let response = HTTPResponse.error(.badRequest, "invalid €")
        let object = try #require(try JSONSerialization.jsonObject(with: response.body) as? [String: Any])
        #expect(object["ok"] as? Bool == false)
        #expect(object["error"] as? String == "invalid €")
        #expect(response.status == .badRequest)
    }
}

@Suite("Routing and Host check")
struct RouterTests {
    private func request(
        _ method: String,
        _ path: String,
        host: String? = "127.0.0.1:47817",
        contentType: String? = "application/json"
    ) -> HTTPRequest {
        var headers: [String: String] = [:]
        if let host { headers["host"] = host }
        if let contentType { headers["content-type"] = contentType }
        return HTTPRequest(method: method, path: path, headers: headers, body: Data("{}".utf8))
    }

    @Test("GET /health")
    func health() {
        #expect(Router.route(request("GET", "/health")) == .health)
    }

    @Test("POST /notify")
    func notify() {
        #expect(Router.route(request("POST", "/notify")) == .notify(Data("{}".utf8)))
        #expect(Router.route(request("POST", "/notify", contentType: "application/json; charset=utf-8")) == .notify(Data("{}".utf8)))
    }

    @Test("The wrong method gives 405")
    func wrongMethod() {
        guard case .reject(let s1, _) = Router.route(request("GET", "/notify")) else { Issue.record("Not rejected"); return }
        #expect(s1 == .methodNotAllowed)
        guard case .reject(let s2, _) = Router.route(request("POST", "/health")) else { Issue.record("Not rejected"); return }
        #expect(s2 == .methodNotAllowed)
    }

    @Test("A non-existent path gives 404")
    func notFound() {
        guard case .reject(let s, _) = Router.route(request("GET", "/")) else { Issue.record("Not rejected"); return }
        #expect(s == .notFound)
    }

    @Test("A non-JSON Content-Type gives 415 (blocks simple browser requests)")
    func contentType() {
        guard case .reject(let s, _) = Router.route(request("POST", "/notify", contentType: "text/plain")) else {
            Issue.record("Not rejected"); return
        }
        #expect(s == .unsupportedMediaType)
        guard case .reject(let s2, _) = Router.route(request("POST", "/notify", contentType: nil)) else {
            Issue.record("Not rejected"); return
        }
        #expect(s2 == .unsupportedMediaType)
    }

    @Test("A Host that is not a loopback name gives 403 (blocks DNS rebinding)")
    func hostCheck() {
        guard case .reject(let s, _) = Router.route(request("GET", "/health", host: "evil.example:47817")) else {
            Issue.record("Not rejected"); return
        }
        #expect(s == .forbidden)
        guard case .reject(let s2, _) = Router.route(request("GET", "/health", host: nil)) else {
            Issue.record("Not rejected"); return
        }
        #expect(s2 == .forbidden)
    }

    @Test("Allowed Host values", arguments: ["127.0.0.1", "127.0.0.1:47817", "localhost:1", "LOCALHOST", "[::1]:47817"])
    func allowedHosts(host: String) {
        #expect(Router.isAllowedHost(host))
    }

    @Test("Rejected Host values", arguments: ["127.0.0.2", "localhost.evil.com", "[::2]", "0.0.0.0:47817", "[::1"])
    func rejectedHosts(host: String) {
        #expect(!Router.isAllowedHost(host))
    }
}

@Suite("Settings")
struct AppConfigTests {
    @Test("Port default and environment variable")
    func port() {
        #expect(AppConfig.port(environment: [:]) == 47817)
        #expect(AppConfig.port(environment: ["NUDGE_PORT": "50000"]) == 50000)
        #expect(AppConfig.port(environment: ["NUDGE_PORT": "0"]) == 47817)
        #expect(AppConfig.port(environment: ["NUDGE_PORT": "70000"]) == 47817)
        #expect(AppConfig.port(environment: ["NUDGE_PORT": "abc"]) == 47817)
    }

    @Test("Environment variable for turning glass off")
    func glass() {
        #expect(AppConfig.glassTintAmount(environment: [:]) == 0)
        #expect(AppConfig.glassTintAmount(environment: ["NUDGE_GLASS_TINT": "system"]) == nil)
        #expect(AppConfig.glassTintAmount(environment: ["NUDGE_GLASS_TINT": "0.3"]) == 0.3)
        #expect(AppConfig.glassTintAmount(environment: ["NUDGE_GLASS_TINT": "7"]) == 1)
        #expect(AppConfig.glassTintAmount(environment: ["NUDGE_GLASS_TINT": "abc"]) == 0)
        #expect(!AppConfig.glassDisabled(environment: [:]))
        #expect(AppConfig.glassDisabled(environment: ["NUDGE_NO_GLASS": "1"]))
    }
}
