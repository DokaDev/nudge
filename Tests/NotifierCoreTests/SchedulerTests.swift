import Foundation
import Testing
@testable import NotifierCore

@Suite("Queueing and merging")
struct SchedulerTests {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    private func banner(_ title: String, key: String? = nil) -> NotifyRequest {
        NotifyRequest(title: title, kind: .action, key: key)
    }

    private func cursor(_ title: String, key: String? = nil) -> NotifyRequest {
        NotifyRequest(title: title, kind: .done, key: key)
    }

    @Test("Shows straight away if the queue is empty, and the next one queues")
    func showThenQueue() {
        var s = NotificationScheduler()
        let first = s.enqueue(banner("1"), now: t0)
        guard case .showNow(let item1) = first else { Issue.record("Not showNow: \(first)"); return }
        let second = s.enqueue(banner("2"), now: t0)
        guard case .queued(_, let position) = second else { Issue.record("Not queued: \(second)"); return }
        #expect(position == 1)
        #expect(s.current(.banner)?.id == item1.id)
        #expect(s.pendingCount(.banner) == 1)
    }

    @Test("The banner and cursor queues are separate, so one of each shows at the same time")
    func lanesAreIndependent() {
        var s = NotificationScheduler()
        let b = s.enqueue(banner("b"), now: t0)
        let c = s.enqueue(cursor("c"), now: t0)
        if case .showNow = b {} else { Issue.record("The banner should show straight away") }
        if case .showNow = c {} else { Issue.record("The cursor toast should show straight away too") }
        #expect(s.current(.banner)?.request.title == "b")
        #expect(s.current(.cursor)?.request.title == "c")
    }

    @Test("The same key as the one showing replaces the content and raises the count")
    func mergeIntoCurrent() {
        var s = NotificationScheduler()
        _ = s.enqueue(banner("first", key: "app-1"), now: t0)
        let outcome = s.enqueue(banner("second", key: "app-1"), now: t0.addingTimeInterval(5))
        guard case .mergedIntoCurrent(let item) = outcome else { Issue.record("Not merged: \(outcome)"); return }
        #expect(item.count == 2)
        #expect(item.request.title == "second")
        #expect(item.updatedAt == t0.addingTimeInterval(5))
        #expect(s.pendingCount(.banner) == 0)
    }

    @Test("The same key as a waiting one is merged too")
    func mergeIntoPending() {
        var s = NotificationScheduler()
        _ = s.enqueue(banner("A"), now: t0)
        _ = s.enqueue(banner("B1", key: "B"), now: t0)
        _ = s.enqueue(banner("C"), now: t0)
        let outcome = s.enqueue(banner("B2", key: "B"), now: t0)
        guard case .mergedIntoPending(let item, let position) = outcome else {
            Issue.record("Not merged: \(outcome)"); return
        }
        #expect(position == 1)
        #expect(item.count == 2)
        #expect(item.request.title == "B2")
        #expect(s.pendingCount(.banner) == 2)
    }

    @Test("Without a key there is no merging")
    func noKeyNoMerge() {
        var s = NotificationScheduler()
        _ = s.enqueue(banner("same title"), now: t0)
        let outcome = s.enqueue(banner("same title"), now: t0)
        if case .queued = outcome {} else { Issue.record("Should queue: \(outcome)") }
    }

    @Test("The same key in another queue is not merged")
    func keyMergeIsPerLane() {
        var s = NotificationScheduler()
        _ = s.enqueue(banner("banner", key: "K"), now: t0)
        let outcome = s.enqueue(cursor("cursor", key: "K"), now: t0)
        if case .showNow = outcome {} else { Issue.record("Should show straight away in the cursor queue: \(outcome)") }
    }

    @Test("When one finishes, the next comes up in order")
    func finishAdvances() {
        var s = NotificationScheduler()
        let a = s.enqueue(banner("A"), now: t0).item
        let b = s.enqueue(banner("B"), now: t0).item
        let c = s.enqueue(banner("C"), now: t0).item
        #expect(s.finish(.banner, id: a.id)?.id == b.id)
        #expect(s.finish(.banner, id: b.id)?.id == c.id)
        #expect(s.finish(.banner, id: c.id) == nil)
        #expect(s.current(.banner) == nil)
    }

    @Test("Finishing with an id other than the one showing does nothing")
    func finishWithStaleID() {
        var s = NotificationScheduler()
        let a = s.enqueue(banner("A"), now: t0).item
        _ = s.enqueue(banner("B"), now: t0)
        #expect(s.finish(.banner, id: UUID()) == nil)
        #expect(s.current(.banner)?.id == a.id)
        #expect(s.pendingCount(.banner) == 1)
    }

    @Test("The same key arriving after it has finished shows anew")
    func keyAfterFinish() {
        var s = NotificationScheduler()
        let a = s.enqueue(banner("A", key: "K"), now: t0).item
        s.finish(.banner, id: a.id)
        let outcome = s.enqueue(banner("A again", key: "K"), now: t0)
        guard case .showNow(let item) = outcome else { Issue.record("Should show anew: \(outcome)"); return }
        #expect(item.count == 1)
    }

    @Test("Converting to a response result")
    func receiveResultMapping() {
        var s = NotificationScheduler()
        let shown = s.enqueue(banner("A", key: "K"), now: t0)
        #expect(ReceiveResult(outcome: shown, pending: 0).disposition == .shown)
        let merged = s.enqueue(banner("A2", key: "K"), now: t0)
        let result = ReceiveResult(outcome: merged, pending: 0)
        #expect(result.disposition == .merged)
        #expect(result.count == 2)
        #expect(result.apiResponse.status == "merged")
        #expect(result.apiResponse.style == "banner")
        let queued = s.enqueue(banner("B"), now: t0)
        #expect(ReceiveResult(outcome: queued, pending: 1).disposition == .queued)
    }
}

@Suite("Cursor toast stacking")
struct CursorStackTests {
    private let t0 = Date(timeIntervalSince1970: 4_000_000)

    private func cursor(_ title: String, key: String? = nil, durationMs: Int? = nil) -> NotifyRequest {
        NotifyRequest(title: title, kind: .done, key: key, durationMs: durationMs)
    }

    @Test("Up to four show straight away and stack in order of appearance; from the fifth they queue")
    func capFour() {
        var s = NotificationScheduler()
        #expect(NotificationScheduler.cursorCapacity == 4)
        for i in 1...4 {
            let outcome = s.enqueue(cursor("\(i)"), now: t0)
            if case .showNow = outcome {} else { Issue.record("Number \(i) should show straight away: \(outcome)") }
        }
        let fifth = s.enqueue(cursor("5"), now: t0)
        guard case .queued(_, let position) = fifth else { Issue.record("The fifth should queue: \(fifth)"); return }
        #expect(position == 1)
        #expect(s.visible(.cursor).map(\.request.title) == ["1", "2", "3", "4"])
        #expect(s.pendingCount(.cursor) == 1)
    }

    @Test("When one finishes, the rest keep their order and the waiting one is added at the end")
    func slotFreesPullsFromQueue() {
        var s = NotificationScheduler()
        let items = (1...6).map { s.enqueue(cursor("\($0)"), now: t0).item }
        let promoted = s.finish(.cursor, id: items[1].id)
        #expect(promoted?.id == items[4].id)
        #expect(s.visible(.cursor).map(\.request.title) == ["1", "3", "4", "5"])
        #expect(s.pendingCount(.cursor) == 1)
        #expect(s.finish(.cursor, id: items[0].id)?.id == items[5].id)
        #expect(s.visible(.cursor).map(\.request.title) == ["3", "4", "5", "6"])
        #expect(s.finish(.cursor, id: items[3].id) == nil)
        #expect(s.visible(.cursor).map(\.request.title) == ["3", "5", "6"])
    }

    @Test("Finishing with an id that is not showing (already finished or waiting) does nothing")
    func finishUnknownOrPending() {
        var s = NotificationScheduler()
        let items = (1...5).map { s.enqueue(cursor("\($0)"), now: t0).item }
        let before = s
        #expect(s.finish(.cursor, id: UUID()) == nil)
        #expect(s.finish(.cursor, id: items[4].id) == nil)
        #expect(s == before)
        s.finish(.cursor, id: items[0].id)
        #expect(s.finish(.cursor, id: items[0].id) == nil)
    }

    @Test("The same key merges in place even in the middle of the column")
    func mergeIntoVisibleMiddle() {
        var s = NotificationScheduler()
        _ = s.enqueue(cursor("A"), now: t0)
        let b = s.enqueue(cursor("B1", key: "B"), now: t0).item
        _ = s.enqueue(cursor("C"), now: t0)
        let outcome = s.enqueue(cursor("B2", key: "B"), now: t0.addingTimeInterval(2))
        guard case .mergedIntoCurrent(let merged) = outcome else { Issue.record("Should merge into the visible one: \(outcome)"); return }
        #expect(merged.id == b.id)
        #expect(merged.count == 2)
        #expect(merged.updatedAt == t0.addingTimeInterval(2))
        #expect(s.visible(.cursor).map(\.request.title) == ["A", "B2", "C"])
        #expect(s.pendingCount(.cursor) == 0)
    }

    @Test("When full, the same key does not queue but merges into the visible one; it also merges with a waiting one")
    func mergeWhenFull() {
        var s = NotificationScheduler()
        _ = s.enqueue(cursor("A", key: "A"), now: t0)
        for i in 2...4 { _ = s.enqueue(cursor("\(i)"), now: t0) }
        _ = s.enqueue(cursor("Q1", key: "Q"), now: t0)
        if case .mergedIntoCurrent = s.enqueue(cursor("A2", key: "A"), now: t0) {} else { Issue.record("A should merge into the visible one") }
        guard case .mergedIntoPending(let q, let position) = s.enqueue(cursor("Q2", key: "Q"), now: t0) else {
            Issue.record("Q should merge into the waiting one"); return
        }
        #expect(position == 1)
        #expect(q.count == 2)
        #expect(s.pendingCount(.cursor) == 1)
    }

    @Test("An indefinite (internal request) cursor toast also takes only its own slot and does not block other toasts")
    func infiniteTakesOnlyItsSlot() {
        var s = NotificationScheduler()
        let forever = s.enqueue(cursor("forever", durationMs: 0), now: t0).item
        #expect(forever.request.autoDismissInterval(for: .cursor) == nil)
        let others = (1...5).map { s.enqueue(cursor("\($0)"), now: t0).item }
        #expect(s.visible(.cursor).count == 4)
        // The others finish one by one and keep cycling.
        #expect(s.finish(.cursor, id: others[0].id)?.id == others[3].id)
        #expect(s.finish(.cursor, id: others[1].id)?.id == others[4].id)
        #expect(s.visible(.cursor).first?.id == forever.id)
        #expect(s.pendingCount(.cursor) == 0)
    }

    @Test("The banner queue still shows one at a time")
    func bannerStillSingle() {
        var s = NotificationScheduler()
        _ = s.enqueue(NotifyRequest(title: "1", kind: .action), now: t0)
        let second = s.enqueue(NotifyRequest(title: "2", kind: .action), now: t0)
        if case .queued = second {} else { Issue.record("The second banner should queue: \(second)") }
        #expect(s.visible(.banner).count == 1)
    }

    @Test("Clearing everything leaves the cursor queue capacity unchanged")
    func clearKeepsCapacity() {
        var s = NotificationScheduler()
        _ = s.enqueue(cursor("1"), now: t0)
        s.clearAll()
        #expect(s.cursor.capacity == 4)
        #expect(s.visible(.cursor).isEmpty)
    }
}

@Suite("Recent list")
struct RecentListTests {
    @Test("Newest first, at most 10")
    func capacity() {
        var list = RecentList(capacity: 10)
        for i in 0..<12 {
            list.record(NotifyRequest(title: "\(i)"))
        }
        #expect(list.entries.count == 10)
        #expect(list.entries.first?.title == "11")
        #expect(list.entries.last?.title == "2")
    }

    @Test("The same key is merged into one and moved to the front")
    func mergeByKey() {
        var list = RecentList()
        let first = list.record(NotifyRequest(title: "app-1 first", key: "app-1"))
        list.record(NotifyRequest(title: "another one"))
        let merged = list.record(NotifyRequest(title: "app-1 again", key: "app-1"))
        #expect(list.entries.count == 2)
        #expect(list.entries.first?.title == "app-1 again")
        #expect(merged.count == 2)
        #expect(merged.id == first.id)
    }

    @Test("The Do Not Disturb mark remains")
    func suppressedFlag() {
        var list = RecentList()
        list.record(NotifyRequest(title: "quietly"), suppressed: true)
        #expect(list.entries.first?.suppressed == true)
    }

    @Test("An entry keeps the whole request received")
    func keepsRequest() {
        var list = RecentList()
        let request = NotifyRequest(
            title: "Sample failed", body: "stage 2", kind: .failure,
            url: URL(string: "https://example.com/run/1"), key: "example:1",
            source: "example", ref: "app-1", icon: NotifyIcon(rawValue: "sample"),
            styles: [.banner, .cursor], durationMs: 0
        )
        let entry = list.record(request)
        #expect(entry.request == request)
        #expect(list.requestToShowAgain(id: entry.id) == request)
        #expect(entry.title == "Sample failed")
        #expect(entry.url == request.url)
    }

    @Test("A merged entry keeps the last request")
    func mergedKeepsLatestRequest() {
        var list = RecentList()
        list.record(NotifyRequest(title: "app-1 first", kind: .action, key: "app-1", styles: [.banner]))
        let latest = NotifyRequest(title: "app-1 again", kind: .done, key: "app-1", icon: NotifyIcon(rawValue: "example"),
                                   styles: [.cursor], durationMs: 2_000)
        let merged = list.record(latest)
        #expect(merged.count == 2)
        #expect(list.requestToShowAgain(id: merged.id) == latest)
    }

    @Test("Taking out a show-again request leaves the count, order and Do Not Disturb mark unchanged")
    func showAgainLeavesListUntouched() {
        var list = RecentList()
        let old = list.record(NotifyRequest(title: "received quietly", key: "K"), suppressed: true)
        list.record(NotifyRequest(title: "K", key: "K"), suppressed: true)
        list.record(NotifyRequest(title: "newest"))
        let before = list
        let request = list.requestToShowAgain(id: old.id)
        #expect(request?.title == "K")
        #expect(list == before)
        #expect(list.entries.map(\.title) == ["newest", "K"])
        #expect(list.entries[1].count == 2)
        #expect(list.entries[1].suppressed)
    }

    @Test("An entry pushed out of the list cannot be shown again")
    func showAgainEvicted() {
        var list = RecentList(capacity: 2)
        let first = list.record(NotifyRequest(title: "1"))
        list.record(NotifyRequest(title: "2"))
        list.record(NotifyRequest(title: "3"))
        #expect(list.requestToShowAgain(id: first.id) == nil)
        #expect(list.entries.count == 2)
    }

    @Test("Show again does not record and bypasses Do Not Disturb; newly received notifications follow both")
    func deliveryOrigin() {
        #expect(DeliveryOrigin.received.recordsInRecents)
        #expect(DeliveryOrigin.received.respectsDoNotDisturb)
        #expect(!DeliveryOrigin.showAgain.recordsInRecents)
        #expect(!DeliveryOrigin.showAgain.respectsDoNotDisturb)
    }

    @Test("Recording and suppressing are decided separately according to whether Do Not Disturb is on or off")
    func deliveryPlan() {
        #expect(DeliveryOrigin.received.plan(doNotDisturb: false) == DeliveryPlan(records: true, suppresses: false))
        #expect(DeliveryOrigin.received.plan(doNotDisturb: true) == DeliveryPlan(records: true, suppresses: true))
        #expect(DeliveryOrigin.showAgain.plan(doNotDisturb: false) == DeliveryPlan(records: false, suppresses: false))
        #expect(DeliveryOrigin.showAgain.plan(doNotDisturb: true) == DeliveryPlan(records: false, suppresses: false))
    }

    @Test("A show-again request enters the same queues as the first time with the same display time, and merges by the same key")
    func showAgainUsesSchedulerPath() {
        let t0 = Date(timeIntervalSince1970: 3_000_000)
        var list = RecentList()
        let request = NotifyRequest(title: "both", kind: .action, key: "both",
                                    styles: [.banner, .cursor], durationMs: 5_000)
        let entry = list.record(request)
        var s = NotificationScheduler()
        _ = s.enqueueAll(request, now: t0)

        let again = list.requestToShowAgain(id: entry.id)!
        let outcomes = s.enqueueAll(again, now: t0.addingTimeInterval(1))
        #expect(outcomes.map(\.item.style) == [.banner, .cursor])
        for outcome in outcomes {
            guard case .mergedIntoCurrent(let item) = outcome else {
                Issue.record("Should merge into the visible notification with the same key: \(outcome)")
                continue
            }
            #expect(item.count == 2)
            #expect(item.request.autoDismissInterval(for: item.style) == 5)
        }
        #expect(s.pendingCount(.banner) == 0)
        #expect(s.pendingCount(.cursor) == 0)
        #expect(list.entries.first?.count == 1)
    }
}

@Suite("Snooze scheduling")
struct SnoozeBookTests {
    private let t0 = Date(timeIntervalSince1970: 2_000_000)

    @Test("After 600 seconds by default")
    func defaultDelay() {
        var book = SnoozeBook()
        let entry = book.add(NotifyRequest(title: "t"), now: t0)
        #expect(entry.fireAt == t0.addingTimeInterval(600))
        #expect(book.secondsUntilNext(now: t0) == 600)
    }

    @Test("Takes out only those that are due")
    func popDue() {
        var book = SnoozeBook()
        book.add(NotifyRequest(title: "a"), now: t0, delay: 10)
        book.add(NotifyRequest(title: "b"), now: t0, delay: 600)
        #expect(book.popDue(now: t0.addingTimeInterval(9)).isEmpty)
        let due = book.popDue(now: t0.addingTimeInterval(10))
        #expect(due.map(\.request.title) == ["a"])
        #expect(book.entries.count == 1)
        #expect(book.nextFireDate == t0.addingTimeInterval(600))
    }

    @Test("Even when waking late (Mac sleep), all past reminders come out, earliest first")
    func lateWake() {
        var book = SnoozeBook()
        book.add(NotifyRequest(title: "later"), now: t0, delay: 600)
        book.add(NotifyRequest(title: "sooner"), now: t0, delay: 60)
        let due = book.popDue(now: t0.addingTimeInterval(3600))
        #expect(due.map(\.request.title) == ["sooner", "later"])
        #expect(book.entries.isEmpty)
        #expect(book.secondsUntilNext(now: t0) == nil)
    }

    @Test("For the same key only the last reminder remains")
    func sameKeyReplaces() {
        var book = SnoozeBook()
        book.add(NotifyRequest(title: "1", key: "K"), now: t0)
        book.add(NotifyRequest(title: "2", key: "K"), now: t0.addingTimeInterval(30))
        #expect(book.entries.count == 1)
        #expect(book.entries.first?.request.title == "2")
        #expect(book.entries.first?.fireAt == t0.addingTimeInterval(630))
    }
}
