import Foundation
import Testing
@testable import NotifierCore

@Suite("Multiple display styles and display time")
struct NotifyDeliveryTests {
    private func parse(_ json: String) -> Result<NotifyRequest, NotifyValidationError> {
        NotifyRequestParser.parse(Data(json.utf8))
    }

    @Test("styles preserves order and removes duplicates; the existing style is unchanged")
    func stylesAndLegacy() throws {
        let request = try parse(#"{"title":"t","styles":["cursor","BANNER","cursor"]}"#).get()
        #expect(request.resolvedStyles == [.cursor, .banner])
        #expect(try parse(#"{"title":"t","style":"banner"}"#).get().resolvedStyles == [.banner])
        #expect(try parse(#"{"title":"t","kind":"action"}"#).get().resolvedStyles == [.banner])
        #expect(try parse(#"{"title":"t"}"#).get().resolvedStyles == [.cursor])
        #expect(parse(#"{"title":"t","style":"banner","styles":["cursor"]}"#) == .failure(.conflictingStyles))
    }

    @Test("Invalid styles reject the whole request", arguments: [
        "[]", "[\"banner\",\"popup\"]", "[\"banner\",3]", "\"banner\"", "true"
    ])
    func invalidStyles(value: String) {
        #expect(parse("{\"title\":\"t\",\"styles\":\(value)}") == .failure(.invalidStyles))
    }

    @Test("Only millisecond numbers are allowed", arguments: ["-1", "1.5", "true", "false", "\"1000\"", "86400001", "{}", "[]"])
    func invalidDuration(value: String) {
        #expect(parse("{\"title\":\"t\",\"durationMs\":\(value)}") == .failure(.invalidDuration))
    }

    @Test("Millisecond boundaries, defaults, persistent banner and cursor rejection")
    func durationPolicy() throws {
        let both = try parse(#"{"title":"t","styles":["banner","cursor"],"durationMs":1250}"#).get()
        #expect(both.autoDismissInterval(for: .banner) == 1.25)
        #expect(both.autoDismissInterval(for: .cursor) == 1.25)
        #expect(try parse(#"{"title":"t","durationMs":1}"#).get().autoDismissInterval(for: .cursor) == 0.001)
        #expect(try parse(#"{"title":"t","durationMs":86400000}"#).get().durationMs == 86_400_000)
        let defaults = try parse(#"{"title":"t","styles":["banner","cursor"],"durationMs":null}"#).get()
        #expect(defaults.autoDismissInterval(for: .banner) == 10)
        #expect(defaults.autoDismissInterval(for: .cursor) == 4)
        let sticky = try parse(#"{"title":"t","styles":["banner"],"durationMs":0}"#).get()
        #expect(sticky.autoDismissInterval(for: .banner) == nil)
        #expect(try parse(#"{"title":"t","kind":"action","durationMs":0}"#).get().durationMs == 0)
        #expect(parse(#"{"title":"t","durationMs":0}"#) == .failure(.persistentCursor))
        #expect(parse(#"{"title":"t","styles":["banner","cursor"],"durationMs":0}"#) == .failure(.persistentCursor))
    }

    @Test("One request enters each queue only once and is unaffected by the other's completion")
    func fanoutAndQueue() throws {
        var scheduler = NotificationScheduler()
        let blocker = scheduler.enqueue(NotifyRequest(title: "existing banner", style: .banner)).item
        let request = try parse(#"{"title":"t","styles":["banner","cursor","banner"],"key":"same","durationMs":1200}"#).get()
        let outcomes = scheduler.enqueueAll(request)
        #expect(outcomes.count == 2)
        guard case .queued(let banner, _) = outcomes[0], case .showNow(let cursor) = outcomes[1] else {
            Issue.record("The banner should be waiting and the cursor toast shown immediately"); return
        }
        #expect(banner.id != cursor.id)
        #expect(banner.request.resolvedStyles == [.banner]) // snooze is banner only
        #expect(banner.request.durationMs == 1200)
        let updated = scheduler.enqueueAll(request)
        #expect(updated.allSatisfy { $0.item.count == 2 })
        #expect(scheduler.pendingCount(.banner) == 1)
        #expect(scheduler.pendingCount(.cursor) == 0)
        scheduler.finish(.cursor, id: cursor.id)
        #expect(scheduler.current(.banner)?.id == blocker.id)
        #expect(scheduler.finish(.banner, id: blocker.id)?.id == banner.id)
        #expect(scheduler.current(.cursor) == nil)
    }

    @Test("The existing response is kept, and the styles response carries results per style")
    func responses() throws {
        var scheduler = NotificationScheduler()
        _ = scheduler.enqueue(NotifyRequest(title: "existing", style: .banner))
        let request = NotifyRequest(title: "t", styles: [.banner, .cursor])
        let outcomes = scheduler.enqueueAll(request)
        let results = outcomes.map { ReceiveResult(outcome: $0, pending: scheduler.pendingCount($0.item.style)) }
        let batch = ReceiveBatchResult(results: results, usesStyles: true).apiResponse
        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(batch)) as? [String: Any])
        let values = try #require(json["results"] as? [[String: Any]])
        #expect(json["status"] == nil)
        #expect(values.map { $0["style"] as? String } == ["banner", "cursor"])
        #expect(values.map { $0["status"] as? String } == ["queued", "shown"])
        let legacy = ReceiveBatchResult(results: [results[1]], usesStyles: false).apiResponse
        #expect(legacy.results == nil)
        #expect(legacy.status == "shown")
        #expect(legacy.style == "cursor")
    }
}

@Suite("Display time elapsing and pausing")
struct DisplayLifetimeTests {
    @Test("Calculates actual elapsed time without 250ms tick rounding")
    func elapsedAndPause() {
        var life = DisplayLifetime(duration: 1.25, now: 10)
        #expect(life.remaining(at: 10.125) == 1.125)
        life.setPaused(true, now: 10.25)
        #expect(life.remaining(at: 100) == 1)
        life.setPaused(true, now: 101)
        life.setPaused(false, now: 110)
        life.setPaused(false, now: 110.5)
        #expect(life.remaining(at: 110.75) == 0.25)
        #expect(life.remaining(at: 111.1) == 0)
    }

    @Test("Indefinite, and updates during hover")
    func persistentAndReset() {
        var life = DisplayLifetime(duration: nil, now: 0)
        #expect(life.remaining(at: 100_000) == nil)
        life.setPaused(true, now: 100_000)
        life.setPaused(false, now: 200_000)
        #expect(life.remaining(at: 300_000) == nil)
        life = DisplayLifetime(duration: 0.125, now: 10, paused: true)
        #expect(life.remaining(at: 100) == 0.125)
        life.setPaused(false, now: 100)
        #expect(life.remaining(at: 100.125) == 0)
    }
}
