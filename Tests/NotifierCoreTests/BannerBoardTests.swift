import Foundation
import Testing
@testable import NotifierCore

@Suite("Banner area: top area and feed pile")
struct BannerBoardTests {
    private func request(
        _ title: String,
        kind: NotifyKind = .action,
        key: String? = nil,
        source: String? = nil,
        durationMs: Int? = nil,
        order: NotifyOrder? = nil,
        group: String? = nil,
        host: String? = nil
    ) -> NotifyRequest {
        NotifyRequest(title: title, kind: kind, style: .banner, key: key, source: source,
                      durationMs: durationMs, order: order, group: group, host: host)
    }

    private func titles(_ cards: [BoardCard]) -> [String] { cards.map(\.title) }

    // MARK: - Scenarios

    @Test("One persistent card and three actions: the persistent one goes to the top area, and the actions all show, first come first, as the front card and two strips")
    func stickyPlusThreeActions() {
        var board = BannerBoard()
        let sticky = board.receive(request("Needs checking", durationMs: 0), now: 0)
        #expect(sticky.placement == .decide)
        #expect(sticky.disposition == .shown)
        let r1 = board.receive(request("a1"), now: 0.1)
        let r2 = board.receive(request("a2"), now: 0.2)
        let r3 = board.receive(request("a3"), now: 0.3)
        #expect(r1.disposition == .shown)
        #expect(r2.disposition == .queued)
        #expect(r3.placement == .feed)

        let snap = board.snapshot
        #expect(titles(snap.decideVisible) == ["Needs checking"])
        #expect(titles(snap.feedVisible) == ["a1"])
        #expect(snap.peekCount == 2)
        #expect(snap.moreCount == 0)
        #expect(titles(board.feed) == ["a1", "a2", "a3"])
        // The top area is not pushed out however full the feed gets.
        for i in 0..<10 { board.receive(request("x\(i)"), now: 1 + Double(i)) }
        #expect(titles(board.snapshot.decideVisible) == ["Needs checking"])
        // A persistent card stays as time passes.
        board.advance(to: 10_000)
        #expect(titles(board.decide) == ["Needs checking"])
        #expect(board.feed.isEmpty)
    }

    @Test("The top area shows up to 2 cards and the rest as N more; pressing it expands to show them all")
    func decideCollapse() {
        var board = BannerBoard()
        for i in 1...4 { board.receive(request("s\(i)", durationMs: 0), now: Double(i)) }
        var snap = board.snapshot
        #expect(titles(snap.decideVisible) == ["s1", "s2"])
        #expect(snap.decideHiddenCount == 2)
        board.setDecideShowsAll(true, now: 5)
        snap = board.snapshot
        #expect(snap.decideVisible.count == 4)
        #expect(snap.decideHiddenCount == 0)
    }

    @Test("When CI sends 12 done and failed notifications within 1.2 seconds, they make one group card")
    func ciBurstBecomesOneGroup() {
        var board = BannerBoard()
        var receipts: [BoardReceipt] = []
        for i in 0..<12 {
            let failed = i % 4 == 3
            receipts.append(board.receive(
                request(failed ? "test \(i) failed" : "job \(i) done", kind: failed ? .failure : .done, source: "ci"),
                now: Double(i) * 0.05))
        }
        #expect(board.feed.count == 1)
        guard let group = board.feed.first?.group else { Issue.record("Not a group card"); return }
        #expect(group.title == "ci: 9 done, 3 failed")
        #expect(group.failureTitles == ["test 11 failed", "test 7 failed", "test 3 failed"])
        #expect(group.worstKind == .failure)
        #expect(board.feed[0].duration == 20)
        #expect(group.rows.count == BurstGroup.maxRows)
        #expect(group.rows.first?.request.kind == .failure)
        #expect(receipts[2].placement == .group)
        #expect(receipts[2].isNewCard)
        #expect(receipts[11].placement == .group)
        #expect(receipts[11].disposition == .merged)
        // The first two showed as single cards and then joined the group. They do not count as missed.
        #expect(receipts[0].placement == .feed)
        #expect(board.missed.isEmpty)
    }

    @Test("A group takes more of the same key until 10 seconds after the last one received, and counts afresh after that")
    func groupAbsorbWindow() {
        var board = BannerBoard()
        for i in 0..<3 { board.receive(request("d\(i)", kind: .done, source: "ci"), now: Double(i) * 0.1) }
        #expect(board.feed.count == 1)
        // Keep the pointer over it so that the group remains even when its time is up.
        board.setHovering(true, now: 0.3)
        let late = board.receive(request("d3", kind: .done, source: "ci"), now: 9)
        #expect(late.placement == .group)
        board.setHovering(false, now: 9.1)
        board.setHovering(true, now: 9.2)
        let after = board.receive(request("d4", kind: .done, source: "ci"), now: 25)
        #expect(after.placement == .feed)
        // A different host is a different grouping key.
        #expect(request("x", source: "ci", host: "server-a").groupingKey != request("x", source: "ci").groupingKey)
        // With a group field, group by it regardless of source.
        #expect(request("x", source: "a", group: "example").groupingKey == request("y", source: "b", group: "example").groupingKey)
        // With neither source nor group, do not group.
        #expect(request("x").groupingKey == nil)
    }

    @Test("When durationMs: 0 arrives with the same key as a notification in a group, take it out of the group and move it to the top area as a single card")
    func stickyMergeLeavesGroup() {
        var board = BannerBoard()
        board.receive(request("b1", kind: .failure, key: "build-41", source: "ci"), now: 0)
        board.receive(request("b2", kind: .failure, key: "build-42", source: "ci"), now: 0.1)
        board.receive(request("b3", kind: .done, key: "build-43", source: "ci"), now: 0.2)
        #expect(board.feed.count == 1 && board.feed[0].group?.members.count == 3)
        let r = board.receive(request("b2 again", kind: .failure, key: "build-42", source: "ci", durationMs: 0), now: 1)
        #expect(r.placement == .decide)
        #expect(r.disposition == .merged)
        #expect(r.count == 2)
        #expect(titles(board.decide) == ["b2 again"])
        #expect(board.feed[0].group?.members.map(\.request.title) == ["b1", "b3"])
        board.advance(to: 10_000)
        #expect(titles(board.decide) == ["b2 again"])
    }

    @Test("A new banner whose key is in Missed is taken out of Missed and merged, and restoring does not produce two cards with the same key")
    func mergeFromMissed() {
        var board = BannerBoard()
        board.recordSuppressed(request("ci 1", kind: .failure, key: "ci:main"), now: 0)
        #expect(board.missed.count == 1)
        let r = board.receive(request("ci 2", kind: .failure, key: "ci:main"), now: 1)
        #expect(r.disposition == .merged)
        #expect(r.placement == .feed)
        #expect(r.count == 2)
        #expect(board.missed.isEmpty)
        #expect(titles(board.feed) == ["ci 2"])
        board.restoreMissed(now: 2)
        #expect(board.feed.filter { $0.item?.request.key == "ci:main" }.count == 1)
    }

    @Test("Arrivals spread beyond the 1.2-second window are not grouped")
    func slowArrivalsStaySingle() {
        var board = BannerBoard()
        for i in 0..<3 { board.receive(request("d\(i)", kind: .done, source: "ci"), now: Double(i) * 1.0) }
        #expect(board.feed.count == 3)
        #expect(board.feed.allSatisfy { $0.group == nil })
    }

    @Test("Persistent banners are not grouped")
    func stickyNeverGrouped() {
        var board = BannerBoard()
        for i in 0..<3 { board.receive(request("s\(i)", source: "ci", durationMs: 0), now: Double(i) * 0.1) }
        #expect(board.decide.count == 3)
        #expect(board.feed.isEmpty)
    }

    @Test("By priority, then within the same priority action and failure are fifo, done and info are lifo")
    func fifoVersusLifo() {
        var board = BannerBoard()
        board.receive(request("a1"), now: 0)
        board.receive(request("d1", kind: .done), now: 1)
        board.receive(request("a2"), now: 2)
        board.receive(request("d2", kind: .done), now: 3)
        board.receive(request("i1", kind: .info), now: 4)
        board.receive(request("f1", kind: .failure), now: 5)
        board.receive(request("f2", kind: .failure), now: 6)
        #expect(titles(board.feed) == ["f1", "f2", "a1", "a2", "i1", "d2", "d1"])
    }

    @Test("order changes the order of that notification")
    func orderOverride() {
        var board = BannerBoard()
        board.receive(request("a1"), now: 0)
        board.receive(request("a2"), now: 1)
        board.receive(request("a3 lifo", order: .lifo), now: 2)
        board.receive(request("d1", kind: .done), now: 3)
        board.receive(request("d2", kind: .done), now: 4)
        board.receive(request("d3 fifo", kind: .done, order: .fifo), now: 5)
        #expect(titles(board.feed) == ["a3 lifo", "a1", "a2", "d2", "d1", "d3 fifo"])
    }

    @Test("The same key merges in place and raises ×N")
    func mergeInPlace() {
        var board = BannerBoard()
        board.receive(request("a1"), now: 0)
        board.receive(request("b 1", key: "B"), now: 1)
        board.receive(request("a2"), now: 2)
        let merged = board.receive(request("b 2", key: "B"), now: 3)
        #expect(merged.disposition == .merged)
        #expect(merged.count == 2)
        #expect(titles(board.feed) == ["a1", "b 2", "a2"])
        #expect(board.feed[1].count == 2)
    }

    @Test("Only the front card's time runs; when it ends, the next card's time starts then")
    func frontOnlyTimers() {
        var board = BannerBoard()
        board.receive(request("a1", durationMs: 5_000), now: 0)
        board.receive(request("a2", durationMs: 5_000), now: 0)
        board.advance(to: 4)
        #expect(board.feed[0].remaining == 1)
        #expect(board.feed[1].remaining == 5)
        #expect(board.nextDeadline == 5)
        board.advance(to: 6)
        #expect(titles(board.feed) == ["a2"])
        #expect(board.feed[0].remaining == 4)
        board.advance(to: 10)
        #expect(board.feed.isEmpty)
        #expect(board.nextDeadline == nil)
    }

    @Test("When a higher priority cuts in front, the former front card pauses, keeping its remaining time")
    func preemptedFrontKeepsRemaining() {
        var board = BannerBoard()
        board.receive(request("d1", kind: .done, durationMs: 10_000), now: 0)
        board.receive(request("f1", kind: .failure, durationMs: 4_000), now: 3)
        board.advance(to: 6)
        #expect(titles(board.feed) == ["f1", "d1"])
        #expect(board.feed[0].remaining == 1)
        #expect(board.feed[1].remaining == 7)
        board.advance(to: 7)
        #expect(titles(board.feed) == ["d1"])
        #expect(board.feed[0].remaining == 7)
    }

    @Test("Time stops while you are away, and on return it shows for at least 5 seconds")
    func presencePauseAndMinimum() {
        var board = BannerBoard()
        board.receive(request("a1", durationMs: 10_000), now: 0)
        board.advance(to: 8)
        #expect(board.feed[0].remaining == 2)
        board.setPresence(false, now: 8)
        #expect(board.nextDeadline == nil)
        board.advance(to: 500)
        #expect(board.feed[0].remaining == 2)
        board.setPresence(true, now: 500)
        #expect(board.feed[0].remaining == 5)
        board.advance(to: 504.9)
        #expect(board.feed.count == 1)
        board.advance(to: 505)
        #expect(board.feed.isEmpty)
        // It was shown in full for more than 3 seconds, so it is not missed.
        #expect(board.missed.isEmpty)
    }

    @Test("If more than 5 seconds remain, returning does not shorten it")
    func presenceKeepsLongerRemaining() {
        var board = BannerBoard()
        board.receive(request("a1", durationMs: 30_000), now: 0)
        board.setPresence(false, now: 1)
        board.setPresence(true, now: 100)
        #expect(board.feed[0].remaining == 29)
    }

    @Test("Hovering only pauses the time and does not expand")
    func hoverOnlyPauses() {
        var board = BannerBoard()
        for i in 1...5 { board.receive(request("a\(i)", durationMs: 5_000), now: 0) }
        board.setHovering(true, now: 1)
        let snap = board.snapshot
        #expect(titles(snap.feedVisible) == ["a1"])
        #expect(snap.peekCount == 2)
        #expect(!snap.hovering)
        board.advance(to: 5)
        #expect(board.feed[0].remaining == 4)
    }

    @Test("Pressing +N more stops the time and expands up to 6 cards, and new cards wait as N new")
    func expandFreezes() {
        var board = BannerBoard()
        for i in 1...8 { board.receive(request("a\(i)", durationMs: 5_000), now: 0) }
        board.setExpanded(true, now: 1)
        var snap = board.snapshot
        #expect(titles(snap.feedVisible) == ["a1", "a2", "a3", "a4", "a5", "a6"])
        #expect(snap.peekCount == 0)
        #expect(snap.moreCount == 2)
        // Time stops.
        board.advance(to: 5)
        #expect(board.feed[0].remaining == 4)
        // While frozen, even a higher priority does not change the order.
        let late = board.receive(request("f1", kind: .failure), now: 5)
        #expect(late.disposition == .queued)
        snap = board.snapshot
        #expect(snap.newCount == 1)
        #expect(snap.feedVisible.first?.title == "a1")
        board.setExpanded(false, now: 6)
        #expect(board.held.isEmpty)
        #expect(board.feed.first?.title == "f1")
    }

    @Test("The order freeze lasts at most 10 seconds. After that the waiting cards join")
    func freezeMaxTenSeconds() {
        var board = BannerBoard()
        board.receive(request("a1"), now: 0)
        board.setHovering(true, now: 0)
        board.receive(request("f1", kind: .failure), now: 1)
        #expect(board.held.count == 1)
        #expect(board.nextDeadline == 10)
        board.advance(to: 10)
        #expect(board.held.isEmpty)
        #expect(board.feed.first?.title == "f1")
        // The pointer is still over it, so time remains stopped.
        #expect(board.feed.first?.remaining == 20)
    }

    // MARK: - Missed

    @Test("action and failure cards that overflow before being shown in full for 3 seconds go to Missed; done does not")
    func overflowMissedRules() {
        var config = BannerBoard.Config()
        config.feedCap = 3
        var board = BannerBoard(config: config)
        board.receive(request("front"), now: 0)          // front (stays)
        board.receive(request("old action"), now: 0.1)   // trimmed, missed
        board.receive(request("old done", kind: .done), now: 0.2)
        board.receive(request("new 1"), now: 0.3)        // overflow: old action leaves
        board.receive(request("new 2"), now: 0.4)        // overflow: old done leaves (done is not missed)
        #expect(titles(board.feed) == ["front", "new 1", "new 2"])
        #expect(titles(board.missed) == ["old action"])
    }

    @Test("Time does not run out while you are away, so only overflow makes a card leave without having been seen long enough. A short display time only needs to be seen for that long")
    func shortDurationNotMissedWhenSeen() {
        var board = BannerBoard()
        board.receive(request("quick", durationMs: 1_000), now: 0)
        board.advance(to: 2)
        #expect(board.feed.isEmpty)
        #expect(board.missed.isEmpty)
    }

    @Test("A card closed by a person is not missed")
    func userDismissNotMissed() {
        var board = BannerBoard()
        let r = board.receive(request("a1"), now: 0)
        board.dismiss(cardID: r.cardID, now: 0.5)
        #expect(board.feed.isEmpty)
        #expect(board.missed.isEmpty)
    }

    @Test("action and failure not shown because of Do Not Disturb go to Missed; info does not. The same key is merged")
    func suppressedGoToMissed() {
        var board = BannerBoard()
        #expect(board.recordSuppressed(request("f", kind: .failure, key: "K"), now: 0) == .missed)
        #expect(board.recordSuppressed(request("f again", kind: .failure, key: "K"), now: 1) == .missed)
        #expect(board.recordSuppressed(request("i", kind: .info), now: 2) == nil)
        #expect(board.missed.count == 1)
        #expect(board.missed[0].count == 2)
        #expect(board.snapshot.showsMissedPill)
    }

    @Test("The Missed pill appears only when both areas are empty; pressing it restores the missed cards and empties the list")
    func missedPillAndRestore() {
        var board = BannerBoard()
        board.recordSuppressed(request("f1", kind: .failure), now: 0)
        board.recordSuppressed(request("s1", durationMs: 0), now: 0)
        let visible = board.receive(request("d1", kind: .done), now: 1)
        #expect(!board.snapshot.showsMissedPill)
        board.dismiss(cardID: visible.cardID, now: 2)
        #expect(board.snapshot.showsMissedPill)
        #expect(board.snapshot.missedCount == 2)
        #expect(board.restoreMissed(now: 3) == 2)
        #expect(board.missed.isEmpty)
        #expect(titles(board.feed) == ["f1"])
        #expect(titles(board.decide) == ["s1"])
        #expect(board.feed[0].remaining == 20)
        #expect(!board.snapshot.showsMissedPill)
    }

    @Test("Feed cap of 20: on overflow, leave out the front card, trim the oldest and send it to Missed")
    func feedCapOverflow() {
        var board = BannerBoard()
        for i in 1...22 { board.receive(request("a\(i)"), now: Double(i) * 0.01) }
        #expect(board.feed.count == 20)
        #expect(board.feed.first?.title == "a1")
        #expect(titles(board.missed) == ["a2", "a3"])
        let snap = board.snapshot
        #expect(snap.peekCount == 2)
        #expect(snap.moreCount == 17)
    }

    @Test("Cards that arrive while frozen count towards the cap too")
    func capCountsHeld() {
        var config = BannerBoard.Config()
        config.feedCap = 2
        var board = BannerBoard(config: config)
        board.receive(request("a1"), now: 0)
        board.receive(request("a2"), now: 0.1)
        board.setHovering(true, now: 0.2)
        board.receive(request("a3"), now: 0.3)
        #expect(board.feed.count + board.held.count == 2)
        #expect(titles(board.missed) == ["a2"])
    }

    @Test("pending in the response is the number of cards not shown in full")
    func pendingCount() {
        var board = BannerBoard()
        for i in 1...3 { board.receive(request("s\(i)", durationMs: 0), now: 0) }
        for i in 1...4 { board.receive(request("a\(i)"), now: 0) }
        #expect(board.pendingCount == 1 + 3)
    }
}

@Suite("Banner area layout and announcement throttling")
struct BannerAreaLayoutTests {
    private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)

    @Test("Cards are 360 wide on a narrow screen and 400 otherwise")
    func widthByScreen() {
        #expect(BannerAreaLayout.cardWidth(screenWidth: 1279) == 360)
        #expect(BannerAreaLayout.cardWidth(screenWidth: 1280) == 400)
    }

    @Test("The front of the feed sits below the top area, the strips behind it peek out a little below the card in front, and the pill is at the bottom")
    func stacking() {
        let out = BannerAreaLayout.compute(.init(
            visibleFrame: screen, cardWidth: 400, decideHeights: [80], decideMoreRow: true,
            feedHeights: [100], peekCount: 2, footer: true))
        #expect(out.decide == [CGRect(x: 520, y: 900 - 24 - 80, width: 400, height: 80)])
        let more = try! #require(out.decideMore)
        #expect(more.maxY == out.decide[0].minY - BannerAreaLayout.gap)
        let front = out.feed[0]
        #expect(front.maxY == more.minY - BannerAreaLayout.gap)
        #expect(front.minX == 520)
        #expect(out.peeks.count == 2)
        #expect(out.peeks[0].width == 384)
        #expect(out.peeks[0].minY == front.minY - 7)
        #expect(out.peeks[1].minY == front.minY - 14)
        #expect(out.peeks[0].midX == front.midX)
        let footer = try! #require(out.footer)
        #expect(footer.maxY == front.minY - 14 - BannerAreaLayout.gap)
    }

    @Test("Even with the whole top area expanded, leave room for the feed's front card and collapse the top-area cards that overflow")
    func decideFitsAboveFeed() {
        let heights = Array(repeating: CGFloat(100), count: 20)
        let n = BannerAreaLayout.decideFitCount(visibleFrame: screen, decideHeights: heights,
                                                feedHeights: [100], peekCount: 2, footer: true)
        #expect(n > 0 && n < 20)
        let out = BannerAreaLayout.compute(.init(
            visibleFrame: screen, cardWidth: 400, decideHeights: Array(heights.prefix(n)), decideMoreRow: true,
            feedHeights: [100], peekCount: 2, footer: true))
        #expect(out.feed[0].minY >= screen.minY)
        #expect((out.footer?.minY ?? 0) >= screen.minY)
        // If they all fit, leave them as they are.
        #expect(BannerAreaLayout.decideFitCount(visibleFrame: screen, decideHeights: [80, 80],
                                                feedHeights: [100], peekCount: 0, footer: false) == 2)
        // Even when very cramped, expand at least one.
        #expect(BannerAreaLayout.decideFitCount(visibleFrame: CGRect(x: 0, y: 0, width: 800, height: 100),
                                                decideHeights: [80, 80], feedHeights: [100], peekCount: 0, footer: false) == 1)
    }

    @Test("Top-area cards sit side by side around the centre, wrapping to the next row when they overflow")
    func decideRowCentred() {
        let out = BannerAreaLayout.compute(.init(visibleFrame: screen, cardWidth: 400, decideHeights: [80, 100]))
        #expect(out.decide.count == 2)
        #expect(out.decide[0].maxY == out.decide[1].maxY)
        #expect(out.decide[1].minX == out.decide[0].maxX + BannerAreaLayout.gap)
        #expect(abs((out.decide[0].minX + out.decide[1].maxX) / 2 - screen.midX) <= 1)
        let narrow = CGRect(x: 0, y: 0, width: 600, height: 900)
        let wrapped = BannerAreaLayout.compute(.init(visibleFrame: narrow, cardWidth: 360, decideHeights: [80, 80]))
        #expect(wrapped.decide[1].maxY == wrapped.decide[0].minY - BannerAreaLayout.gap)
    }

    @Test("The first card is where the existing banner sits")
    func matchesLegacyBannerOrigin() {
        let out = BannerAreaLayout.compute(.init(visibleFrame: screen, cardWidth: 400, feedHeights: [90]))
        let legacy = PanelGeometry.bannerOrigin(size: CGSize(width: 400, height: 90), visibleFrame: screen)
        #expect(out.feed[0].origin == legacy)
    }

    @Test("The Missed pill is at the top centre of the banner position")
    func missedPill() {
        let out = BannerAreaLayout.compute(.init(visibleFrame: screen, cardWidth: 400, missedPill: true))
        let pill = try! #require(out.missedPill)
        #expect(pill.midX == 720)
        let expectedTop: CGFloat = 900 - BannerAreaLayout.topMargin
        #expect(pill.maxY == expectedTop)
    }

    /// Every element of the area (top area, N more, feed, strips, pill).
    private func allFrames(_ out: BannerAreaLayout.Output) -> [CGRect] {
        out.decide + out.feed + out.peeks + [out.decideMore, out.footer, out.missedPill].compactMap { $0 }
    }

    @Test("Top right: every element lines up in a column 16pt in from the right edge, and the top area grows inwards (leftwards) from that edge")
    func anchorTopRight() {
        let out = BannerAreaLayout.compute(.init(
            visibleFrame: screen, cardWidth: 400, decideHeights: [80, 100], decideMoreRow: true,
            feedHeights: [100], peekCount: 2, footer: true, anchor: .topRight))
        let edge = screen.maxX - BannerAreaLayout.sideMargin
        #expect(out.decide[0].maxX == edge)
        #expect(out.decide[1].maxX == out.decide[0].minX - BannerAreaLayout.gap)
        #expect(out.decide[0].maxY == out.decide[1].maxY)
        #expect(out.decide[0].maxY == screen.maxY - BannerAreaLayout.topMargin)
        #expect(out.feed[0].maxX == edge)
        #expect(out.feed[0].minX == out.decide[0].minX)
        #expect(out.decideMore?.maxX == edge)
        #expect(out.footer?.maxX == edge)
        #expect(out.peeks[0].midX == out.feed[0].midX)
        for rect in allFrames(out) { #expect(screen.contains(rect)) }

        let missed = BannerAreaLayout.compute(.init(visibleFrame: screen, cardWidth: 400, missedPill: true, anchor: .topRight))
        #expect(missed.missedPill?.maxX == edge)
    }

    @Test("Top left: every element lines up in a column 16pt in from the left edge, and the top area grows rightwards")
    func anchorTopLeft() {
        let origin = CGRect(x: -1440, y: 100, width: 1440, height: 900)  // a second screen placed on the left
        let out = BannerAreaLayout.compute(.init(
            visibleFrame: origin, cardWidth: 400, decideHeights: [80, 100], decideMoreRow: true,
            feedHeights: [100], peekCount: 1, footer: true, missedPill: false, anchor: .topLeft))
        let edge = origin.minX + BannerAreaLayout.sideMargin
        #expect(out.decide[0].minX == edge)
        #expect(out.decide[1].minX == out.decide[0].maxX + BannerAreaLayout.gap)
        #expect(out.feed[0].minX == edge)
        #expect(out.decideMore?.minX == edge)
        #expect(out.footer?.minX == edge)
        #expect(out.decide[0].maxY == origin.maxY - BannerAreaLayout.topMargin)
        for rect in allFrames(out) { #expect(origin.contains(rect)) }
        let missed = BannerAreaLayout.compute(.init(visibleFrame: origin, cardWidth: 400, missedPill: true, anchor: .topLeft))
        #expect(missed.missedPill?.minX == edge)
    }

    @Test("Even when pinned to an edge, overflow wraps to the next row, and the next row starts from the same edge")
    func anchoredDecideWraps() {
        let narrow = CGRect(x: 0, y: 0, width: 900, height: 900)  // two 400 cards (808) fit and three overflow
        for anchor in [BannerPosition.topRight, .topLeft] {
            let out = BannerAreaLayout.compute(.init(visibleFrame: narrow, cardWidth: 400, decideHeights: [80, 80, 80], anchor: anchor))
            #expect(out.decide[0].maxY == out.decide[1].maxY)
            #expect(out.decide[2].maxY == out.decide[0].minY - BannerAreaLayout.gap)
            #expect(out.decide[2].minX == out.decide[0].minX)
            for rect in out.decide { #expect(narrow.contains(rect)) }
        }
    }

    @Test("The top offset is added to the default 24, and the centre stays where it is now")
    func topOffset() {
        let base = BannerAreaLayout.compute(.init(visibleFrame: screen, cardWidth: 400, feedHeights: [90]))
        let moved = BannerAreaLayout.compute(.init(visibleFrame: screen, cardWidth: 400, feedHeights: [90], topOffset: 120))
        #expect(moved.feed[0].maxY == screen.maxY - 24 - 120)
        #expect(moved.feed[0].minX == base.feed[0].minX)
        let pill = BannerAreaLayout.compute(.init(visibleFrame: screen, cardWidth: 400, missedPill: true, topOffset: 300))
        #expect(pill.missedPill?.maxY == screen.maxY - 24 - 300)
        // On a very short screen, use the offset only up to half the screen height.
        let short = CGRect(x: 0, y: 0, width: 1440, height: 400)
        #expect(BannerAreaLayout.topInset(visibleFrame: short, topOffset: 300) == 200)
        #expect(BannerAreaLayout.topInset(visibleFrame: screen, topOffset: 300) == 324)
        #expect(BannerAreaLayout.topInset(visibleFrame: screen, topOffset: -10) == 24)
    }

    @Test("Expand fewer top-area cards by the top offset so that the feed and pill stay on screen (every position)")
    func offsetFitsOnScreen() {
        let heights = Array(repeating: CGFloat(100), count: 20)
        let narrow = CGRect(x: 0, y: 0, width: 500, height: 900)  // one card per row
        let plain = BannerAreaLayout.decideFitCount(visibleFrame: narrow, decideHeights: heights,
                                                    feedHeights: [100], peekCount: 2, footer: true)
        let lowered = BannerAreaLayout.decideFitCount(visibleFrame: narrow, decideHeights: heights,
                                                      feedHeights: [100], peekCount: 2, footer: true, topOffset: 300)
        #expect(lowered < plain)
        for anchor in BannerPosition.allCases {
            for offset: CGFloat in [0, 150, 300] {
                let n = BannerAreaLayout.decideFitCount(visibleFrame: narrow, cardWidth: 400, decideHeights: heights,
                                                        feedHeights: [100], peekCount: 2, footer: true, topOffset: offset)
                let out = BannerAreaLayout.compute(.init(
                    visibleFrame: narrow, cardWidth: 400, decideHeights: Array(heights.prefix(n)), decideMoreRow: true,
                    feedHeights: [100], peekCount: 2, footer: true, anchor: anchor, topOffset: offset))
                for rect in allFrames(out) { #expect(narrow.contains(rect), "\(anchor) \(offset) \(rect)") }
            }
        }
    }

    @Test("Side offset: a positive value moves every element right and a negative one left, together (top centre)")
    func sideOffsetCentre() {
        let input = BannerAreaLayout.Input(visibleFrame: screen, cardWidth: 400, decideHeights: [80, 100], decideMoreRow: true,
                                           feedHeights: [100], peekCount: 2, footer: true)
        let base = BannerAreaLayout.compute(input)
        for offset: CGFloat in [80, -40] {
            var moved = input
            moved.sideOffset = offset
            let out = BannerAreaLayout.compute(moved)
            #expect(allFrames(out) == allFrames(base).map { $0.offsetBy(dx: offset, dy: 0) })
        }
        let pill = BannerAreaLayout.compute(.init(visibleFrame: screen, cardWidth: 400, missedPill: true, sideOffset: -40))
        #expect(pill.missedPill?.midX == 680)
    }

    @Test("Side offset: clamp so nothing leaves the screen in any position, and keep the top-area row and feed column aligned")
    func sideOffsetClamped() {
        let edge = BannerAreaLayout.sideMargin
        // Pushing right from the top right only goes as far as the 16 side margin. Leftwards moves inwards by that amount.
        let right = BannerAreaLayout.compute(.init(visibleFrame: screen, cardWidth: 400, feedHeights: [100], anchor: .topRight, sideOffset: 300))
        #expect(right.feed[0].maxX == screen.maxX)
        let rightIn = BannerAreaLayout.compute(.init(visibleFrame: screen, cardWidth: 400, feedHeights: [100], anchor: .topRight, sideOffset: -80))
        #expect(rightIn.feed[0].maxX == screen.maxX - edge - 80)
        // Top left is the opposite.
        let left = BannerAreaLayout.compute(.init(visibleFrame: screen, cardWidth: 400, feedHeights: [100], anchor: .topLeft, sideOffset: -300))
        #expect(left.feed[0].minX == screen.minX)
        let leftIn = BannerAreaLayout.compute(.init(visibleFrame: screen, cardWidth: 400, feedHeights: [100], anchor: .topLeft, sideOffset: 80))
        #expect(leftIn.feed[0].minX == screen.minX + edge + 80)

        // In every position, at every extreme value and on a screen placed on the left, all elements stay on screen and the shape of the arrangement is unchanged.
        let screens = [screen, CGRect(x: -1440, y: 100, width: 1440, height: 900), CGRect(x: 0, y: 0, width: 900, height: 900)]
        for frame in screens {
            for anchor in BannerPosition.allCases {
                let base = BannerAreaLayout.Input(visibleFrame: frame, cardWidth: 400, decideHeights: [80, 100, 90], decideMoreRow: true,
                                                  feedHeights: [100], peekCount: 2, footer: true, anchor: anchor)
                let plain = allFrames(BannerAreaLayout.compute(base))
                for offset: CGFloat in [-300, -150, 0, 150, 300] {
                    var input = base
                    input.sideOffset = offset
                    let out = BannerAreaLayout.compute(input)
                    let frames = allFrames(out)
                    for rect in frames { #expect(frame.contains(rect), "\(anchor) \(offset) \(rect)") }
                    let dx = frames[0].minX - plain[0].minX
                    #expect(frames == plain.map { $0.offsetBy(dx: dx, dy: 0) })
                    // The direction moved matches the sign of the value (even when clamped, it does not go the other way).
                    #expect(dx * offset >= 0)
                    #expect(abs(dx) <= abs(offset))
                }
                let missed = BannerAreaLayout.compute(.init(visibleFrame: frame, cardWidth: 400, missedPill: true, anchor: anchor, sideOffset: 300))
                #expect(frame.contains(missed.missedPill!))
            }
        }
    }

    @Test("One announcement every 2 seconds; those arriving in between are appended as and N more, with the higher priority put first")
    func announcementThrottle() {
        var throttle = AnnouncementThrottle()
        #expect(throttle.submit(.init(text: "a", highPriority: false), now: 0)?.text == "a")
        #expect(throttle.submit(.init(text: "b", highPriority: false), now: 0.5) == nil)
        #expect(throttle.submit(.init(text: "c failed", highPriority: true), now: 1) == nil)
        #expect(throttle.nextFlush == 2)
        #expect(throttle.flush(now: 1.9) == nil)
        let spoken = throttle.flush(now: 2)
        #expect(spoken == Announcement(text: "c failed, and 1 more notification", highPriority: true))
        #expect(throttle.nextFlush == nil)
    }
}

@Suite("order, group and host request fields and response")
struct BoardRequestFieldTests {
    private func parse(_ json: String) -> Result<NotifyRequest, NotifyValidationError> {
        NotifyRequestParser.parse(Data(json.utf8))
    }

    @Test("Reads order, group and host")
    func parsesFields() throws {
        let r = try parse(#"{"title":"t","order":"LIFO","group":"example","host":"server-a"}"#).get()
        #expect(r.order == .lifo)
        #expect(r.group == "example")
        #expect(r.host == "server-a")
        let plain = try parse(#"{"title":"t","kind":"failure"}"#).get()
        #expect(plain.order == nil)
        #expect(plain.resolvedOrder == .fifo)
        #expect(try parse(#"{"title":"t","kind":"done"}"#).get().resolvedOrder == .lifo)
    }

    @Test("Rejects an invalid order and over-long group or host")
    func rejects() {
        #expect(parse(#"{"title":"t","order":"random"}"#) == .failure(.invalidOrder("random")))
        #expect(parse(#"{"title":"t","order":1}"#) == .failure(.wrongType(field: "order")))
        let long = String(repeating: "x", count: 65)
        #expect(parse("{\"title\":\"t\",\"group\":\"\(long)\"}") == .failure(.groupTooLong(65)))
        #expect(parse("{\"title\":\"t\",\"host\":\"\(long)\"}") == .failure(.hostTooLong(65)))
    }

    @Test("The response gains placement, existing fields are unchanged, and health has capabilities")
    func responseFields() throws {
        let result = ReceiveResult(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, disposition: .shown,
                                   style: .banner, count: 1, pending: 0, placement: .decide)
        let data = try JSONEncoder().encode(result.apiResponse)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["placement"] as? String == "decide")
        #expect(object["status"] as? String == "shown")
        #expect(object["style"] as? String == "banner")
        let withoutPlacement = try JSONEncoder().encode(
            ReceiveResult(id: UUID(), disposition: .suppressed, style: .banner, count: 1, pending: 0).apiResponse)
        let plain = try #require(try JSONSerialization.jsonObject(with: withoutPlacement) as? [String: Any])
        #expect(plain["placement"] == nil)
        let health = try JSONEncoder().encode(APIResponse(ok: true, capabilities: AppConfig.capabilities))
        let healthObject = try #require(try JSONSerialization.jsonObject(with: health) as? [String: Any])
        #expect(healthObject["capabilities"] as? [String] == ["questions", "order", "group", "missed"])
    }
}

@Suite("Banner area: time ring and cards moving to the front")
struct BannerBoardTimeRingTests {
    private func request(_ title: String, kind: NotifyKind = .action, key: String? = nil, durationMs: Int? = nil) -> NotifyRequest {
        NotifyRequest(title: title, kind: kind, style: .banner, key: key, durationMs: durationMs)
    }

    @Test("The front card's ring is remaining time / initial time, and shrinks as time passes")
    func frontBarShrinks() throws {
        var board = BannerBoard()
        let r = board.receive(request("a", kind: .done), now: 0)
        var bar = try #require(board.snapshot.feedTimeRing)
        #expect(bar.cardID == r.cardID)
        #expect(bar.total == 10)
        #expect(bar.fraction == 1)
        #expect(bar.isRunning)
        board.advance(to: 4)
        bar = try #require(board.snapshot.feedTimeRing)
        #expect(abs(bar.remaining - 6) < 1e-9)
        #expect(abs(bar.fraction - 0.6) < 1e-9)
    }

    @Test("Hovering stops the ring where it is and isRunning is false")
    func pausedOnHover() throws {
        var board = BannerBoard()
        board.receive(request("a", kind: .done), now: 0)
        board.setHovering(true, now: 2)
        board.advance(to: 5)
        let bar = try #require(board.snapshot.feedTimeRing)
        #expect(!bar.isRunning)
        #expect(abs(bar.remaining - 8) < 1e-9)
    }

    @Test("Stops when away or expanded, and runs again on return")
    func pausedWhenAwayOrExpanded() throws {
        var board = BannerBoard()
        board.receive(request("a", kind: .done), now: 0)
        board.receive(request("b", kind: .done), now: 0)
        board.setPresence(false, now: 1)
        #expect(board.snapshot.feedTimeRing?.isRunning == false)
        board.setPresence(true, now: 2)
        #expect(board.snapshot.feedTimeRing?.isRunning == true)
        board.setExpanded(true, now: 3)
        #expect(board.snapshot.feedTimeRing?.isRunning == false)
    }

    @Test("Merging with the same key resets the ring to the start")
    func mergeResetsBar() throws {
        var board = BannerBoard()
        board.receive(request("a", kind: .done, key: "k"), now: 0)
        board.advance(to: 7)
        #expect(abs((board.snapshot.feedTimeRing?.fraction ?? 0) - 0.3) < 1e-9)
        board.receive(request("a2", kind: .done, key: "k"), now: 7)
        #expect(board.snapshot.feedTimeRing?.fraction == 1)
    }

    @Test("On return, if the minimum time is longer than the display time, the initial time grows to the remaining time so the ratio does not exceed 1")
    func returnLongerThanDuration() throws {
        var board = BannerBoard()
        board.receive(request("a", kind: .done, durationMs: 3_000), now: 0)
        board.advance(to: 2)
        board.setPresence(false, now: 2)
        board.setPresence(true, now: 10)
        let bar = try #require(board.snapshot.feedTimeRing)
        #expect(bar.remaining == 5)
        #expect(bar.total == 5)
        #expect(bar.fraction == 1)
    }

    @Test("A card without a time (durationMs: 0) has no ring")
    func noBarWithoutTimer() {
        var board = BannerBoard()
        board.receive(request("s", durationMs: 0), now: 0)
        #expect(board.snapshot.feedTimeRing == nil)
    }

    @Test("A question's ring is the ratio of the whole expiry window; a finished question has none")
    func questionBar() throws {
        let start = Date(timeIntervalSince1970: 1_000)
        var board = BannerBoard()
        let spec = QuestionSpec(buttons: QuestionButtonPreset.yesNo.buttons, expiresInMs: 100_000)
        let r = board.receive(NotifyRequest(title: "q", kind: .action, style: .banner, question: spec), now: 0, receivedAt: start)
        let question = try #require(board.card(id: r.cardID)?.question)
        let bar = try #require(question.timeRing(now: start.addingTimeInterval(25)))
        #expect(bar.total == 100)
        #expect(abs(bar.fraction - 0.75) < 1e-9)
        #expect(bar.isRunning)
        board.setQuestionPhase(id: r.cardID, .expired, now: 1)
        #expect(board.card(id: r.cardID)?.question?.timeRing(now: start) == nil)
    }

    @Test("Card ids in the strips come out in order, and when the front one leaves the first strip becomes the front")
    func queuedIDsForPromotion() {
        var board = BannerBoard()
        let a = board.receive(request("a"), now: 0)
        let b = board.receive(request("b"), now: 0.1)
        let c = board.receive(request("c"), now: 0.2)
        let d = board.receive(request("d"), now: 0.3)
        var snap = board.snapshot
        #expect(snap.feedVisible.map(\.id) == [a.cardID])
        #expect(snap.feedQueuedIDs == [b.cardID, c.cardID, d.cardID])
        #expect(snap.peekCount == 2)
        board.dismiss(cardID: a.cardID, now: 1)
        snap = board.snapshot
        #expect(snap.feedVisible.first?.id == b.cardID)
        #expect(snap.feedQueuedIDs == [c.cardID, d.cardID])
        board.setExpanded(true, now: 2)
        #expect(board.snapshot.feedQueuedIDs.isEmpty)
    }
}
