import Foundation
import Synchronization

// Questions (decided 2026-12-23).
// A question is a banner with buttons. It goes to the top area (Decide), is not closed by time, and closes only when a button is pressed.
// The sender waits with wait on POST or reads the answer with GET /notify/<id>, and can withdraw it with DELETE.

/// The role of a question button. default is drawn as the emphasised button.
public enum QuestionButtonRole: String, Sendable, Codable, Equatable, CaseIterable {
    case `default`
    case cancel
    case destructive
}

/// One button on a question card.
public struct QuestionButton: Sendable, Equatable, Codable {
    public static let labelMaxLength = 24
    public static let idMaxLength = 32
    public static let maxCount = 4

    public var id: String
    public var label: String
    /// nil means an ordinary button.
    public var role: QuestionButtonRole?

    public init(id: String, label: String, role: QuestionButtonRole? = nil) {
        self.id = id
        self.label = label
        self.role = role
    }
}

/// Presets that can be given to buttons as a string. The ids are ok, cancel, yes and no.
public enum QuestionButtonPreset: String, Sendable, CaseIterable {
    case ok
    case okCancel
    case yesNo
    case yesNoCancel

    /// Looked up ignoring case ("okcancel" is accepted too).
    public init?(name: String) {
        guard let preset = Self.allCases.first(where: { $0.rawValue.lowercased() == name.lowercased() }) else {
            return nil
        }
        self = preset
    }

    public var buttons: [QuestionButton] {
        let ok = QuestionButton(id: "ok", label: "OK", role: .default)
        let cancel = QuestionButton(id: "cancel", label: "Cancel", role: .cancel)
        let yes = QuestionButton(id: "yes", label: "Yes", role: .default)
        let no = QuestionButton(id: "no", label: "No", role: nil)
        switch self {
        case .ok: return [ok]
        case .okCancel: return [ok, cancel]
        case .yesNo: return [yes, QuestionButton(id: "no", label: "No", role: .cancel)]
        case .yesNoCancel: return [yes, no, cancel]
        }
    }
}

/// The question information attached to a request.
public struct QuestionSpec: Sendable, Equatable {
    /// Default expiry 24 hours, maximum 7 days, minimum 1 second.
    public static let defaultExpiresInMs = 86_400_000
    public static let maxExpiresInMs = 604_800_000
    public static let minExpiresInMs = 1_000

    public var buttons: [QuestionButton]
    public var expiresInMs: Int

    public init(buttons: [QuestionButton], expiresInMs: Int = QuestionSpec.defaultExpiresInMs) {
        self.buttons = buttons
        self.expiresInMs = expiresInMs
    }

    public var expiresIn: TimeInterval { TimeInterval(expiresInMs) / 1_000 }

    public func button(id: String) -> QuestionButton? {
        buttons.first { $0.id == id }
    }
}

/// The state of a question. Sent out as state in the response JSON.
public enum QuestionState: String, Sendable, Equatable {
    case open
    case answered
    case expired
    case withdrawn
}

/// The answer the user chose.
public struct QuestionAnswer: Sendable, Equatable {
    /// Button id.
    public var button: String
    public var label: String
    public var at: Date

    public init(button: String, label: String, at: Date) {
        self.button = button
        self.label = label
        self.at = at
    }
}

/// The current state of one question. Used in GET /notify/<id> and POST wait responses.
public struct QuestionStatus: Sendable, Equatable {
    public var id: UUID
    public var state: QuestionState
    public var answer: QuestionAnswer?

    public init(id: UUID, state: QuestionState, answer: QuestionAnswer? = nil) {
        self.id = id
        self.state = state
        self.answer = answer
    }

    /// Result text written in the recent list and on the card. nil for an open question.
    public var outcomeText: String? {
        switch state {
        case .open: return nil
        case .answered: return "Answered: \(answer?.label ?? "?")"
        case .expired: return "Expired"
        case .withdrawn: return "Answered elsewhere"
        }
    }
}

/// The limit on open questions was exceeded (429).
public enum QuestionCapError: Error, Sendable, Equatable {
    case tooManyOpen(limit: Int)
    case tooManyForSource(source: String?, limit: Int)

    public var message: String {
        switch self {
        case .tooManyOpen(let limit):
            return "There are already \(limit) open questions. Send again after getting an answer or withdrawing one with DELETE /notify/<id>"
        case .tooManyForSource(let source, let limit):
            return "source \(source ?? "(none)") already has \(limit) open questions"
        }
    }
}

/// The question ledger. A pure state machine for opening, answering, expiring, withdrawing and keeping results (10 minutes).
/// Time is passed in from the wall clock (Date). Expiry can be up to 7 days, so it has to run while the Mac sleeps.
public struct QuestionLedger: Sendable, Equatable {
    /// Decided 2026-12-23: at most 20 open questions in total and 5 per source.
    public static let maxOpen = 20
    public static let maxOpenPerSource = 5
    /// How long the result of a finished question (answered, expired, withdrawn) is kept. After that, 404.
    public static let retention: TimeInterval = 600

    public struct Record: Sendable, Equatable {
        public var id: UUID
        public var source: String?
        public var buttons: [QuestionButton]
        public var expiresAt: Date
        public var state: QuestionState = .open
        public var answer: QuestionAnswer?
        /// When it finished. The retention time is counted from here.
        public var closedAt: Date?

        public var status: QuestionStatus { QuestionStatus(id: id, state: state, answer: answer) }
    }

    public private(set) var records: [UUID: Record] = [:]

    public init() {}

    public var openCount: Int { records.values.filter { $0.state == .open }.count }

    public func openCount(source: String?) -> Int {
        records.values.filter { $0.state == .open && $0.source == source }.count
    }

    /// The earliest expiry time (among open questions).
    public var nextExpiry: Date? {
        records.values.filter { $0.state == .open }.map(\.expiresAt).min()
    }

    public func status(id: UUID) -> QuestionStatus? { records[id]?.status }

    /// Opens a new question. Not opened beyond the limit. Expired ones are cleared first, so slots freed by expiry are reused.
    @discardableResult
    public mutating func open(
        id: UUID,
        source: String?,
        buttons: [QuestionButton],
        expiresAt: Date,
        now: Date
    ) -> Result<[QuestionStatus], QuestionCapError> {
        let expired = expireDue(now: now)
        prune(now: now)
        if openCount >= Self.maxOpen {
            return .failure(.tooManyOpen(limit: Self.maxOpen))
        }
        if openCount(source: source) >= Self.maxOpenPerSource {
            return .failure(.tooManyForSource(source: source, limit: Self.maxOpenPerSource))
        }
        records[id] = Record(id: id, source: source, buttons: buttons, expiresAt: expiresAt)
        return .success(expired)
    }

    /// A button was pressed. Changes to answered only for an open, unexpired question and an existing button.
    public mutating func answer(id: UUID, buttonID: String, now: Date) -> QuestionStatus? {
        guard var record = records[id], record.state == .open, now < record.expiresAt,
              let button = record.buttons.first(where: { $0.id == buttonID }) else { return nil }
        record.state = .answered
        record.answer = QuestionAnswer(button: button.id, label: button.label, at: now)
        record.closedAt = now
        records[id] = record
        return record.status
    }

    /// The sender withdraws it (DELETE). If open, changes to withdrawn and returns changed as true.
    /// If already finished, the state is left as it is (the same however often it is called). nil for an unknown id.
    public mutating func withdraw(id: UUID, now: Date) -> (status: QuestionStatus, changed: Bool)? {
        _ = expireDue(now: now)
        prune(now: now)
        guard var record = records[id] else { return nil }
        guard record.state == .open else { return (record.status, false) }
        record.state = .withdrawn
        record.closedAt = now
        records[id] = record
        return (record.status, true)
    }

    /// Changes open questions past their expiry to expired and returns the ones changed.
    public mutating func expireDue(now: Date) -> [QuestionStatus] {
        var changed: [QuestionStatus] = []
        for (id, var record) in records where record.state == .open && record.expiresAt <= now {
            record.state = .expired
            record.closedAt = record.expiresAt
            records[id] = record
            changed.append(record.status)
        }
        return changed.sorted { $0.id.uuidString < $1.id.uuidString }
    }

    /// Deletes results that finished more than retention ago.
    public mutating func prune(now: Date) {
        records = records.filter { _, record in
            guard let closedAt = record.closedAt else { return true }
            return now.timeIntervalSince(closedAt) < Self.retention
        }
    }
}

/// Where the question ledger is shared across threads. The HTTP server runs off the main actor, and card buttons are pressed on the main actor.
/// State is only touched inside the Mutex, and waiting requests (long-poll) are held as continuations so they do not block other requests.
/// When state changes, onTransition is called outside the lock (the app uses it to close cards and update the recent list).
public final class QuestionCentre: Sendable {
    public typealias TransitionHandler = @Sendable (QuestionStatus) -> Void

    /// Upper limit for POST wait and GET ?wait= (seconds).
    public static let maxWaitSeconds = 55

    private struct Waiter: Sendable {
        let token: UUID
        let continuation: CheckedContinuation<QuestionStatus?, Never>
    }

    private struct State: Sendable {
        var ledger = QuestionLedger()
        var waiters: [UUID: [Waiter]] = [:]
        var onTransition: TransitionHandler?
    }

    private let state = Mutex(State())
    private let clock: @Sendable () -> Date

    public init(clock: @escaping @Sendable () -> Date = { Date() }) {
        self.clock = clock
    }

    public func setTransitionHandler(_ handler: TransitionHandler?) {
        state.withLock { $0.onTransition = handler }
    }

    public var ledger: QuestionLedger { state.withLock { $0.ledger } }

    public var nextExpiry: Date? { state.withLock { $0.ledger.nextExpiry } }

    /// Opens a new question. QuestionCapError beyond the limit.
    public func open(id: UUID, source: String?, spec: QuestionSpec, receivedAt: Date) -> Result<Void, QuestionCapError> {
        let now = clock()
        let expiresAt = receivedAt.addingTimeInterval(spec.expiresIn)
        let (result, wake) = state.withLock { s -> (Result<[QuestionStatus], QuestionCapError>, [Wake]) in
            // Do the expiry sweep separately first. Even if ledger.open fails on the limit, questions that expired here
            // must be reported to their cards and waiting requests (otherwise only the state changes and the card stays with nobody aware).
            var wake = s.ledger.expireDue(now: now).map { Self.collect($0, from: &s) }
            let result = s.ledger.open(id: id, source: source, buttons: spec.buttons, expiresAt: expiresAt, now: now)
            wake += ((try? result.get()) ?? []).map { Self.collect($0, from: &s) }
            return (result, wake)
        }
        deliver(wake)
        return result.map { _ in () }
    }

    /// A card button was pressed. The answered state if accepted.
    @discardableResult
    public func answer(id: UUID, buttonID: String) -> QuestionStatus? {
        let now = clock()
        let (status, wake) = state.withLock { s -> (QuestionStatus?, [Wake]) in
            var wake = s.ledger.expireDue(now: now).map { Self.collect($0, from: &s) }
            guard let status = s.ledger.answer(id: id, buttonID: buttonID, now: now) else { return (nil, wake) }
            wake.append(Self.collect(status, from: &s))
            return (status, wake)
        }
        deliver(wake)
        return status
    }

    /// DELETE /notify/<id>. The same however often it is called. nil for an unknown id (or one past its retention time).
    public func withdraw(id: UUID) -> QuestionStatus? {
        let now = clock()
        let (status, wake) = state.withLock { s -> (QuestionStatus?, [Wake]) in
            var wake = s.ledger.expireDue(now: now).map { Self.collect($0, from: &s) }
            guard let result = s.ledger.withdraw(id: id, now: now) else { return (nil, wake) }
            if result.changed { wake.append(Self.collect(result.status, from: &s)) }
            return (result.status, wake)
        }
        deliver(wake)
        return status
    }

    /// Closes questions past their expiry. The app calls this from a timer set to nextExpiry.
    @discardableResult
    public func expireDue() -> [QuestionStatus] {
        let now = clock()
        let (expired, wake) = state.withLock { s -> ([QuestionStatus], [Wake]) in
            let expired = s.ledger.expireDue(now: now)
            s.ledger.prune(now: now)
            return (expired, expired.map { Self.collect($0, from: &s) })
        }
        deliver(wake)
        return expired
    }

    /// The current state. nil (404) for an unknown id.
    public func status(id: UUID) -> QuestionStatus? {
        _ = expireDue()
        return state.withLock { $0.ledger.status(id: id) }
    }

    /// For an open question, waits until it finishes or timeout seconds pass. Returns at once if already finished.
    /// If expiry comes before the wait ends, it wakes then and returns expired. nil for an unknown id.
    public func wait(id: UUID, timeout: TimeInterval) async -> QuestionStatus? {
        let current = status(id: id)
        guard let current, current.state == .open, timeout > 0 else { return current }
        let token = UUID()
        let expiresIn = state.withLock { $0.ledger.records[id]?.expiresAt.timeIntervalSince(clock()) } ?? timeout
        // Wait a little longer so that it wakes just after expiry.
        let sleep = max(0.01, min(timeout, expiresIn + 0.05))
        return await withCheckedContinuation { continuation in
            let registered = state.withLock { s -> Bool in
                guard s.ledger.status(id: id)?.state == .open else { return false }
                s.waiters[id, default: []].append(Waiter(token: token, continuation: continuation))
                return true
            }
            guard registered else {
                continuation.resume(returning: state.withLock { $0.ledger.status(id: id) })
                return
            }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(sleep))
                self?.timeOut(id: id, token: token)
            }
        }
    }

    // MARK: - Internal

    /// Waiters to wake and the state to report. Handled outside the lock.
    private struct Wake: Sendable {
        let status: QuestionStatus
        let waiters: [Waiter]
        let handler: TransitionHandler?
    }

    private static func collect(_ status: QuestionStatus, from s: inout State) -> Wake {
        let waiters = s.waiters.removeValue(forKey: status.id) ?? []
        return Wake(status: status, waiters: waiters, handler: s.onTransition)
    }

    private func deliver(_ wakes: [Wake]) {
        for wake in wakes {
            for waiter in wake.waiters { waiter.continuation.resume(returning: wake.status) }
            wake.handler?(wake.status)
        }
    }

    private func timeOut(id: UUID, token: UUID) {
        // Expiry may have arrived first, so sweep first (in which case it is not found below and this ends).
        _ = expireDue()
        let waiter = state.withLock { s -> Waiter? in
            guard var list = s.waiters[id], let index = list.firstIndex(where: { $0.token == token }) else { return nil }
            let waiter = list.remove(at: index)
            s.waiters[id] = list.isEmpty ? nil : list
            return waiter
        }
        guard let waiter else { return }
        waiter.continuation.resume(returning: state.withLock { $0.ledger.status(id: id) })
    }
}
