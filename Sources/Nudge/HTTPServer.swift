import Foundation
import Network
import NotifierCore

/// A minimal HTTP/1.1 server bound to 127.0.0.1 only.
/// All state is touched only within `queue`. Hence @unchecked Sendable.
final class HTTPServer: @unchecked Sendable {
    typealias NotifyHandler = @Sendable (NotifyRequest) async -> ReceiveBatchResult
    typealias StateHandler = @Sendable (ServerState) -> Void
    /// The user icon names that currently exist. Called on the HTTP queue for each request.
    typealias CustomIconNames = @Sendable () -> Set<String>

    enum ServerState: Sendable, Equatable {
        case starting
        case ready(port: UInt16)
        case failed(String)
        case stopped
    }

    enum StartError: Error, CustomStringConvertible {
        case invalidPort(UInt16)

        var description: String {
            switch self {
            case .invalidPort(let p): return "Invalid port: \(p)"
            }
        }
    }

    let port: UInt16
    private let queue = DispatchQueue(label: "uk.dokalab.nudge.http")
    private let notifyHandler: NotifyHandler
    private let stateHandler: StateHandler
    private let customIconNames: CustomIconNames
    /// The question ledger. GET, DELETE /notify/<id> and POST wait read it directly without going through the main actor.
    private let questions: QuestionCentre
    /// Whether it is running as Nudge.app and can send system notifications. Adds system to /health capabilities.
    private let systemNotifications: Bool
    private var listener: NWListener?
    /// Whether .failed has ever been received. Touched only within queue.
    private var didFail = false

    init(
        port: UInt16,
        notifyHandler: @escaping NotifyHandler,
        stateHandler: @escaping StateHandler,
        questions: QuestionCentre,
        systemNotifications: Bool = false,
        customIconNames: @escaping CustomIconNames = { [] }
    ) {
        self.port = port
        self.questions = questions
        self.systemNotifications = systemNotifications
        self.notifyHandler = notifyHandler
        self.customIconNames = customIconNames
        self.stateHandler = stateHandler
    }

    func start() throws {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw StartError.invalidPort(port)
        }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        // Accept only connections coming from the local machine.
        parameters.acceptLocalOnly = true
        // Bind to 127.0.0.1 only (not 0.0.0.0).
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)

        let listener = try NWListener(using: parameters)
        listener.stateUpdateHandler = { [weak self] state in
            self?.handleListenerState(state)
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        stateHandler(.starting)
        // Call start() once only, before any other callback arrives. The assignment comes before start(queue:), so the order is guaranteed.
        self.listener = listener
        listener.start(queue: queue)
    }

    func stop() {
        queue.async {
            self.listener?.cancel()
            self.listener = nil
        }
    }

    // MARK: - Within queue

    private func handleListenerState(_ state: NWListener.State) {
        switch state {
        case .ready:
            Log.info("HTTP server ready: 127.0.0.1:\(port)")
            stateHandler(.ready(port: port))
        case .failed(let error):
            Log.error("HTTP server failed: \(error)")
            didFail = true
            stateHandler(.failed("\(error)"))
            listener?.cancel()
            listener = nil
        case .cancelled:
            // Stop the .cancelled that follows cancel after a failure from overwriting .failed.
            if !didFail {
                stateHandler(.stopped)
            }
        case .waiting(let error):
            Log.error("HTTP server waiting: \(error)")
            stateHandler(.failed("\(error)"))
        default:
            break
        }
    }

    private func accept(_ connection: NWConnection) {
        guard Self.isLoopback(connection.endpoint) else {
            Log.error("Refused a non-loopback connection: \(connection.endpoint)")
            connection.cancel()
            return
        }
        let handler = HTTPConnection(connection: connection, queue: queue, port: port,
                                     notifyHandler: notifyHandler, questions: questions,
                                     systemNotifications: systemNotifications,
                                     customIconNames: customIconNames)
        handler.start()
    }

    static func isLoopback(_ endpoint: NWEndpoint) -> Bool {
        guard case let .hostPort(host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let address):
            return address.isLoopback
        case .ipv6(let address):
            if address.isLoopback { return true }
            if let v4 = address.asIPv4 { return v4.isLoopback }
            return false
        case .name(let name, _):
            return name == "localhost" || name == "127.0.0.1" || name == "::1"
        @unknown default:
            return false
        }
    }
}

/// A single connection. Reads one request, responds and closes (Connection: close).
/// All state is touched only within the server's `queue`.
private final class HTTPConnection: @unchecked Sendable {
    private static let readTimeout: TimeInterval = 10

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let port: UInt16
    private let notifyHandler: HTTPServer.NotifyHandler
    private let customIconNames: HTTPServer.CustomIconNames
    private let questions: QuestionCentre
    private let systemNotifications: Bool
    private var buffer = Data()
    private var responded = false
    private var timeoutWork: DispatchWorkItem?

    init(connection: NWConnection, queue: DispatchQueue, port: UInt16,
         notifyHandler: @escaping HTTPServer.NotifyHandler, questions: QuestionCentre,
         systemNotifications: Bool,
         customIconNames: @escaping HTTPServer.CustomIconNames) {
        self.connection = connection
        self.questions = questions
        self.systemNotifications = systemNotifications
        self.queue = queue
        self.port = port
        self.notifyHandler = notifyHandler
        self.customIconNames = customIconNames
    }

    func start() {
        connection.stateUpdateHandler = { [self] state in
            switch state {
            case .failed, .cancelled:
                self.finish()
            default:
                break
            }
        }
        connection.start(queue: queue)

        let work = DispatchWorkItem { [self] in
            self.respond(.error(.requestTimeout, "The request was not fully received in time"))
        }
        timeoutWork = work
        queue.asyncAfter(deadline: .now() + Self.readTimeout, execute: work)

        receive()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [self] content, _, isComplete, error in
            guard !self.responded else { return }
            if let content, !content.isEmpty {
                self.buffer.append(content)
            }
            switch HTTPRequestParser.parse(self.buffer) {
            case .complete(let request):
                self.handle(request)
            case .failure(let status, let message):
                self.respond(.error(status, message))
            case .incomplete:
                if isComplete || error != nil {
                    self.respond(.error(.badRequest, "The request was cut short (fewer bytes than Content-Length arrived)"))
                } else {
                    self.receive()
                }
            }
        }
    }

    private func handle(_ request: HTTPRequest) {
        switch Router.route(request) {
        case .reject(let status, let message):
            respond(.error(status, message))
        case .health:
            respond(.json(.ok, APIResponse(
                ok: true,
                name: AppConfig.appName,
                version: AppConfig.version,
                port: Int(port),
                capabilities: AppConfig.capabilities(systemNotifications: systemNotifications)
            )))
        case .notify(let body):
            switch NotifyRequestParser.parseWithWarning(body, customIcons: customIconNames()) {
            case .failure(let error):
                respond(.error(.badRequest, error.message))
            case .success(let parsed):
                let notifyRequest = parsed.request
                if let warning = parsed.warning {
                    Log.info("Request warning: \(warning)")
                }
                // The read deadline is paused until the response is sent.
                timeoutWork?.cancel()
                let handler = notifyHandler
                let questions = questions
                let wait = parsed.wait
                Task { [self] in
                    let result = await handler(notifyRequest)
                    if let rejection = result.rejection {
                        self.queue.async { self.respond(.error(.tooManyRequests, rejection.message)) }
                        return
                    }
                    // For a question, attach its state. With wait, hold on until an answer or expiry arrives (at most wait seconds).
                    // The waiting is a continuation, so it does not block the HTTP queue.
                    var status: QuestionStatus?
                    if let id = result.questionID {
                        if wait > 0 {
                            status = await questions.wait(id: id, timeout: TimeInterval(wait))
                        } else {
                            status = questions.status(id: id)
                        }
                    }
                    // apiResponse attaches both parser warnings (unknown icon) and warnings raised while presenting (system changed to banner).
                    let response = result.apiResponse(warning: parsed.warning, question: status)
                    self.queue.async {
                        // Warnings such as an unknown icon go in the top-level warning (the same for styles requests).
                        self.respond(.json(.ok, response))
                    }
                }
            }
        case .questionStatus(let id, let wait):
            timeoutWork?.cancel()
            let questions = questions
            Task { [self] in
                let status = await questions.wait(id: id, timeout: TimeInterval(wait))
                self.queue.async { self.respondQuestion(status) }
            }
        case .withdrawQuestion(let id):
            respondQuestion(questions.withdraw(id: id))
        }
    }

    /// Question state response. 404 for an unknown id (or one that finished more than 10 minutes ago).
    private func respondQuestion(_ status: QuestionStatus?) {
        guard let status else {
            respond(.error(.notFound, "No such question (finished questions are kept for only 10 minutes)"))
            return
        }
        respond(.json(.ok, APIResponse.question(status)))
    }

    private func respond(_ response: HTTPResponse) {
        guard !responded else { return }
        responded = true
        timeoutWork?.cancel()
        timeoutWork = nil
        connection.send(content: response.serialised(), isComplete: true, completion: .contentProcessed { [self] _ in
            self.connection.cancel()
        })
    }

    private func finish() {
        responded = true
        timeoutWork?.cancel()
        timeoutWork = nil
        connection.stateUpdateHandler = nil
    }
}
