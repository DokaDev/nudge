import Foundation

/// The cases that can be tried from the Appearance tab of the settings window.
/// The requests take the same path as received ones; request.test only marks them, so that they are shown at once and leave nothing behind.
public enum NotificationTest: String, Sendable, CaseIterable, Identifiable {
    case cursorToast, done, failed, group
    case question, choices, stackedButtons
    case system

    /// The sender named on the card.
    public static let source = "Nudge"
    /// A question closes by itself after this long.
    public static let questionExpiresInMs = 30_000

    public var id: Self { self }

    /// Button name. It says what will appear.
    public var title: String {
        switch self {
        case .cursorToast: return "Cursor toast"
        case .done: return "Done"
        case .failed: return "Failed with link"
        case .group: return "Group of four"
        case .question: return "Yes or no question"
        case .choices: return "Question with choices"
        case .stackedButtons: return "Stacked buttons"
        case .system: return "System notification"
        }
    }

    /// Everything sent for this case, in order. One request, except for the group.
    public var requests: [NotifyRequest] {
        switch self {
        case .cursorToast:
            return [request("Tests passed", body: "A sample from Nudge", .done, style: .cursor)]
        case .done:
            return [request("Backup finished", body: "1,204 files were copied to the external drive.", .done)]
        case .failed:
            return [request("Nightly build failed", body: "2 of 212 tests did not pass.", .failure,
                            url: URL(string: "https://example.com"), ref: "#482")]
        case .group:
            let parts: [(String, NotifyKind)] = [("Unit tests passed", .done), ("Documentation built", .done),
                                                 ("Lint found 3 problems", .failure), ("Package uploaded", .done)]
            return parts.enumerated().map { index, part in request(part.0, part.1, part: index + 1) }
        case .question:
            return [request("Send the weekly report now?", body: "A sample question. Either answer just closes it.", .action,
                            buttons: QuestionButtonPreset.yesNo.buttons)]
        case .choices:
            return [request("Which branch should be built?", body: "A sample question. Any answer just closes it.", .action, buttons: [
                QuestionButton(id: "main", label: "main", role: .default),
                QuestionButton(id: "develop", label: "develop"),
                QuestionButton(id: "release", label: "release/2.4"),
            ])]
        case .stackedButtons:
            return [request("6 files could not be uploaded", body: "A sample question. Any answer just closes it.", .action, buttons: [
                QuestionButton(id: "retry", label: "Retry the failed files", role: .default),
                QuestionButton(id: "all", label: "Upload everything again"),
                QuestionButton(id: "skip", label: "Carry on without them", role: .cancel),
            ])]
        case .system:
            return [request("Weekly report is ready", body: "A sample delivered through Notification Centre.", .done, style: .system)]
        }
    }

    /// Each case has its own key and its own group, so different cases are neither merged nor gathered into one card.
    private func request(_ title: String, body: String? = nil, _ kind: NotifyKind, style: DisplayStyle = .banner,
                         url: URL? = nil, ref: String? = nil, buttons: [QuestionButton]? = nil, part: Int? = nil) -> NotifyRequest {
        let name = "nudge-try:" + rawValue
        var request = NotifyRequest(title: title, body: body, kind: kind, style: style, url: url,
                                    key: part.map { "\(name):\($0)" } ?? name, source: Self.source, ref: ref, group: name,
                                    question: buttons.map { QuestionSpec(buttons: $0, expiresInMs: Self.questionExpiresInMs) })
        request.test = self
        return request
    }

    /// The card this case makes, and its time ring, for the preview in the settings window. It comes out of a board of its own,
    /// so it is the card that the banner area would show. nil if the case is not a banner.
    public func previewCard(now: Date, id: UUID) -> (card: BoardCard, ring: BoardTimeRing?)? {
        var board = BannerBoard()
        for (index, request) in requests.enumerated() where request.resolvedStyle == .banner {
            board.receive(request, now: 0, id: index == 0 ? id : UUID(), receivedAt: now)
        }
        let snapshot = board.snapshot
        guard let card = (snapshot.decideVisible + snapshot.feedVisible).first else { return nil }
        return (card, card.question?.timeRing(now: now) ?? snapshot.feedTimeRing)
    }
}

extension NotifyRequest {
    /// Whether this was tried from the settings window as the given case, or as any case if test is nil.
    func isTry(of test: NotificationTest?) -> Bool {
        self.test != nil && (test == nil || self.test == test)
    }
}
