import AppKit
import NotifierCore

/// Queues received notifications in the banner area (BannerBoard) and cursor lane, puts them on screen, and manages the recent list and re-alerts.
/// The system style in styles is sent to macOS Notification Centre (SystemNotifying).
@MainActor
final class NotificationCoordinator {
    private static let doNotDisturbDefaultsKey = "doNotDisturb"
    /// How long after the top area is expanded with "N more" before it collapses again by itself.
    private static let decideExpandDuration: Duration = .seconds(15)
    /// How long an expired question shows "Expired" and a withdrawn one "Answered elsewhere".
    private static let expiredLinger: Duration = .milliseconds(1_500)
    private static let withdrawnLinger: Duration = .milliseconds(1_200)

    /// The cursor lane. Banners have been handled by board since 2026-12-23, and this scheduler serves only the cursor lane.
    private(set) var scheduler = NotificationScheduler()
    /// The banner area (top area and feed pile, Missed). Time is counted with systemUptime, which stops while the Mac sleeps.
    private(set) var board = BannerBoard(now: ProcessInfo.processInfo.systemUptime)
    private(set) var recents = RecentList(capacity: 10)
    private var snoozes = SnoozeBook()
    private var snoozeTask: Task<Void, Never>?

    private let area = BannerAreaController()
    private let cursor = CursorToastController()
    private let presence = PresenceMonitor()
    /// System notifications. UserNotificationCenterNotifier for Nudge.app, a placeholder for the executable without a bundle.
    let system: SystemNotifying
    /// Questions also sent as system notifications. When a question ends, remove it from Notification Centre.
    private var systemQuestionIDs: Set<UUID> = []
    private var announcements = AnnouncementThrottle()
    private var boardTimer: Timer?
    private var decideCollapseTask: Task<Void, Never>?
    /// The task that collapses the expanded feed after the mouse leaves.
    private var feedCollapseTask: Task<Void, Never>?
    private var questionExpiryTimer: Timer?

    /// The question ledger. Shared with the HTTP server (outside the main actor). On state changes, update the card and recent list on the main actor.
    nonisolated let questions = QuestionCentre()

    /// When screen state such as the menu needs redrawing.
    var onStateChange: (() -> Void)?
    /// The port the server is currently listening on. Used for the link in test notifications. AppDelegate changes it when it moves the server.
    var serverPort: UInt16 = AppConfig.defaultPort

    var doNotDisturb: Bool {
        didSet {
            guard oldValue != doNotDisturb else { return }
            // Kept in the settings domain so both ways of running (executable without a bundle, Nudge.app) read the same place (2026-12-28).
            NudgeDefaults.settings().set(doNotDisturb, forKey: Self.doNotDisturbDefaultsKey)
            Log.info("Do Not Disturb: \(doNotDisturb ? "on" : "off")")
            // The "Missed" pill is not shown during Do Not Disturb. It shows again when turned off.
            refreshBoard()
        }
    }

    private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(system: SystemNotifying) {
        self.system = system
        // The value in the old default domain (Nudge) was already moved at launch by NudgeDefaults.migrateLegacyDefaultsIfNeeded.
        doNotDisturb = NudgeDefaults.settings().bool(forKey: Self.doNotDisturbDefaultsKey)

        system.onAnswer = { [weak self] id, buttonID in
            // Buttons in Notification Centre. They answer the ledger by the same path as card buttons. The first answer wins and the later one is ignored.
            guard let self else { return }
            if self.questions.answer(id: id, buttonID: buttonID) == nil {
                Log.info("Ignoring system notification question answer (already ended): \(id)")
            }
        }

        area.onClose = { [weak self] id in
            self?.dismissCard(id, reason: "close")
        }
        area.onOpen = { [weak self] id in
            self?.openCard(id)
        }
        area.onSnooze = { [weak self] id in
            guard let self, let request = self.board.card(id: id)?.item?.request else { return }
            self.snooze(request)
            self.dismissCard(id, reason: "snooze")
        }
        area.onFeedHover = { [weak self] hovering in
            guard let self else { return }
            self.board.setHovering(hovering, now: self.uptime)
            self.scheduleCollapse(hovering: hovering)
            self.refreshBoard()
        }
        area.onToggleFeedExpanded = { [weak self] in
            guard let self else { return }
            self.board.setExpanded(!self.board.expanded, now: self.uptime)
            self.refreshBoard()
        }
        area.onDecideMore = { [weak self] in
            self?.toggleDecideExpanded()
        }
        area.onMissedPill = { [weak self] in
            guard let self else { return }
            let count = self.board.restoreMissed(now: self.uptime)
            Log.info("Showing \(count) missed notifications again")
            self.refreshBoard()
        }
        presence.onChange = { [weak self] present in
            guard let self else { return }
            self.board.setPresence(present, now: self.uptime)
            self.refreshBoard()
        }
        area.onAnswer = { [weak self] id, buttonID in
            guard let self else { return }
            if self.questions.answer(id: id, buttonID: buttonID) == nil {
                Log.info("Ignoring question answer (already ended): \(id)")
            }
        }
        cursor.onFinished = { [weak self] id in
            self?.cursorFinished(id: id)
        }
        questions.setTransitionHandler { [weak self] status in
            Task { @MainActor in self?.questionTransitioned(status) }
        }
    }

    /// The entry point shared by HTTP and the menu's test notification.
    @discardableResult
    func receive(_ request: NotifyRequest) -> ReceiveBatchResult {
        deliver(request, origin: .received)
    }

    /// "Show Again" in the recent notifications menu.
    /// Decided 2026-12-17: put the stored request as it is into the usual queueing path to show it again in the same way.
    /// The recent list is untouched, and since the user chose it directly, Do Not Disturb is bypassed.
    func showAgain(entryID: UUID) {
        guard let entry = recents.entry(id: entryID) else {
            Log.info("Show Again: item not in the recent list")
            return
        }
        Log.info("Show Again: \(entry.title)")
        if entry.isQuestion {
            showQuestionAgain(entry)
            return
        }
        deliver(entry.request, origin: .showAgain)
    }

    /// "Show Again" for a question. A finished question shows only the result, without buttons (no answer is taken again).
    /// A still-open question is already in the top area, so just expand it if collapsed.
    private func showQuestionAgain(_ entry: RecentEntry) {
        let live = questions.status(id: entry.id)?.state == .open
        var sentToSystem = false
        if live, entry.request.resolvedStyles.contains(.system) {
            system.refreshAuthorization()
            if system.authorization.availability == .available {
                // If a still-open question was also sent as a system notification, send it again with the same identifier (so it can be answered even if cleared from Notification Centre).
                deliverToSystem(entry.request.forStyle(.system), id: entry.id, questionID: entry.id, otherStyles: [])
                sentToSystem = true
            }
        }
        if board.card(id: entry.id)?.question?.isLive == true {
            if !board.isExpandedInDecide(id: entry.id) { toggleDecideExpanded() }
            return
        }
        if live {
            // An open question sent only as a system notification is done with the resend above.
            // If a system notification cannot be sent now (permission off), show it as a card so there is still somewhere to answer.
            if !sentToSystem { showFallbackQuestionCard(entry.request, id: entry.id) }
            return
        }
        let outcome = entry.outcome ?? questions.status(id: entry.id)?.outcomeText ?? "Closed"
        board.receiveReadOnlyQuestion(entry.request, outcome: outcome, now: uptime)
        refreshBoard()
    }

    @discardableResult
    private func deliver(_ incoming: NotifyRequest, origin: DeliveryOrigin) -> ReceiveBatchResult {
        // If system cannot be sent (no bundle, permission off), drop system, and if system was the only one, change to banner.
        let adaptation = SystemNotificationRules.adapt(incoming, availability: system.authorization.availability)
        if incoming.resolvedStyles.contains(.system) {
            // Permission can change in System Settings at any time. Reread it so the next request's adapt sees the current value.
            system.refreshAuthorization()
        }
        let request = adaptation.request
        if let warning = adaptation.warning {
            Log.info("Changed the system style: \(warning) (\(request.title))")
        }
        let now = Date()
        let mono = uptime
        let plan = origin.plan(doNotDisturb: doNotDisturb)

        // A question is opened in the ledger first. Over the cap (20 in all, 5 per source), show nothing and return 429.
        var questionID: UUID?
        if let spec = request.question {
            let id = UUID()
            if case .failure(let error) = questions.open(id: id, source: request.source, spec: spec, receivedAt: now) {
                Log.info("Question refused: \(error.message)")
                return .rejected(error)
            }
            questionID = id
            scheduleQuestionExpiry()
        }

        // Questions are shown even during Do Not Disturb (decided 2026-12-23). The cursor toast of the same request is blocked as usual.
        let entry = plan.records
            ? recents.record(request, now: now, suppressed: plan.suppresses && questionID == nil, id: questionID ?? UUID())
            : nil
        // On the unrecorded path there is no item id to return, so use a new id.
        let suppressedID = entry?.id ?? UUID()
        var results: [ReceiveResult] = []

        for style in request.resolvedStyles {
            var styled = request.forStyle(style)
            // A question is shown even during Do Not Disturb if its style takes an answer (banner card, system notification).
            let isQuestionBanner = questionID != nil && (style == .banner || style == .system)
            if questionID != nil && style == .cursor {
                // A question's cursor toast is an ordinary toast that only draws the eye. The answer is taken on the banner card.
                styled.question = nil
                styled.key = nil
            }
            if plan.suppresses && !isQuestionBanner {
                // Do Not Disturb: do not show. Banner action and failure ones are collected in Missed (decided 2026-12-23).
                let placement: BoardPlacement? = style == .banner
                    ? board.recordSuppressed(styled, now: mono, id: suppressedID, receivedAt: now)
                    : nil
                let pending: Int
                switch style {
                case .banner: pending = board.pendingCount
                case .cursor: pending = scheduler.pendingCount(.cursor)
                case .system: pending = 0
                }
                results.append(ReceiveResult(id: suppressedID, disposition: .suppressed, style: style,
                                             count: entry?.count ?? 1, pending: pending, placement: placement))
                continue
            }
            switch style {
            case .cursor:
                let outcome = scheduler.enqueue(styled, now: now)
                let pending = scheduler.pendingCount(.cursor)
                switch outcome {
                case .showNow(let item): cursor.show(item)
                case .mergedIntoCurrent(let item): cursor.update(item)
                case .mergedIntoPending, .queued: break
                }
                results.append(ReceiveResult(outcome: outcome, pending: pending))
            case .banner:
                let receipt = board.receive(styled, now: mono, id: questionID ?? UUID(), receivedAt: now)
                let disposition: ReceiveResult.Disposition
                switch receipt.disposition {
                case .shown: disposition = .shown
                case .queued: disposition = .queued
                case .merged: disposition = .merged
                }
                results.append(ReceiveResult(id: receipt.itemID, disposition: disposition, style: .banner,
                                             count: receipt.count, pending: board.pendingCount,
                                             placement: receipt.placement))
                if receipt.isNewCard, let card = board.card(id: receipt.cardID) {
                    announce(card, now: mono)
                }
            case .system:
                // The same key is sent with the same identifier, so Notification Centre swaps out the previous notification. The count is that of the recent list.
                // As with banners, the response id is the recent list item id (the same id when merged under the same key).
                let itemID = questionID ?? entry?.id ?? UUID()
                deliverToSystem(styled, id: itemID, questionID: questionID,
                                otherStyles: request.resolvedStyles.filter { $0 != .system })
                let count = entry?.count ?? 1
                results.append(ReceiveResult(id: itemID, disposition: count > 1 ? .merged : .shown, style: .system,
                                             count: count, pending: 0, placement: .system))
            }
        }

        if plan.suppresses && questionID == nil {
            Log.info("Not shown because of Do Not Disturb: \(request.title)")
        } else if incoming.resolvedStyles.contains(.system) && system.authorization.availability == .denied {
            // It was already off, so adapt dropped system and we never reach system.deliver. Show the guidance here (once per run).
            system.offerPermissionGuideIfNeeded()
        }
        refreshBoard()
        return ReceiveBatchResult(results: results, usesStyles: request.styles != nil, questionID: questionID,
                                  warning: adaptation.warning)
    }

    /// Sends as a system notification. If it ultimately cannot be sent (permission denied, turned off in System Settings, send error), shows a banner instead.
    /// The HTTP response has already gone, so it cannot be corrected. The aim is to prevent questions with nowhere to answer and notifications seen nowhere.
    private func deliverToSystem(_ styled: NotifyRequest, id: UUID, questionID: UUID?, otherStyles: [DisplayStyle]) {
        if let questionID { systemQuestionIDs.insert(questionID) }
        system.deliver(styled, id: id) { [weak self] in
            self?.systemDeliveryFailed(styled, id: id, questionID: questionID, otherStyles: otherStyles)
        }
    }

    private func systemDeliveryFailed(_ styled: NotifyRequest, id: UUID, questionID: UUID?, otherStyles: [DisplayStyle]) {
        if let questionID { systemQuestionIDs.remove(questionID) }
        let fallback = SystemNotificationRules.needsBannerFallback(
            otherStyles: otherStyles,
            isQuestion: questionID != nil,
            questionOpen: questionID.map { questions.status(id: $0)?.state == .open } ?? false,
            hasLiveCard: questionID.map { board.card(id: $0)?.question?.isLive == true } ?? false
        )
        guard fallback else { return }
        Log.info("Could not send a system notification, showing a banner: \(styled.title)")
        if let questionID {
            showFallbackQuestionCard(styled, id: questionID)
            return
        }
        let banner = styled.forStyle(.banner)
        if doNotDisturb {
            board.recordSuppressed(banner, now: uptime, id: id, receivedAt: Date())
        } else {
            let receipt = board.receive(banner, now: uptime, id: id, receivedAt: Date())
            if receipt.isNewCard, let card = board.card(id: receipt.cardID) { announce(card, now: uptime) }
        }
        refreshBoard()
    }

    /// Shows an open question as a banner card that can be answered (when it could not be asked by system notification).
    private func showFallbackQuestionCard(_ request: NotifyRequest, id: UUID) {
        // Use the time first received (if in the recent list), so the card's expiry display matches the ledger.
        let receivedAt = recents.entry(id: id)?.date ?? Date()
        let receipt = board.receive(request.forStyle(.banner), now: uptime, id: id, receivedAt: receivedAt)
        if receipt.isNewCard, let card = board.card(id: receipt.cardID) { announce(card, now: uptime) }
        refreshBoard()
    }

    func sendTestNotifications() {
        receive(NotifyRequest(
            title: "Nudge · Notification test",
            body: "This is a test banner. Click Open to view this app’s health check.",
            kind: .action,
            url: URL(string: "http://127.0.0.1:\(serverPort)/health"),
            key: "nudge-test-banner",
            source: "test"
        ))
        receive(NotifyRequest(
            title: "Nudge · Cursor notification test",
            kind: .done,
            key: "nudge-test-cursor",
            source: "test"
        ))
    }

    /// The kinds of test button in the settings window (decided 2026-12-24: banner and beside the mouse separately, and banners by kind).
    enum SettingsTest: String, CaseIterable {
        case action, failure, done, info, question, sticky, burst, cursor
    }

    private var settingsTestCount = 0

    /// Settings window test notifications. Sent to our own HTTP server so they follow the real path exactly (questions and groups too).
    /// No key is given, so each press is a new notification, and pressing quickly shows how they stack.
    func sendSettingsTest(_ test: SettingsTest) {
        settingsTestCount += 1
        let n = settingsTestCount
        var bodies: [[String: Any]] = []
        let base: [String: Any] = ["source": "nudge-settings", "icon": "nudge"]
        func card(_ kind: String, _ title: String, _ extra: [String: Any] = [:]) -> [String: Any] {
            var body = base
            body["title"] = "\(title) #\(n)"
            body["kind"] = kind
            body["styles"] = ["banner"]
            body.merge(extra) { $1 }
            return body
        }
        switch test {
        case .action: bodies = [card("action", "Test action", ["body": "Needs your attention"])]
        case .failure: bodies = [card("failure", "Test failure", ["body": "Something failed"])]
        case .done: bodies = [card("done", "Test done", ["body": "Finished"])]
        case .info: bodies = [card("info", "Test info", ["body": "For your information"])]
        case .question:
            var q = base
            q["title"] = "Test question #\(n)"
            q["body"] = "Answer is returned to the sender"
            q["kind"] = "action"
            q["buttons"] = "yesNo"
            q["expiresInMs"] = 120_000
            q["source"] = "nudge-settings-q\(n)"
            bodies = [q]
        case .sticky: bodies = [card("info", "Test sticky", ["body": "Stays until closed", "durationMs": 0])]
        case .burst:
            // Send 6 at once from the same source to see whether they become a group card.
            for i in 1...6 {
                var b = card(i <= 2 ? "failure" : "done", "Test burst \(i)")
                b["source"] = "nudge-settings-burst"
                bodies.append(b)
            }
        case .cursor:
            var c = base
            c["title"] = "Test cursor #\(n)"
            c["kind"] = "done"
            c["styles"] = ["cursor"]
            bodies = [c]
        }
        guard let url = URL(string: "http://127.0.0.1:\(serverPort)/notify") else { return }
        let payloads = bodies.compactMap { try? JSONSerialization.data(withJSONObject: $0) }
        Task.detached {
            for payload in payloads {
                var request = URLRequest(url: url, timeoutInterval: 3)
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = payload
                _ = try? await URLSession.shared.data(for: request)
            }
        }
    }

    /// "Show Test Banner" in the settings window. Briefly shows a real banner and cursor toast to see the inactive glass look.
    func sendSettingsTestBanner() {
        receive(NotifyRequest(
            title: "Nudge settings test",
            body: "This is how notifications look with the current settings.",
            kind: .info,
            key: "nudge-settings-test",
            source: "nudge-settings",
            styles: [.banner, .cursor],
            durationMs: 6_000
        ))
    }

    func snooze(_ request: NotifyRequest) {
        let entry = snoozes.add(request)
        Log.info("Re-alert scheduled: \(request.title) → \(entry.fireAt.formatted(date: .omitted, time: .shortened))")
        scheduleSnoozeTimer()
        onStateChange?()
    }

    var snoozedCount: Int { snoozes.entries.count }

    // MARK: - Internal: banner area

    private func dismissCard(_ id: UUID, reason: String) {
        // An open question closes only by its buttons (no close, swipe or re-alert).
        if board.card(id: id)?.question?.isLive == true { return }
        guard board.dismiss(cardID: id, now: uptime) != nil else { return }
        Log.info("Banner closed: \(id) (\(reason))")
        refreshBoard()
    }

    private func openCard(_ id: UUID) {
        if let question = board.card(id: id)?.question {
            // A question card does not close when pressed. If there is a link, it only opens it.
            if let url = question.item.request.url { NSWorkspace.shared.open(url) }
            return
        }
        guard let url = board.card(id: id)?.item?.request.url else { return }
        NSWorkspace.shared.open(url)
        dismissCard(id, reason: "open")
    }

    private func toggleDecideExpanded() {
        let showAll = !board.decideShowsAll
        board.setDecideShowsAll(showAll, now: uptime)
        decideCollapseTask?.cancel()
        decideCollapseTask = nil
        if showAll {
            decideCollapseTask = Task { [weak self] in
                try? await Task.sleep(for: Self.decideExpandDuration)
                guard !Task.isCancelled, let self else { return }
                self.board.setDecideShowsAll(false, now: self.uptime)
                self.refreshBoard()
            }
        }
        refreshBoard()
    }

    /// Counts time up to now, matches the screen to the snapshot and wakes again at the next change.
    /// An expanded feed collapses 1 second after the mouse leaves (changed 2026-12-23: 3 seconds was too long, hence 1). Cancelled if it returns.
    private func scheduleCollapse(hovering: Bool) {
        feedCollapseTask?.cancel()
        feedCollapseTask = nil
        guard !hovering, board.expanded else { return }
        feedCollapseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, !Task.isCancelled, !self.board.hovering, self.board.expanded else { return }
            self.board.setExpanded(false, now: self.uptime)
            self.refreshBoard()
        }
    }

    private func refreshBoard() {
        let now = uptime
        board.advance(to: now)
        // If removing one by one while expanded leaves a single card, there is nothing to collapse, so collapse automatically (the problem of only "Show less" remaining, 2026-12-23).
        if board.expanded, board.feed.count <= 1 {
            board.setExpanded(false, now: now)
        }
        for event in board.drainEvents() {
            switch event {
            case .left(let id, let reason):
                Log.info("Banner left: \(id) (\(reason.rawValue))")
            case .missed(let id):
                Log.info("Collected as a missed notification: \(id)")
            }
        }
        let snapshot = board.snapshot
        area.render(snapshot, showsMissedPill: snapshot.showsMissedPill && !doNotDisturb)
        presence.setActive(!board.feed.isEmpty || !board.held.isEmpty)
        if let spoken = announcements.flush(now: now) { post(spoken) }
        scheduleBoardTimer(now: now)
        onStateChange?()
    }

    private func scheduleBoardTimer(now: TimeInterval) {
        boardTimer?.invalidate()
        boardTimer = nil
        let deadlines = [board.nextDeadline, announcements.nextFlush].compactMap { $0 }
        guard let deadline = deadlines.min() else { return }
        let timer = Timer(timeInterval: max(0.001, deadline - now), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshBoard() }
        }
        RunLoop.main.add(timer, forMode: .common)
        boardTimer = timer
    }

    // MARK: - Internal: questions

    /// The state of the question ledger changed (answer, expiry, withdrawal). Record the result in the recent list and close the card.
    private func questionTransitioned(_ status: QuestionStatus) {
        if let outcome = status.outcomeText {
            recents.setOutcome(id: status.id, outcome: outcome)
        }
        Log.info("Question \(status.id): \(status.state.rawValue)\(status.answer.map { " (\($0.button))" } ?? "")")
        // Finished questions (wherever answered, expired, withdrawn) are removed from Notification Centre too.
        if status.state != .open, systemQuestionIDs.remove(status.id) != nil {
            system.remove(identifier: SystemNotificationRules.identifier(forID: status.id))
        }
        let now = uptime
        switch status.state {
        case .open:
            break
        case .answered:
            if board.card(id: status.id)?.question != nil {
                board.dismiss(cardID: status.id, now: now)
            }
        case .expired:
            lingerThenClose(status.id, phase: .expired, for: Self.expiredLinger)
        case .withdrawn:
            lingerThenClose(status.id, phase: .withdrawn, for: Self.withdrawnLinger)
        }
        scheduleQuestionExpiry()
        refreshBoard()
    }

    /// Disables the buttons, shows the result text briefly, then closes. A card folded behind "N more" is closed at once.
    private func lingerThenClose(_ id: UUID, phase: QuestionCard.Phase, for linger: Duration) {
        guard board.card(id: id)?.question?.isLive == true else { return }
        guard board.isExpandedInDecide(id: id) else {
            board.dismiss(cardID: id, now: uptime)
            return
        }
        board.setQuestionPhase(id: id, phase, now: uptime)
        Task { [weak self] in
            try? await Task.sleep(for: linger)
            guard let self, self.board.card(id: id)?.question?.phase == phase else { return }
            self.board.dismiss(cardID: id, now: self.uptime)
            self.refreshBoard()
        }
    }

    /// Wakes the ledger for the earliest expiry. Expiry is counted by wall clock (up to 7 days, so it must pass during sleep too).
    private func scheduleQuestionExpiry() {
        questionExpiryTimer?.invalidate()
        questionExpiryTimer = nil
        guard let next = questions.nextExpiry else { return }
        let timer = Timer(timeInterval: max(0.01, next.timeIntervalSinceNow + 0.01), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.questions.expireDue()
                self.scheduleQuestionExpiry()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        questionExpiryTimer = timer
    }

    // MARK: - Internal: accessibility announcements

    /// Announces a new card with VoiceOver. Questions and failure have high priority, one per 2 seconds.
    private func announce(_ card: BoardCard, now: TimeInterval) {
        let isLiveQuestion = card.question?.isLive == true
        let label = isLiveQuestion ? "Question" : KindAppearance.of(card.kind).label
        let announcement = Announcement(text: "\(label): \(card.title)",
                                        highPriority: card.kind == .failure || isLiveQuestion)
        if let spoken = announcements.submit(announcement, now: now) { post(spoken) }
    }

    private func post(_ announcement: Announcement) {
        let priority: NSAccessibilityPriorityLevel = announcement.highPriority ? .high : .medium
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: announcement.text,
            .priority: priority.rawValue,
        ])
    }

    // MARK: - Internal: cursor lane

    private func cursorFinished(id: UUID) {
        if let next = scheduler.finish(.cursor, id: id) {
            cursor.show(next)
        }
        onStateChange?()
    }

    /// Waits on just one task, for the earliest scheduled item.
    private func scheduleSnoozeTimer() {
        snoozeTask?.cancel()
        guard let wait = snoozes.secondsUntilNext() else {
            snoozeTask = nil
            return
        }
        snoozeTask = Task { [weak self] in
            // Based on ContinuousClock, so time while the Mac sleeps is counted too.
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            self?.fireDueSnoozes()
        }
    }

    private func fireDueSnoozes() {
        let due = snoozes.popDue(now: Date())
        for entry in due {
            Log.info("Re-alert: \(entry.request.title)")
            receive(entry.request)
        }
        scheduleSnoozeTimer()
        onStateChange?()
    }
}
