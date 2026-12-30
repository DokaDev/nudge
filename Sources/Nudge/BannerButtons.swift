import AppKit
import NotifierCore
import SwiftUI

/// The buttons of a banner card, whether Close and Open or a question's own, in the order given (default action furthest right).
/// The panel does not take focus, so AppKit buttons would be drawn in inactive colours; draw them in SwiftUI
/// and fix controlActiveState to .key to get the active colours.
/// A question's buttons are disabled for 500ms after first appearing, to prevent accidental presses (the card decides enabled).
struct CardButtonBar: View, Equatable {
    enum Shape: Equatable {
        /// Capsules at the right-hand end.
        case capsules(stacked: Bool)
        /// Cells across the whole width of the card.
        case cells(stacked: Bool)
    }

    var buttons: [QuestionButton]
    var shape: Shape
    var enabled: Bool
    var onPress: (String) -> Void

    nonisolated static func == (a: CardButtonBar, b: CardButtonBar) -> Bool {
        a.buttons == b.buttons && a.shape == b.shape && a.enabled == b.enabled
    }

    static let cellHeight: CGFloat = 37

    /// The height of the cells, with the line above each row.
    static func cellsHeight(count: Int, stacked: Bool) -> CGFloat {
        (cellHeight + 1) * CGFloat(stacked ? count : 1)
    }

    private static let cellPadding: CGFloat = 12
    private static let capsulePadding: CGFloat = 14
    private static let capsuleSpacing: CGFloat = 8

    /// The shape for these buttons in this layout, stacked if they do not fit side by side across width.
    /// Measured here rather than left to ViewThatFits, whose hosting view reports the height of the row even when it draws the stack.
    static func shape(for buttons: [QuestionButton], layout: CardLayout, width: CGFloat) -> Shape {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        let labels = buttons.map { ceil(($0.label as NSString).size(withAttributes: [.font: font]).width) }
        switch layout {
        case .compact:
            let total = labels.reduce(0) { $0 + $1 + capsulePadding * 2 } + capsuleSpacing * CGFloat(max(0, labels.count - 1))
            return .capsules(stacked: total > width)
        case .split:
            // Side by side, all cells are equally wide, so the longest label decides.
            return .cells(stacked: (labels.max() ?? 0) + cellPadding * 2 > width / CGFloat(max(1, labels.count)))
        }
    }

    var body: some View {
        Group {
            switch shape {
            case .capsules(let stacked): capsules(stacked: stacked)
            case .cells(let stacked): cells(stacked: stacked)
            }
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
        .environment(\.controlActiveState, .key)
        .environment(\.appearsActive, true)
    }

    private func capsules(stacked: Bool) -> some View {
        let column = stacked ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 6)) : AnyLayout(HStackLayout(spacing: Self.capsuleSpacing))
        return column {
            // Stacked, a label wider than the card on its own is truncated.
            ForEach(stacked ? buttons.reversed() : buttons, id: \.id) { capsule($0).fixedSize(horizontal: !stacked, vertical: true) }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .controlSize(.regular)
        // Glass buttons are drawn larger than their frame, so leave some room above and below.
        .padding(.vertical, 5)
    }

    private func cells(stacked: Bool) -> some View {
        // Stacked, the default goes on top, as with capsules.
        let ordered = stacked ? buttons.reversed() : buttons
        let row = stacked ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        return VStack(spacing: 0) {
            line.frame(height: 1)
            row {
                ForEach(Array(ordered.enumerated()), id: \.element.id) { index, button in
                    if index > 0 {
                        line.frame(width: stacked ? nil : 1, height: stacked ? 1 : nil)
                    }
                    cell(button)
                }
            }
        }
    }

    private var line: some View { Color(nsColor: .separatorColor) }

    private func cell(_ button: QuestionButton) -> some View {
        Button { onPress(button.id) } label: {
            Text(button.label)
                .font(.system(size: NSFont.systemFontSize, weight: button.role == .default ? .semibold : .regular))
                .lineLimit(1)
                .padding(.horizontal, Self.cellPadding)
        }
        .buttonStyle(CellStyle(role: button.role))
        .accessibilityLabel(button.label)
    }

    @ViewBuilder private func capsule(_ button: QuestionButton) -> some View {
        let label = Text(button.label)
            .font(.system(size: NSFont.systemFontSize, weight: button.role == .default ? .semibold : .regular))
            .lineLimit(1)
            .padding(.horizontal, Self.capsulePadding)
            .padding(.vertical, 6)
        switch button.role {
        case .default:
            Button { onPress(button.id) } label: { label }
                .buttonStyle(AccentCapsuleStyle())
                .accessibilityLabel(button.label)
        case .destructive, .cancel, nil:
            Button { onPress(button.id) } label: {
                label
                    .foregroundStyle(button.role == .destructive ? Color.red : Color.primary)
                    .contentShape(Capsule())
                    .glassEffect(.regular.interactive(), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(button.label)
        }
    }
}

/// A hosting view that passes even the first click straight to the button.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// A capsule filled solid with the system accent colour, like a stock prominent button. It darkens slightly when pressed.
struct AccentCapsuleStyle: ButtonStyle {
    static var accent: Color {
        let ns = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .systemBlue
        return Color(nsColor: ns)
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .background(Capsule().fill(Self.accent))
            .overlay(Capsule().fill(Color.black.opacity(configuration.isPressed ? 0.18 : 0)))
            .contentShape(Capsule())
    }
}

/// A cell that fills its share of the bottom of the card. The card's rounded corners clip it.
private struct CellStyle: ButtonStyle {
    let role: QuestionButtonRole?

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(role == .default ? Color.white : role == .destructive ? Color.red : Color.primary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(role == .default ? AccentCapsuleStyle.accent : Color.primary.opacity(0.08))
            .overlay(Color.black.opacity(configuration.isPressed ? 0.18 : 0))
            .contentShape(Rectangle())
    }
}
