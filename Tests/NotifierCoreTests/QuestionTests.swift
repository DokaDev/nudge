import Foundation
import Synchronization
import Testing
@testable import NotifierCore

private func parse(_ json: String) -> Result<ParsedNotifyRequest, NotifyValidationError> {
    NotifyRequestParser.parseWithWarning(Data(json.utf8))
}

private func parsedRequest(_ json: String) -> NotifyRequest? {
    try? parse(json).get().request
}

private func failure(_ json: String) -> NotifyValidationError? {
    if case .failure(let error) = parse(json) { return error }
    return nil
}

@Suite("Question request validation")
struct QuestionParserTests {
    @Test("Presets: yesNo is yes(default), no(cancel)")
    func presetYesNo() throws {
        let request = try #require(parsedRequest(#"{"title":"Example?","buttons":"yesNo"}"#))
        let question = try #require(request.question)
        #expect(question.buttons.map(\.id) == ["yes", "no"])
        #expect(question.buttons.first?.role == .default)
        #expect(question.expiresInMs == QuestionSpec.defaultExpiresInMs)
    }

    @Test("Preset names are case-insensitive", arguments: ["ok", "okCancel", "OKCANCEL", "yesno", "yesNoCancel"])
    func presetNames(name: String) {
        #expect(parsedRequest(#"{"title":"q","buttons":"\#(name)"}"#)?.question != nil)
    }

    @Test("Button ids for each preset")
    func presetIDs() {
        #expect(QuestionButtonPreset.ok.buttons.map(\.id) == ["ok"])
        #expect(QuestionButtonPreset.okCancel.buttons.map(\.id) == ["ok", "cancel"])
        #expect(QuestionButtonPreset.yesNoCancel.buttons.map(\.id) == ["yes", "no", "cancel"])
    }

    @Test("A question with kind omitted is action, and with style omitted is a banner regardless of kind")
    func questionDefaults() throws {
        let request = try #require(parsedRequest(#"{"title":"q","buttons":"ok"}"#))
        #expect(request.kind == .action)
        #expect(request.resolvedStyles == [.banner])
        let info = try #require(parsedRequest(#"{"title":"q","kind":"info","buttons":"ok"}"#))
        #expect(info.kind == .info)
        #expect(info.resolvedStyles == [.banner])
    }

    @Test("Button array: id, label, role")
    func customButtons() throws {
        let json = #"{"title":"q","buttons":[{"id":"save","label":"Save","role":"default"},{"id":"drop","label":"Drop","role":"destructive"},{"id":"later","label":"Later"}]}"#
        let question = try #require(parsedRequest(json)?.question)
        #expect(question.buttons == [
            QuestionButton(id: "save", label: "Save", role: .default),
            QuestionButton(id: "drop", label: "Drop", role: .destructive),
            QuestionButton(id: "later", label: "Later", role: nil),
        ])
    }

    @Test("Invalid buttons give 400", arguments: [
        #"{"title":"q","buttons":"maybe"}"#,
        #"{"title":"q","buttons":[]}"#,
        #"{"title":"q","buttons":[{"id":"a","label":"A"},{"id":"b","label":"B"},{"id":"c","label":"C"},{"id":"d","label":"D"},{"id":"e","label":"E"}]}"#,
        #"{"title":"q","buttons":[{"id":"a","label":"1234567890123456789012345"}]}"#,
        #"{"title":"q","buttons":[{"id":"a","label":"A"},{"id":"a","label":"B"}]}"#,
        #"{"title":"q","buttons":[{"id":"a","label":"A","role":"primary"}]}"#,
        #"{"title":"q","buttons":[{"label":"A"}]}"#,
        #"{"title":"q","buttons":[{"id":"a"}]}"#,
        #"{"title":"q","buttons":["ok"]}"#,
        #"{"title":"q","buttons":3}"#,
    ])
    func invalidButtons(json: String) {
        guard case .invalidButtons = failure(json) else {
            Issue.record("Not invalidButtons: \(String(describing: failure(json)))")
            return
        }
    }

    @Test("A label of up to 24 characters is accepted")
    func labelLimit() {
        let label = String(repeating: "€", count: 24)
        #expect(parsedRequest(#"{"title":"q","buttons":[{"id":"a","label":"\#(label)"}]}"#)?.question != nil)
    }

    @Test("Using it with durationMs gives 400")
    func withDuration() {
        #expect(failure(#"{"title":"q","buttons":"ok","durationMs":5000}"#) == .questionWithDuration)
        #expect(failure(#"{"title":"q","buttons":"ok","durationMs":0}"#) == .questionWithDuration)
    }

    @Test("Cursor only gives 400; banner and cursor together are accepted")
    func cursorOnly() throws {
        #expect(failure(#"{"title":"q","buttons":"ok","styles":["cursor"]}"#) == .questionCursorOnly)
        #expect(failure(#"{"title":"q","buttons":"ok","style":"cursor"}"#) == .questionCursorOnly)
        let both = try #require(parsedRequest(#"{"title":"q","buttons":"ok","styles":["banner","cursor"]}"#))
        #expect(both.resolvedStyles == [.banner, .cursor])
    }

    @Test("expiresInMs range")
    func expires() throws {
        let q = try #require(parsedRequest(#"{"title":"q","buttons":"ok","expiresInMs":60000}"#)?.question)
        #expect(q.expiresInMs == 60_000)
        #expect(failure(#"{"title":"q","buttons":"ok","expiresInMs":0}"#) == .invalidExpires)
        #expect(failure(#"{"title":"q","buttons":"ok","expiresInMs":604800001}"#) == .invalidExpires)
        #expect(failure(#"{"title":"q","buttons":"ok","expiresInMs":"1000"}"#) == .invalidExpires)
        #expect(parsedRequest(#"{"title":"q","buttons":"ok","expiresInMs":604800000}"#)?.question != nil)
    }

    @Test("expiresInMs without buttons gives 400")
    func expiresWithoutButtons() {
        #expect(failure(#"{"title":"q","expiresInMs":1000}"#) == .questionFieldWithoutButtons("expiresInMs"))
    }

    @Test("wait is an integer of 0–55 seconds")
    func wait() throws {
        #expect(try parse(#"{"title":"q","buttons":"ok","wait":30}"#).get().wait == 30)
        #expect(try parse(#"{"title":"q","buttons":"ok"}"#).get().wait == 0)
        #expect(failure(#"{"title":"q","buttons":"ok","wait":56}"#) == .invalidWait)
        #expect(failure(#"{"title":"q","buttons":"ok","wait":-1}"#) == .invalidWait)
        #expect(failure(#"{"title":"q","buttons":"ok","wait":1.5}"#) == .invalidWait)
        #expect(failure(#"{"title":"q","buttons":"ok","wait":true}"#) == .invalidWait)
    }

    @Test("An ordinary notification without buttons is unchanged (not a question)")
    func plainUnchanged() throws {
        let request = try #require(parsedRequest(#"{"title":"t"}"#))
        #expect(request.question == nil)
        #expect(request.kind == .info)
        #expect(request.resolvedStyles == [.cursor])
    }

    @Test("A question has no grouping key and no time, and goes to the top area")
    func questionModelFlags() throws {
        let request = try #require(parsedRequest(#"{"title":"q","buttons":"ok","source":"ci","group":"g"}"#))
        #expect(request.groupingKey == nil)
        #expect(request.isSticky)
        #expect(request.autoDismissInterval(for: .banner) == nil)
    }
}

@Suite("Question ledger: state machine, retention, caps")
struct QuestionLedgerTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let buttons = QuestionButtonPreset.yesNo.buttons

    private func open(_ ledger: inout QuestionLedger, source: String? = "ci", expiresIn: TimeInterval = 60,
                      at now: Date? = nil) -> (UUID, Result<[QuestionStatus], QuestionCapError>) {
        let id = UUID()
        let now = now ?? t0
        let result = ledger.open(id: id, source: source, buttons: buttons, expiresAt: now.addingTimeInterval(expiresIn), now: now)
        return (id, result)
    }

    @Test("From open to answered: answered only once, and only with an existing button")
    func answer() throws {
        var ledger = QuestionLedger()
        let (id, _) = open(&ledger)
        #expect(ledger.status(id: id)?.state == .open)
        let v1 = ledger.answer(id: id, buttonID: "maybe", now: t0)
        #expect(v1 == nil)
        let v2 = ledger.answer(id: id, buttonID: "yes", now: t0.addingTimeInterval(1))
        let status = try #require(v2)
        #expect(status.state == .answered)
        #expect(status.answer == QuestionAnswer(button: "yes", label: "Yes", at: t0.addingTimeInterval(1)))
        #expect(status.outcomeText == "Answered: Yes")
        let v3 = ledger.answer(id: id, buttonID: "no", now: t0.addingTimeInterval(2))
        #expect(v3 == nil)
        #expect(ledger.status(id: id)?.answer?.button == "yes")
    }

    @Test("Past the expiry time it is expired, and no answer is accepted afterwards")
    func expiry() {
        var ledger = QuestionLedger()
        let (id, _) = open(&ledger, expiresIn: 10)
        let v4 = ledger.expireDue(now: t0.addingTimeInterval(9))
        #expect(v4.isEmpty)
        #expect(ledger.nextExpiry == t0.addingTimeInterval(10))
        let v5 = ledger.answer(id: id, buttonID: "yes", now: t0.addingTimeInterval(10))
        #expect(v5 == nil)
        let expired = ledger.expireDue(now: t0.addingTimeInterval(10))
        #expect(expired.map(\.id) == [id])
        #expect(ledger.status(id: id)?.state == .expired)
        #expect(ledger.status(id: id)?.outcomeText == "Expired")
        #expect(ledger.nextExpiry == nil)
    }

    @Test("Withdrawing gives the same result however often it is called, and a finished question returns its state")
    func withdraw() throws {
        var ledger = QuestionLedger()
        let (id, _) = open(&ledger)
        let v6 = ledger.withdraw(id: id, now: t0)
        let first = try #require(v6)
        #expect(first.changed)
        #expect(first.status.state == .withdrawn)
        let v7 = ledger.withdraw(id: id, now: t0)
        let second = try #require(v7)
        #expect(!second.changed)
        #expect(second.status.state == .withdrawn)
        let v8 = ledger.answer(id: id, buttonID: "yes", now: t0)
        #expect(v8 == nil)

        let (answered, _) = open(&ledger)
        _ = ledger.answer(id: answered, buttonID: "no", now: t0)
        let v9 = ledger.withdraw(id: answered, now: t0)
        let after = try #require(v9)
        #expect(!after.changed)
        #expect(after.status.state == .answered)

        let v10 = ledger.withdraw(id: UUID(), now: t0)
        #expect(v10 == nil)
    }

    @Test("A finished question is kept for 10 minutes and is gone after that (404). Open questions are not removed")
    func retention() {
        var ledger = QuestionLedger()
        let (done, _) = open(&ledger)
        let (still, _) = open(&ledger, expiresIn: 7 * 86_400)
        _ = ledger.answer(id: done, buttonID: "yes", now: t0)
        ledger.prune(now: t0.addingTimeInterval(599))
        #expect(ledger.status(id: done)?.state == .answered)
        ledger.prune(now: t0.addingTimeInterval(600))
        #expect(ledger.status(id: done) == nil)
        #expect(ledger.status(id: still)?.state == .open)
    }

    @Test("An expired question is also kept for 10 minutes from its expiry time")
    func expiredRetention() {
        var ledger = QuestionLedger()
        let (id, _) = open(&ledger, expiresIn: 5)
        _ = ledger.expireDue(now: t0.addingTimeInterval(100))
        ledger.prune(now: t0.addingTimeInterval(5 + 599))
        #expect(ledger.status(id: id)?.state == .expired)
        ledger.prune(now: t0.addingTimeInterval(5 + 600))
        #expect(ledger.status(id: id) == nil)
    }

    @Test("5 open questions per source")
    func perSourceCap() {
        var ledger = QuestionLedger()
        for _ in 0..<5 { let r = open(&ledger, source: "ci").1; #expect((try? r.get()) != nil) }
        let v11 = open(&ledger, source: "ci")
        #expect(v11.1 == .failure(.tooManyForSource(source: "ci", limit: 5)))
        // Another source is accepted. No source also counts as one group.
        let v12 = open(&ledger, source: "example")
        #expect((try? v12.1.get()) != nil)
        for _ in 0..<5 { _ = open(&ledger, source: nil) }
        let v13 = open(&ledger, source: nil)
        #expect(v13.1 == .failure(.tooManyForSource(source: nil, limit: 5)))
    }

    @Test("20 open questions in total; answering or expiry frees a place")
    func totalCap() throws {
        var ledger = QuestionLedger()
        var ids: [UUID] = []
        for i in 0..<20 {
            let (id, result) = open(&ledger, source: "s\(i % 4)-\(i)", expiresIn: i == 0 ? 5 : 3_600)
            #expect((try? result.get()) != nil)
            ids.append(id)
        }
        #expect(ledger.openCount == 20)
        let v14 = open(&ledger, source: "new")
        #expect(v14.1 == .failure(.tooManyOpen(limit: 20)))
        _ = ledger.answer(id: ids[1], buttonID: "yes", now: t0)
        let v15 = open(&ledger, source: "new")
        #expect((try? v15.1.get()) != nil)
        let v16 = open(&ledger, source: "new2")
        #expect(v16.1 == .failure(.tooManyOpen(limit: 20)))
        // When the first question expires, it is tidied up at the moment of opening and frees a place.
        let (_, late) = open(&ledger, source: "new2", at: t0.addingTimeInterval(6))
        let expired = try late.get()
        #expect(expired.map(\.id) == [ids[0]])
    }
}

/// Wall clock for tests.
private final class TestClock: Sendable {
    private let value: Mutex<Date>
    init(_ start: Date) { value = Mutex(start) }
    var now: Date { value.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { value.withLock { $0 = $0.addingTimeInterval(seconds) } }
}

@Suite("Question centre (multiple threads, waiting)")
struct QuestionCentreTests {
    private let spec = QuestionSpec(buttons: QuestionButtonPreset.yesNo.buttons, expiresInMs: 60_000)

    @Test("Answering during a wait wakes it straight away as answered, and the change notification arrives too")
    func waitAnswered() async throws {
        let centre = QuestionCentre()
        let seen = Mutex<[QuestionState]>([])
        centre.setTransitionHandler { status in seen.withLock { $0.append(status.state) } }
        let id = UUID()
        _ = centre.open(id: id, source: "ci", spec: spec, receivedAt: Date())
        async let waited = centre.wait(id: id, timeout: 10)
        try await Task.sleep(for: .milliseconds(100))
        let started = Date()
        #expect(centre.answer(id: id, buttonID: "yes")?.state == .answered)
        let status = await waited
        #expect(status?.state == .answered)
        #expect(status?.answer?.label == "Yes")
        #expect(Date().timeIntervalSince(started) < 2)
        #expect(seen.withLock { $0 } == [.answered])
    }

    @Test("With no answer by the end of the wait, it is open")
    func waitTimeout() async {
        let centre = QuestionCentre()
        let id = UUID()
        _ = centre.open(id: id, source: nil, spec: spec, receivedAt: Date())
        let status = await centre.wait(id: id, timeout: 0.2)
        #expect(status?.state == .open)
        #expect(status?.answer == nil)
    }

    @Test("If expiry comes before the wait ends, it wakes as expired")
    func waitExpired() async {
        let centre = QuestionCentre()
        let id = UUID()
        let short = QuestionSpec(buttons: QuestionButtonPreset.ok.buttons, expiresInMs: 300)
        _ = centre.open(id: id, source: nil, spec: short, receivedAt: Date())
        let started = Date()
        let status = await centre.wait(id: id, timeout: 10)
        #expect(status?.state == .expired)
        #expect(Date().timeIntervalSince(started) < 3)
    }

    @Test("Withdrawing wakes the waiting request as withdrawn, and withdrawing again gives the same")
    func withdrawWakesWaiter() async throws {
        let centre = QuestionCentre()
        let id = UUID()
        _ = centre.open(id: id, source: nil, spec: spec, receivedAt: Date())
        async let waited = centre.wait(id: id, timeout: 10)
        try await Task.sleep(for: .milliseconds(100))
        #expect(centre.withdraw(id: id)?.state == .withdrawn)
        #expect(await waited?.state == .withdrawn)
        #expect(centre.withdraw(id: id)?.state == .withdrawn)
        #expect(centre.answer(id: id, buttonID: "yes") == nil)
    }

    @Test("An unknown id is nil (404)")
    func unknown() async {
        let centre = QuestionCentre()
        #expect(centre.status(id: UUID()) == nil)
        #expect(centre.withdraw(id: UUID()) == nil)
        #expect(await centre.wait(id: UUID(), timeout: 1) == nil)
    }

    @Test("A finished result disappears after 10 minutes (counted with an injected clock)")
    func retentionWithClock() {
        let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
        let centre = QuestionCentre(clock: { clock.now })
        let id = UUID()
        _ = centre.open(id: id, source: nil, spec: spec, receivedAt: clock.now)
        _ = centre.answer(id: id, buttonID: "no")
        clock.advance(599)
        #expect(centre.status(id: id)?.state == .answered)
        clock.advance(1)
        #expect(centre.status(id: id) == nil)
    }

    @Test("Only one is accepted even when answers arrive from several threads at once")
    func concurrentAnswers() async {
        let centre = QuestionCentre()
        let id = UUID()
        _ = centre.open(id: id, source: nil, spec: spec, receivedAt: Date())
        let accepted = await withTaskGroup(of: Bool.self) { group in
            for i in 0..<50 {
                group.addTask { centre.answer(id: id, buttonID: i % 2 == 0 ? "yes" : "no") != nil }
            }
            var n = 0
            for await ok in group where ok { n += 1 }
            return n
        }
        #expect(accepted == 1)
    }

    @Test("Even when the cap gives 429, questions that expired in the meantime are reported")
    func capFailureStillReportsExpired() {
        let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
        let centre = QuestionCentre(clock: { clock.now })
        let seen = Mutex<[QuestionStatus]>([])
        centre.setTransitionHandler { status in seen.withLock { $0.append(status) } }
        let short = QuestionSpec(buttons: QuestionButtonPreset.ok.buttons, expiresInMs: 1_000)
        let other = UUID()
        _ = centre.open(id: other, source: "other", spec: short, receivedAt: clock.now)
        for _ in 0..<5 {
            #expect((try? centre.open(id: UUID(), source: "example", spec: spec, receivedAt: clock.now).get()) != nil)
        }
        clock.advance(2)
        let result = centre.open(id: UUID(), source: "example", spec: spec, receivedAt: clock.now)
        guard case .failure = result else { Issue.record("Opened despite exceeding the cap"); return }
        #expect(seen.withLock { $0 } == [QuestionStatus(id: other, state: .expired)])
        #expect(centre.status(id: other)?.state == .expired)
    }

    @Test("Does not open beyond the cap (429)")
    func capThroughCentre() {
        let centre = QuestionCentre()
        for _ in 0..<5 {
            #expect((try? centre.open(id: UUID(), source: "ci", spec: spec, receivedAt: Date()).get()) != nil)
        }
        let result = centre.open(id: UUID(), source: "ci", spec: spec, receivedAt: Date())
        guard case .failure(let error) = result else { Issue.record("Opened despite exceeding the cap"); return }
        #expect(error == .tooManyForSource(source: "ci", limit: 5))
    }
}

@Suite("Question cards in the banner area")
struct BoardQuestionTests {
    private func question(_ title: String, key: String? = nil, source: String? = "ci") -> NotifyRequest {
        NotifyRequest(title: title, kind: .action, style: .banner, key: key, source: source,
                      question: QuestionSpec(buttons: QuestionButtonPreset.yesNo.buttons, expiresInMs: 60_000))
    }

    @Test("Questions go to the top area, oldest first, in arrival order even when mixed with durationMs: 0 banners")
    func decideOrder() {
        var board = BannerBoard()
        let q1 = board.receive(question("q1"), now: 1)
        board.receive(NotifyRequest(title: "sticky", kind: .action, style: .banner, durationMs: 0), now: 2)
        let q3 = board.receive(question("q3"), now: 3)
        #expect(q1.placement == .decide)
        #expect(q1.disposition == .shown)
        #expect(q3.disposition == .queued)
        #expect(board.decide.map(\.title) == ["q1", "sticky", "q3"])
        #expect(board.snapshot.decideHiddenCount == 1)
        #expect(board.decide.first?.question?.isLive == true)
        #expect(board.decide.first?.duration == nil)
    }

    @Test("The response id is the question id passed in")
    func stableID() {
        var board = BannerBoard()
        let id = UUID()
        let receipt = board.receive(question("q"), now: 0, id: id)
        #expect(receipt.itemID == id)
        #expect(receipt.cardID == id)
        #expect(board.card(id: id)?.question != nil)
    }

    @Test("Questions are not merged even with the same key (neither with each other nor with ordinary banners)")
    func noMerge() {
        var board = BannerBoard()
        board.receive(question("q1", key: "k"), now: 0)
        let second = board.receive(question("q2", key: "k"), now: 1)
        #expect(second.disposition != .merged)
        let plain = board.receive(NotifyRequest(title: "p", kind: .action, style: .banner, key: "k"), now: 2)
        #expect(plain.placement == .feed)
        #expect(board.decide.count == 2)
        #expect(board.feed.count == 1)
    }

    @Test("Questions are not grouped even when they arrive in a burst")
    func noGrouping() {
        var board = BannerBoard()
        for i in 0..<4 { board.receive(question("q\(i)"), now: Double(i) * 0.1) }
        #expect(board.decide.count == 4)
        #expect(board.feed.isEmpty)
    }

    @Test("A question is not closed by time and does not count as missed")
    func noTimeoutNoMissed() {
        var board = BannerBoard()
        board.setPresence(false, now: 0)
        board.receive(question("q"), now: 0)
        board.advance(to: 100_000)
        #expect(board.decide.count == 1)
        #expect(board.missed.isEmpty)
        #expect(board.nextDeadline == nil)
    }

    @Test("Changing phase: expiry, withdrawal. Outcome text in place of the time left")
    func phases() throws {
        var board = BannerBoard()
        let id = UUID()
        let t = Date()
        board.receive(question("q"), now: 0, id: id, receivedAt: t)
        let live = try #require(board.card(id: id)?.question)
        #expect(live.outcome == nil)
        #expect(CardContent(.question(live)).fields.map(\.text) == ["From ci"])
        // The number is there even when the whole expiry window is 1 minute or less.
        let window = live.expiresAt.timeIntervalSince(t)
        #expect(window <= 60)
        #expect(live.timeLeft(now: live.expiresAt.addingTimeInterval(-30))?.text == "0:30 left")
        #expect(BoardTimeRing.label(remaining: 30) == "0:30")
        #expect(BoardTimeRing.label(remaining: 660) == "11m")
        #expect(BoardTimeRing.label(remaining: 7300) == "2h 2m")
        let v17 = board.setQuestionPhase(id: id, .expired, now: 1)
        #expect(v17)
        #expect(board.card(id: id)?.question?.isLive == false)
        #expect(board.card(id: id)?.question?.outcome == "Expired")
        #expect(board.card(id: id)?.question?.timeLeft(now: t) == nil)
        let v18 = board.setQuestionPhase(id: id, .withdrawn, now: 1)
        #expect(v18)
        #expect(board.card(id: id)?.question?.outcome == "Answered elsewhere")
        let v19 = board.setQuestionPhase(id: UUID(), .expired, now: 1)
        #expect(!v19)
    }

    @Test("A remote host shows under its own name and local is hidden")
    func hostOnCard() {
        var remote = question("q")
        remote.host = "buildbox"
        let item = NotificationItem(request: remote, style: .banner, receivedAt: Date())
        let card = QuestionCard(item: item, spec: remote.question!, expiresAt: Date().addingTimeInterval(3_600))
        #expect(CardContent(.question(card)).fields.map(\.text) == ["From ci", "On buildbox"])
        var local = remote
        local.host = "local"
        let localCard = QuestionCard(item: NotificationItem(request: local, style: .banner, receivedAt: Date()),
                                     spec: local.question!, expiresAt: Date().addingTimeInterval(3_600))
        #expect(CardContent(.question(localCard)).fields.map(\.text) == ["From ci"])
    }

    @Test("Show again: a finished question shows only the result, without buttons, and can be closed")
    func readOnly() throws {
        var board = BannerBoard()
        let receipt = board.receiveReadOnlyQuestion(question("q"), outcome: "Answered: Yes", now: 0)
        let card = try #require(board.card(id: receipt.cardID)?.question)
        #expect(!card.isLive)
        #expect(card.outcome == "Answered: Yes")
        #expect(CardContent(.question(card)).fields.map(\.text) == ["From ci"])
        #expect(CardContent(.question(card)).buttons.map(\.label) == ["Close"])
        let v20 = board.dismiss(cardID: receipt.cardID, now: 1)
        #expect(v20 != nil)
        #expect(board.decide.isEmpty)
    }
}

@Suite("Question HTTP: paths, query, response")
struct QuestionHTTPTests {
    private func request(_ method: String, _ path: String, query: String? = nil) -> HTTPRequest {
        HTTPRequest(method: method, path: path, headers: ["host": "127.0.0.1:47817"], body: Data(), query: query)
    }

    @Test("GET /notify/<id>, ?wait=N, DELETE")
    func routes() {
        let id = UUID()
        let path = "/notify/\(id.uuidString.lowercased())"
        #expect(Router.route(request("GET", path)) == .questionStatus(id, wait: 0))
        #expect(Router.route(request("GET", path, query: "wait=30")) == .questionStatus(id, wait: 30))
        #expect(Router.route(request("DELETE", path)) == .withdrawQuestion(id))
    }

    @Test("An invalid wait gives 400, an unknown id shape 404, another method 405")
    func rejects() {
        let path = "/notify/\(UUID().uuidString)"
        guard case .reject(let s1, _) = Router.route(request("GET", path, query: "wait=56")) else { Issue.record("Not rejected"); return }
        #expect(s1 == .badRequest)
        guard case .reject(let s2, _) = Router.route(request("GET", path, query: "wait=abc")) else { Issue.record("Not rejected"); return }
        #expect(s2 == .badRequest)
        guard case .reject(let s3, _) = Router.route(request("GET", "/notify/not-a-uuid")) else { Issue.record("Not rejected"); return }
        #expect(s3 == .notFound)
        guard case .reject(let s4, _) = Router.route(request("POST", path)) else { Issue.record("Not rejected"); return }
        #expect(s4 == .methodNotAllowed)
        guard case .reject(let s5, _) = Router.route(request("GET", path + "/x")) else { Issue.record("Not rejected"); return }
        #expect(s5 == .notFound)
    }

    @Test("Reads the query in the request line")
    func parsesQuery() {
        let raw = "GET /notify/abc?wait=5&x=1 HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
        guard case .complete(let parsed) = HTTPRequestParser.parse(Data(raw.utf8)) else { Issue.record("Failed"); return }
        #expect(parsed.path == "/notify/abc")
        #expect(parsed.query == "wait=5&x=1")
        #expect(parsed.queryValue("wait") == "5")
        #expect(parsed.queryValue("y") == nil)
    }

    @Test("429 status")
    func tooMany() {
        #expect(HTTPStatus.tooManyRequests.rawValue == 429)
        #expect(HTTPResponse.error(.tooManyRequests, "x").serialised().starts(with: Data("HTTP/1.1 429 Too Many Requests".utf8)))
    }

    @Test("Question status response JSON: id, state, answer{button,label,at}")
    func statusJSON() throws {
        let id = UUID()
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let status = QuestionStatus(id: id, state: .answered, answer: QuestionAnswer(button: "yes", label: "Yes", at: at))
        let data = HTTPResponse.json(.ok, APIResponse.question(status)).body
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["ok"] as? Bool == true)
        #expect(object["id"] as? String == id.uuidString.lowercased())
        #expect(object["state"] as? String == "answered")
        let answer = try #require(object["answer"] as? [String: Any])
        #expect(answer["button"] as? String == "yes")
        #expect(answer["label"] as? String == "Yes")
        #expect(answer["at"] as? String == "2027-01-15T08:00:00.000Z")
    }

    @Test("POST response: keep the existing fields and add state and placement")
    func postResponse() throws {
        let id = UUID()
        let result = ReceiveBatchResult(
            results: [ReceiveResult(id: id, disposition: .shown, style: .banner, count: 1, pending: 0, placement: .decide)],
            usesStyles: false, questionID: id
        )
        let response = result.apiResponse(warning: nil, question: QuestionStatus(id: id, state: .open))
        #expect(response.id == id.uuidString.lowercased())
        #expect(response.status == "shown")
        #expect(response.style == "banner")
        #expect(response.placement == "decide")
        #expect(response.state == "open")
        #expect(response.answer == nil)
    }

    @Test("capabilities includes questions")
    func capabilities() {
        #expect(AppConfig.capabilities.contains("questions"))
        #expect(Set(AppConfig.capabilities).isSuperset(of: ["order", "group", "missed"]))
    }
}

@Suite("Questions in the recent list")
struct RecentQuestionTests {
    @Test("Questions are not merged even with the same key, and a result can be recorded")
    func recordsSeparately() {
        var list = RecentList()
        let spec = QuestionSpec(buttons: QuestionButtonPreset.ok.buttons)
        let a = list.record(NotifyRequest(title: "q1", key: "k", question: spec))
        let b = list.record(NotifyRequest(title: "q2", key: "k", question: spec))
        let c = list.record(NotifyRequest(title: "plain", key: "k"))
        #expect(list.entries.count == 3)
        #expect(a.id != b.id)
        #expect(c.count == 1)
        let v21 = list.setOutcome(id: a.id, outcome: "Answered: OK")
        #expect(v21)
        #expect(list.entry(id: a.id)?.outcome == "Answered: OK")
        #expect(list.entries.first?.id == c.id)
        let v22 = list.setOutcome(id: UUID(), outcome: "x")
        #expect(!v22)
    }
}
