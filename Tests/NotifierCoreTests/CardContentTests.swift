import Foundation
import Testing
@testable import NotifierCore

@Suite("Card content: named values, time, outcome, buttons")
struct CardContentTests {
    private func item(_ request: NotifyRequest, count: Int = 1) -> NotificationItem {
        var item = NotificationItem(request: request, style: .banner, receivedAt: Date())
        item.count = count
        return item
    }

    private func request(source: String? = nil, host: String? = nil, ref: String? = nil, url: String? = nil,
                         kind: NotifyKind = .done, title: String = "Build finished", group: String? = nil) -> NotifyRequest {
        NotifyRequest(title: title, kind: kind, url: url.flatMap(URL.init(string:)), source: source, ref: ref,
                      group: group, host: host)
    }

    private func question(_ buttons: [QuestionButton], phase: QuestionCard.Phase = .open) -> QuestionCard {
        var asked = request(source: "ci", kind: .action, title: "Release?")
        asked.question = QuestionSpec(buttons: buttons, expiresInMs: 60_000)
        let item = item(asked)
        return QuestionCard(item: item, spec: asked.question!, expiresAt: item.receivedAt.addingTimeInterval(60), phase: phase)
    }

    @Test("Each value has its name, and the sender and host are never joined")
    func fields() {
        let content = CardContent(.single(item(request(source: "ci", host: "build-01", ref: "#482"))))
        #expect(content.fields.map(\.text) == ["From ci", "On build-01", "Ref #482"])
    }

    @Test("A missing value leaves out its name too, and so does this Mac as the host")
    func missingFields() {
        #expect(CardContent(.single(item(request()))).fields.isEmpty)
        #expect(CardContent(.single(item(request(ref: "app-1")))).fields == [CardField(.ref, "app-1")])
        #expect(CardField.fields(source: "ci", host: "local", ref: nil) == [CardField(.from, "ci")])
        #expect(CardField.fields(source: "ci", host: " Local ", ref: "") == [CardField(.from, "ci")])
        #expect(CardField.fields(source: " ", host: nil, ref: nil).isEmpty)
    }

    @Test("Time left: always a number with what it means, also at 60 seconds or less")
    func time() {
        #expect(CardTime(remaining: 86_400).text == "24h left")
        #expect(CardTime(remaining: 660).text == "11m left")
        #expect(CardTime(remaining: 120).text == "2:00 left")
        #expect(CardTime(remaining: 8).text == "0:08 left")
        #expect(CardTime(remaining: -1).text == "0:00 left")
        #expect(!CardTime(remaining: 10.5).isUrgent)
        #expect(CardTime(remaining: 10).isUrgent)
    }

    @Test("Rounded up at every boundary: a new 24-hour question stays at 24h until 23 hours are left", arguments: [
        (86_400, "24h", 3_600), (86_399, "24h", 3_599), (82_800.5, "24h", 0.5), (82_800, "23h", 3_600),
        (36_001, "11h", 1), (36_000, "10h", 60), (35_999, "10h", 59), (35_940, "9h 59m", 60), (35_939, "9h 59m", 59),
        (7_201, "2h 1m", 1), (7_200, "2h", 60), (7_140, "1h 59m", 60), (3_661, "1h 2m", 1), (3_660, "1h 1m", 60),
        (3_601, "1h 1m", 1), (3_600, "1h", 60), (3_540.25, "1h", 0.25), (3_540, "59m", 60),
        (601, "11m", 1), (600, "10:00", 1), (599.4, "10:00", 0.4), (60, "1:00", 1), (59, "0:59", 1), (1, "0:01", 1), (0.2, "0:01", 0.2),
    ] as [(TimeInterval, String, TimeInterval)])
    func timeBoundaries(remaining: TimeInterval, number: String, changesIn: TimeInterval) throws {
        let time = CardTime(remaining: remaining)
        #expect(time.number == number)
        let change = try #require(time.changesIn)
        #expect(abs(change - changesIn) < 1e-6)
        // Just before the change the text is still the same, and at the change it is different.
        #expect(CardTime(remaining: remaining - change + 0.01).number == number)
        #expect(CardTime(remaining: remaining - change).number != number)
    }

    @Test("From 25 hours to the end the text only goes down, one unit at a time, and never says less than is left")
    func timeNeverJumps() throws {
        /// Seconds written in a text such as "9h 59m" or "9:05".
        func seconds(_ text: String) -> Int {
            if text.contains(":") {
                let parts = text.split(separator: ":").compactMap { Int($0) }
                return parts[0] * 60 + parts[1]
            }
            return text.split(separator: " ").reduce(0) { $0 + (Int($1.dropLast()) ?? 0) * ($1.hasSuffix("h") ? 3_600 : 60) }
        }
        var remaining: TimeInterval = 90_000
        var shown = seconds(CardTime(remaining: remaining).number)
        var steps = 0
        while let change = CardTime(remaining: remaining).changesIn {
            remaining -= change
            let next = seconds(CardTime(remaining: remaining).number)
            #expect(shown - next == (shown > 36_000 ? 3_600 : shown > 600 ? 60 : 1))
            #expect(Double(next) >= remaining)
            shown = next
            steps += 1
        }
        #expect(shown == 0)
        // 15 hours one by one, then 590 minutes, then 600 seconds.
        #expect(steps == 15 + 590 + 600)
    }

    @Test("VoiceOver gets whole words", arguments: [
        (86_400, "24 hours left"), (35_940, "9 hours 59 minutes left"), (3_660, "1 hour 1 minute left"), (3_600, "1 hour left"),
        (600, "10 minutes left"), (65, "1 minute 5 seconds left"), (1, "1 second left"), (0, "0 seconds left"),
    ] as [(TimeInterval, String)])
    func spokenTime(remaining: TimeInterval, spoken: String) {
        #expect(CardTime(remaining: remaining).spoken == spoken)
    }

    @Test("Nothing left needs no further change, and a tiny remainder does not count as another second")
    func timeEnds() {
        #expect(CardTime(remaining: 0).changesIn == nil)
        #expect(CardTime(remaining: -5).changesIn == nil)
        #expect(CardTime(remaining: 82_800.000_1).number == "23h")
        #expect(CardTime(remaining: 10.000_1).isUrgent)
    }

    @Test("A question has its time left only while open, and its outcome only once finished")
    func questionOutcome() {
        let ok = QuestionButton(id: "ok", label: "OK", role: .default)
        let open = question([ok])
        #expect(open.timeLeft(now: open.item.receivedAt.addingTimeInterval(52))?.text == "0:08 left")
        #expect(CardContent(.question(open)).outcome == nil)
        for (phase, text) in [(QuestionCard.Phase.expired, "Expired"), (.withdrawn, "Answered elsewhere"),
                              (.readOnly(outcome: "Answered: Yes"), "Answered: Yes")] {
            let done = question([ok], phase: phase)
            #expect(done.timeLeft(now: Date()) == nil)
            #expect(CardContent(.question(done)).outcome == text)
            #expect(CardContent(.question(done)).fields.map(\.text) == ["From ci"])
        }
    }

    @Test("A question without a sender says nothing in its place, but is still announced as a question")
    func anonymousQuestion() {
        var card = question([QuestionButton(id: "ok", label: "OK", role: .default)])
        card.item.request.source = nil
        let content = CardContent(.question(card))
        #expect(content.fields.isEmpty)
        #expect(content.outcome == nil)
        #expect(content.accessibilityLabel == "Question: Release?")
    }

    @Test("Buttons: cancel first and default last for a question; Close and Open otherwise")
    func buttons() {
        let content = CardContent(.question(question(QuestionButtonPreset.yesNoCancel.buttons)))
        #expect(content.actions == .answer)
        #expect(content.buttons.map(\.id) == ["cancel", "no", "yes"])

        let expired = CardContent(.question(question(QuestionButtonPreset.yesNo.buttons, phase: .expired)))
        #expect(expired.actions == .answer)

        let readOnly = CardContent(.question(question(QuestionButtonPreset.yesNo.buttons, phase: .readOnly(outcome: "Expired"))))
        #expect(readOnly.actions == .dismiss)
        #expect(readOnly.buttons.map(\.label) == ["Close"])

        #expect(CardContent(.single(item(request()))).buttons.map(\.label) == ["Close"])
        let linked = CardContent(.single(item(request(url: "https://example.com"))))
        #expect(linked.buttons.map(\.label) == ["Close", "Open"])
        #expect(linked.buttons.last?.role == .default)
        #expect(linked.toolTip == "https://example.com")
    }

    @Test("The merge count appears from two")
    func count() {
        #expect(CardContent(.single(item(request()))).count == nil)
        #expect(CardContent(.single(item(request(), count: 3))).count == 3)
    }

    @Test("Group card: the host is On, not a reference, and only values shared by every member are named")
    func group() {
        let same = [item(request(source: "ci", host: "build-01", ref: "#1", kind: .failure, title: "a")),
                    item(request(source: "ci", host: "build-01", ref: "#2", title: "b"), count: 2)]
        let group = BurstGroup(groupingKey: "source:ci@build-01", label: "ci", host: "build-01", members: same, lastArrival: 0)
        let content = CardContent(.group(group))
        #expect(content.fields.map(\.text) == ["From ci", "On build-01"])
        #expect(content.lines == ["✕ a"])
        #expect(CardContent(.group(group), expanded: true).lines == ["✕ a", "✓ b ×2"])
        #expect(content.buttons.map(\.label) == ["Close"])

        let mixed = [item(request(source: "ci", host: "build-01", group: "nightly")),
                     item(request(source: "lint", host: nil, group: "nightly"))]
        let named = BurstGroup(groupingKey: "group:nightly", label: "ci", host: nil, members: mixed, lastArrival: 0)
        #expect(CardContent(.group(named)).fields.isEmpty)
    }

    @Test("Too narrow: On is truncated, then left out, then Ref, and From stays")
    func fit() {
        let natural: [(name: CardField.Name, width: Double)] = [(.from, 60), (.on, 100), (.ref, 60)]
        func widths(_ available: Double) -> [Double?] {
            CardField.fit(natural, spacing: 10, minimum: 40, available: available)
        }
        #expect(widths(240) == [60, 100, 60])
        #expect(widths(200) == [60, 60, 60])
        #expect(widths(179) == [60, nil, 60])
        #expect(widths(120) == [60, nil, 50])
        #expect(widths(100) == [60, nil, nil])
        #expect(widths(30) == [30, nil, nil])
        #expect(CardField.fit([(.ref, 90)], spacing: 10, minimum: 40, available: 30) == [30])
        #expect(CardField.fit([], spacing: 10, minimum: 40, available: 30).isEmpty)
    }
}
