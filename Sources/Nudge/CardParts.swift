import AppKit
import NotifierCore

/// The parts of a banner card that both layouts share: the named values, the time left and the strip of the split layout.

@MainActor
private enum CardText {
    /// A faint word and the value that stands out, on one line.
    static func attributed(_ parts: [(text: String, strong: Bool)], strongColour: NSColor = .labelColor) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let result = NSMutableAttributedString()
        for part in parts {
            result.append(NSAttributedString(string: part.text, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: part.strong ? .semibold : .regular),
                .foregroundColor: part.strong ? strongColour : NSColor.secondaryLabelColor,
                .paragraphStyle: paragraph,
            ]))
        }
        return result
    }
}

/// "From ci   On build-01   Ref #482" on one line. Which value gives way when it is too narrow is decided by CardField.fit.
final class CardFieldsView: NSView {
    static let height: CGFloat = 14
    private static let spacing: CGFloat = 12
    /// A field narrower than this would show little but its name.
    private static let minimumWidth: CGFloat = 44

    private var labels: [(name: CardField.Name, width: CGFloat, view: NSTextField)] = []

    var fields: [CardField] = [] {
        didSet {
            guard fields != oldValue else { return }
            for label in labels { label.view.removeFromSuperview() }
            // One text field per value, so that VoiceOver reads the name and value together.
            labels = fields.map { field in
                let view = Labels.text(size: 11, weight: .regular, colour: .labelColor, lines: 1)
                view.translatesAutoresizingMaskIntoConstraints = true
                view.attributedStringValue = CardText.attributed([(field.name.rawValue + " ", false), (field.value, true)])
                addSubview(view)
                return (field.name, ceil(view.intrinsicContentSize.width), view)
            }
            invalidateIntrinsicContentSize()
            needsLayout = true
        }
    }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.init(1), for: .horizontal)
        setContentCompressionResistancePriority(.init(1), for: .horizontal)
        heightAnchor.constraint(equalToConstant: Self.height).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var intrinsicContentSize: NSSize {
        let total = labels.reduce(0) { $0 + $1.width } + Self.spacing * CGFloat(max(0, labels.count - 1))
        return NSSize(width: total, height: Self.height)
    }

    override func layout() {
        super.layout()
        let widths = CardField.fit(labels.map { ($0.name, Double($0.width)) }, spacing: Double(Self.spacing),
                                   minimum: Double(Self.minimumWidth), available: Double(bounds.width))
        var x: CGFloat = 0
        for (label, width) in zip(labels, widths) {
            label.view.isHidden = width == nil
            guard let width else { continue }
            // The natural width is that of the text alone; the text field itself is a little wider.
            label.view.frame = label.view.frame(forAlignmentRect: NSRect(x: x, y: 0, width: CGFloat(width), height: bounds.height))
            x += CGFloat(width) + Self.spacing
        }
    }
}

/// The time ring with "24h left" beside it, or how a finished question ended in the same place.
final class CardTimeView: NSStackView {
    let ring = TimeRingView()
    private let label = Labels.text(size: 11, weight: .regular, colour: .labelColor, lines: 1)

    /// ringFirst: the ring goes before the text (the strip) rather than at the right-hand end.
    var ringFirst = false {
        didSet {
            guard ringFirst != oldValue else { return }
            removeArrangedSubview(ring)
            insertArrangedSubview(ring, at: ringFirst ? 0 : 1)
        }
    }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        orientation = .horizontal
        alignment = .centerY
        spacing = 5
        detachesHiddenViews = true
        addArrangedSubview(label)
        addArrangedSubview(ring)
        setHuggingPriority(.required, for: .horizontal)
        label.setContentHuggingPriority(.required, for: .horizontal)
        clear()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // On the title row the text shares the title's baseline; the row itself is 14pt high.
    override var firstBaselineOffsetFromTop: CGFloat { 11 }
    override var lastBaselineOffsetFromBottom: CGFloat { 3 }

    func show(_ time: CardTime, urgentColour: NSColor) {
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.attributedStringValue = CardText.attributed([(time.number, true), (" " + CardTime.suffix, false)],
                                                          strongColour: time.isUrgent ? urgentColour : .labelColor)
        isHidden = false
    }

    func show(outcome: String) {
        // An outcome can carry a long button label, so unlike the time it may be truncated.
        label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        label.attributedStringValue = CardText.attributed([(outcome, true)])
        ring.clear()
        isHidden = false
    }

    func clear() {
        ring.clear()
        label.stringValue = ""
        isHidden = true
    }
}

/// The strip across the top of the split layout: a faint fill with a line under it.
final class CardStripView: NSView {
    static let height: CGFloat = 46

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.06).setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }
}
