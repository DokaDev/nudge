import AppKit
import NotifierCore
import SwiftUI

/// The button row at the bottom right of a banner: [Close] [Open]. As macOS dialogs do, the default action (Open) is furthest right.
/// The panel does not take focus, so AppKit buttons would be drawn in inactive colours; draw them in SwiftUI
/// and fix controlActiveState to .key to get the active colours (decided 2026-10-06).
struct BannerButtonBar: View {
    var showOpen: Bool
    var onClose: () -> Void
    var onOpen: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            closeButton
            if showOpen { openButton }
        }
        .controlSize(.regular)
        // Glass buttons are drawn larger than their frame, so leave some room above and below.
        .padding(.vertical, 5)
        .environment(\.controlActiveState, .key)
        .environment(\.appearsActive, true)
    }

    @ViewBuilder private var closeButton: some View {
        if #available(macOS 26.0, *) {
            Button(action: onClose) { pill("Close", primary: false) }.buttonStyle(.plain)
        } else {
            Button("Close", action: onClose).buttonStyle(.bordered)
        }
    }

    @ViewBuilder private var openButton: some View {
        if #available(macOS 26.0, *) {
            Button(action: onOpen) {
                Text("Open")
                    .font(.system(size: NSFont.systemFontSize, weight: .semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
            }
            .buttonStyle(AccentCapsuleStyle())
        } else {
            Button("Open", action: onOpen).buttonStyle(.borderedProminent)
        }
    }
}

extension BannerButtonBar {
    /// The system Liquid Glass capsule. The prominent button tints the glass itself with the accent colour.
    /// This is because this menu bar app is never activated, so .glassProminent would be drawn an inactive grey.
    @available(macOS 26.0, *)
    func pill(_ title: String, primary: Bool) -> some View {
        Text(title)
            .font(.system(size: NSFont.systemFontSize, weight: primary ? .semibold : .regular))
            .foregroundStyle(primary ? Color.white : Color.primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .contentShape(Capsule())
            .glassEffect(primary ? .regular.tint(Color(nsColor: .controlAccentColor)).interactive() : .regular.interactive(), in: Capsule())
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

/// The button row on a question card. The default role is a prominent button, destructive is red text.
/// As macOS does, the cancel role goes on the left and the default role furthest right. If they do not fit across, they stack vertically.
/// Disabled for 500ms after first appearing, to prevent accidental presses (the card decides enabled).
struct QuestionButtonBar: View {
    var buttons: [QuestionButton]
    var enabled: Bool
    var onAnswer: (String) -> Void

    /// Drawing order: cancel, normal and destructive (in the order received), default.
    static func displayOrder(_ buttons: [QuestionButton]) -> [QuestionButton] {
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

    var body: some View {
        let ordered = Self.displayOrder(buttons)
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                ForEach(ordered, id: \.id) { button($0) }
            }
            VStack(alignment: .trailing, spacing: 6) {
                ForEach(ordered.reversed(), id: \.id) { button($0) }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .controlSize(.regular)
        .padding(.vertical, 5)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
        .environment(\.controlActiveState, .key)
        .environment(\.appearsActive, true)
    }

    @ViewBuilder private func button(_ button: QuestionButton) -> some View {
        let action = { onAnswer(button.id) }
        switch button.role {
        case .default:
            Button(action: action) {
                Text(button.label)
                    .font(.system(size: NSFont.systemFontSize, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
            }
            .buttonStyle(AccentCapsuleStyle())
            .accessibilityLabel(button.label)
        case .destructive, .cancel, nil:
            Button(action: action) {
                Text(button.label)
                    .font(.system(size: NSFont.systemFontSize, weight: .regular))
                    .foregroundStyle(button.role == .destructive ? Color.red : Color.primary)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .contentShape(Capsule())
                    .glassEffect(.regular.interactive(), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(button.label)
        }
    }
}
