import Foundation

/// One named value on a banner card, such as "From ci". A value without its name would not say what it is.
public struct CardField: Sendable, Equatable {
    /// In the order they are drawn.
    public enum Name: String, Sendable, CaseIterable {
        case from = "From"
        case on = "On"
        case ref = "Ref"
    }

    public let name: Name
    public let value: String

    public init(_ name: Name, _ value: String) {
        self.name = name
        self.value = value
    }

    /// The name and value read out as one element.
    public var text: String { "\(name.rawValue) \(value)" }

    /// The fields that have a value. This Mac (no host, or "local") is not worth naming, so it is left out.
    public static func fields(source: String?, host: String?, ref: String?) -> [CardField] {
        let host = host?.trimmingCharacters(in: .whitespaces).lowercased() == "local" ? nil : host
        let values: [(Name, String?)] = [(.from, source), (.on, host), (.ref, ref)]
        return values.compactMap { name, value in
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
            return CardField(name, value)
        }
    }

    /// Widths for the fields when the row may be too narrow, in the order given. nil means the field is left out.
    /// On gives way first, then Ref: each is truncated down to minimum and left out below that. From stays, truncated as a last resort.
    public static func fit(_ natural: [(name: Name, width: Double)], spacing: Double, minimum: Double,
                           available: Double) -> [Double?] {
        var widths: [Double?] = natural.map(\.width)
        func overflow() -> Double {
            let shown = widths.compactMap { $0 }
            return shown.reduce(0, +) + spacing * Double(max(0, shown.count - 1)) - available
        }
        for name in [Name.on, .ref] {
            let excess = overflow()
            guard excess > 0 else { break }
            guard let index = natural.firstIndex(where: { $0.name == name }) else { continue }
            let shrunk = natural[index].width - excess
            // The only field left is truncated however narrow it gets, as there is nothing else to show.
            widths[index] = shrunk >= minimum || widths.compactMap({ $0 }).count == 1 ? max(0, shrunk) : nil
        }
        let excess = overflow()
        if excess > 0, let index = natural.firstIndex(where: { $0.name == .from }) {
            widths[index] = max(0, natural[index].width - excess)
        }
        return widths
    }
}

/// The time left as written beside the ring: "24h left", "1h 1m left", "0:08 left".
public struct CardTime: Sendable, Equatable {
    /// The part that stands out.
    public let number: String
    /// The last 10 seconds, drawn in the kind's colour.
    public let isUrgent: Bool
    /// Seconds until this has to be written again, if time is running. nil once nothing is left.
    public let changesIn: TimeInterval?

    public static let suffix = "left"
    public var text: String { "\(number) \(Self.suffix)" }
    /// What VoiceOver reads, as "9h 59m" would come out as letters.
    public let spoken: String

    public init(remaining: TimeInterval) {
        number = BoardTimeRing.label(remaining: remaining)
        spoken = "\(BoardTimeRing.spokenLabel(remaining: remaining)) \(Self.suffix)"
        // The same allowance as in the number, so that "0:10" and its colour arrive together.
        isUrgent = remaining <= 10.001
        changesIn = BoardTimeRing.labelChange(remaining: remaining)
    }
}

/// Everything a banner card says, independent of how it is laid out. Both card layouts draw from this.
/// The time left is not included because it changes by itself (CardTime).
public struct CardContent: Sendable, Equatable {
    public enum Actions: Sendable, Equatable {
        /// Close, plus Open if there is a link.
        case dismiss
        /// The question's own buttons.
        case answer
    }

    /// Button ids used when actions is dismiss.
    public static let closeID = "close"
    public static let openID = "open"

    public var kind: NotifyKind
    public var icon: NotifyIcon
    public var title: String
    /// How many were merged under the same key. nil if just one.
    public var count: Int?
    public var body: String?
    /// The rows of a group card.
    public var lines: [String] = []
    public var fields: [CardField]
    /// How a finished question ended. Shown where the time left was.
    public var outcome: String?
    public var link: URL?
    public var actions: Actions
    /// In drawing order, from the left.
    public var buttons: [QuestionButton]
    public var toolTip: String?
    public var accessibilityLabel: String

    /// expanded only matters to a group card.
    public init(_ content: BoardCard.Content, expanded: Bool = false) {
        switch content {
        case .single(let item): self.init(item: item)
        case .group(let group): self.init(group: group, expanded: expanded)
        case .question(let question): self.init(question: question)
        }
    }

    private init(item: NotificationItem) {
        let request = item.request
        kind = request.kind
        icon = request.icon
        title = request.title
        count = item.count > 1 ? item.count : nil
        body = request.body
        fields = CardField.fields(source: request.source, host: request.host, ref: request.ref)
        link = request.url
        actions = .dismiss
        buttons = Self.dismissButtons(link: request.url)
        toolTip = request.url?.absoluteString
        accessibilityLabel = "\(KindAppearance.of(request.kind).label): \(request.title)"
    }

    private init(question: QuestionCard) {
        self.init(item: question.item)
        count = nil
        outcome = question.outcome
        if case .readOnly = question.phase {} else {
            actions = .answer
            buttons = QuestionButton.displayOrder(question.spec.buttons)
        }
        accessibilityLabel = "Question: \(title)"
    }

    private init(group: BurstGroup, expanded: Bool) {
        kind = group.worstKind
        icon = group.members.last?.request.icon ?? .nudge
        title = group.title
        if expanded {
            lines = group.rows.map { item in
                "\(Self.mark(item.request.kind)) \(item.request.title)\(item.count > 1 ? " ×\(item.count)" : "")"
            }
        } else {
            lines = group.failureTitles.map { "\(Self.mark(.failure)) \($0)" }
        }
        // A sender given a group name may differ between members. Name only what is true of all of them.
        let requests = group.members.map(\.request)
        func shared(_ value: (NotifyRequest) -> String?) -> String? {
            guard let first = requests.first.flatMap(value), requests.allSatisfy({ value($0) == first }) else { return nil }
            return first
        }
        fields = CardField.fields(source: shared(\.source), host: shared(\.host), ref: nil)
        actions = .dismiss
        buttons = Self.dismissButtons(link: nil)
        toolTip = expanded ? nil : "Click to show the list"
        accessibilityLabel = "\(KindAppearance.of(group.worstKind).label): \(group.title)"
    }

    private static func dismissButtons(link: URL?) -> [QuestionButton] {
        let close = QuestionButton(id: closeID, label: "Close", role: .cancel)
        return link == nil ? [close] : [close, QuestionButton(id: openID, label: "Open", role: .default)]
    }

    private static func mark(_ kind: NotifyKind) -> String {
        switch kind {
        case .failure: return "✕"
        case .action: return "!"
        case .done: return "✓"
        case .info: return "i"
        }
    }
}

extension QuestionButton {
    /// As macOS does, cancel goes on the left and the default furthest right. The rest keep the order received.
    public static func displayOrder(_ buttons: [QuestionButton]) -> [QuestionButton] {
        let rank: (QuestionButton) -> Int = { button in
            switch button.role {
            case .cancel: return 0
            case .default: return 2
            case .destructive, nil: return 1
            }
        }
        return buttons.enumerated().sorted { a, b in
            let ra = rank(a.element), rb = rank(b.element)
            return ra != rb ? ra < rb : a.offset < b.offset
        }.map(\.element)
    }
}
