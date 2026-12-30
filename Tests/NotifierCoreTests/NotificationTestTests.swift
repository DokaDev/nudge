import Foundation
import Testing
@testable import NotifierCore

@Suite("Try it: the cases in the settings window")
struct NotificationTestTests {
    private let banners = NotificationTest.allCases.filter { $0 != .cursorToast && $0 != .system }

    @discardableResult
    private func send(_ test: NotificationTest, to board: inout BannerBoard, now: TimeInterval) -> [BoardReceipt] {
        test.requests.map { board.receive($0, now: now) }
    }

    @Test("Every case names Nudge as the sender, is marked, and stays within what a sender may send")
    func content() {
        for test in NotificationTest.allCases {
            #expect(!test.title.isEmpty)
            for request in test.requests {
                #expect(request.source == "Nudge", "\(test)")
                #expect(request.test == test)
                #expect(!request.title.isEmpty && request.title.count <= NotifyRequest.titleMaxLength)
                #expect(request.body?.isEmpty != true)
                #expect((request.group ?? "").count <= NotifyRequest.groupMaxLength)
                for button in request.question?.buttons ?? [] {
                    #expect(button.label.count <= QuestionButton.labelMaxLength, "\(button.label)")
                }
            }
        }
        #expect(Set(NotificationTest.allCases.map(\.title)).count == NotificationTest.allCases.count)
    }

    @Test("Each case shows what its button says")
    func cases() throws {
        func only(_ test: NotificationTest) throws -> NotifyRequest {
            #expect(test.requests.count == 1)
            return try #require(test.requests.first)
        }
        #expect(try only(.cursorToast).resolvedStyles == [.cursor])
        #expect(try only(.system).resolvedStyles == [.system])
        #expect(try only(.done).kind == .done)
        let failed = try only(.failed)
        #expect(failed.kind == .failure && failed.url != nil)
        #expect(try only(.question).question?.buttons.map(\.label) == ["Yes", "No"])
        #expect(try only(.choices).question?.buttons.count == 3)
        #expect(try only(.stackedButtons).question?.buttons.count == 3)
        #expect(NotificationTest.group.requests.count == 4)
        for test in banners {
            #expect(test.requests.allSatisfy { $0.resolvedStyles == [.banner] }, "\(test)")
        }
    }

    @Test("Questions expire after 30 seconds")
    func expiry() {
        let questions = NotificationTest.allCases.flatMap(\.requests).compactMap(\.question)
        #expect(questions.count == 3)
        #expect(questions.allSatisfy { $0.expiresIn == 30 })
    }

    @Test("Every request has its own key, and every case its own group")
    func keys() {
        let keys = NotificationTest.allCases.flatMap(\.requests).map(\.key)
        #expect(!keys.contains(nil))
        #expect(Set(keys).count == keys.count)
        for test in NotificationTest.allCases {
            #expect(Set(test.requests.map(\.group)).count == 1)
        }
        #expect(Set(NotificationTest.allCases.map { $0.requests.first?.group }).count == NotificationTest.allCases.count)
    }

    @Test("Pressed at the same moment, the cases stay apart, and only the group is gathered into one card")
    func notGroupedTogether() {
        var board = BannerBoard()
        for test in banners { send(test, to: &board, now: 0) }
        #expect((board.decide + board.feed).count == banners.count)
        #expect(Set((board.decide + board.feed).compactMap(\.test)) == Set(banners))
        let groups = board.feed.compactMap(\.group)
        #expect(groups.map(\.title) == ["Nudge: 3 done, 1 failed"])
    }

    @Test("The same case again replaces the earlier card with a new one, not ×N")
    func replaces() {
        for test in banners {
            var board = BannerBoard()
            send(test, to: &board, now: 0)
            let before = (board.decide + board.feed).map(\.id)
            #expect(board.removeTests(test, now: 0.5).map(\.id) == before)
            send(test, to: &board, now: 0.5)
            let after = board.decide + board.feed
            #expect(after.count == 1 && after.first.map { !before.contains($0.id) } == true, "\(test)")
            #expect(after.first?.count == test.requests.count)
        }
    }

    @Test("A tried card goes in front of whatever is waiting, the latest first")
    func inFront() {
        var board = BannerBoard()
        let real = board.receive(NotifyRequest(title: "Real failure", kind: .failure, style: .banner), now: 0)
        for (index, test) in [NotificationTest.failed, .group, .done].enumerated() {
            send(test, to: &board, now: TimeInterval(index + 1))
            #expect(board.snapshot.feedVisible.first?.test == test)
        }
        board.receive(NotifyRequest(title: "Another failure", kind: .failure, style: .banner), now: 5)
        #expect(board.snapshot.feedVisible.first?.test == .done)
        board.removeTests(now: 6)
        #expect(board.feed.first?.id == real.cardID)
        #expect(board.feed.count == 2)
    }

    @Test("Clearing takes away every tried card and nothing else")
    func clear() {
        var board = BannerBoard()
        for test in banners { send(test, to: &board, now: 0) }
        board.receive(NotifyRequest(title: "Real", kind: .done, style: .banner), now: 0)
        board.receive(NotifyRequest(title: "Real sticky", kind: .info, style: .banner, durationMs: 0), now: 0)
        #expect(board.removeTests(now: 1).count == banners.count)
        #expect((board.decide + board.feed).map(\.title) == ["Real sticky", "Real"])
        #expect(board.removeTests(now: 1).isEmpty)
    }

    @Test("A tried failure dropped before it was seen is not collected as missed, unlike a real one")
    func neverMissed() {
        var config = BannerBoard.Config()
        config.feedCap = 1
        var board = BannerBoard(config: config)
        board.receive(NotifyRequest(title: "Real failure", kind: .failure, style: .banner), now: 0)
        for test in [NotificationTest.failed, .group, .done] { send(test, to: &board, now: 0) }
        #expect(board.feed.map(\.test) == [.done])
        #expect(board.missed.map(\.title) == ["Real failure"])
    }

    @Test("Trying is not recorded in the recent list and bypasses Do Not Disturb")
    func origin() {
        #expect(DeliveryOrigin.settingsTest.plan(doNotDisturb: true) == DeliveryPlan(records: false, suppresses: false))
        #expect(DeliveryOrigin.settingsTest.plan(doNotDisturb: false) == DeliveryPlan(records: false, suppresses: false))
    }

    @Test("In a full cursor lane, a tried toast takes the next free slot, and clearing drops it whether waiting or visible")
    func cursorLane() throws {
        let request = try #require(NotificationTest.cursorToast.requests.first)
        var scheduler = NotificationScheduler()
        for index in 0..<(NotificationScheduler.cursorCapacity + 1) {
            _ = scheduler.enqueue(NotifyRequest(title: "\(index)", kind: .done))
        }
        #expect(scheduler.enqueue(request).item.request.test == .cursorToast)
        #expect(scheduler.cursor.pending.first?.request.test == .cursorToast)

        var waiting = scheduler
        #expect(waiting.removeTests(.cursorToast).isEmpty)
        #expect(waiting.cursor.pending.map(\.request.title) == ["4"])

        let first = try #require(scheduler.current(.cursor)?.id)
        let promoted = scheduler.finish(.cursor, id: first)
        #expect(promoted?.request.test == .cursorToast)
        #expect(scheduler.removeTests(.done).isEmpty)
        #expect(scheduler.removeTests() == [promoted?.id])
    }

    @Test("The preview is the card the banner area would show, with its time ring")
    func preview() throws {
        let now = Date(timeIntervalSince1970: 1_000), id = UUID()
        for test in banners {
            var board = BannerBoard()
            send(test, to: &board, now: 0)
            let shown = try #require((board.snapshot.decideVisible + board.snapshot.feedVisible).first)
            let preview = try #require(test.previewCard(now: now, id: id))
            #expect(CardContent(preview.card.content) == CardContent(shown.content), "\(test)")
            let ring = try #require(preview.ring)
            #expect(ring.isRunning && ring.fraction == 1)
            if shown.question != nil { #expect(ring.remaining == 30 && preview.card.id == id) }
        }
        #expect(NotificationTest.cursorToast.previewCard(now: now, id: id) == nil)
        #expect(NotificationTest.system.previewCard(now: now, id: id) == nil)
    }
}
