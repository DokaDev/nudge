import AppKit
import NotifierCore

/// A floating panel that does not steal focus. Floats above all Spaces and full-screen apps.
class FloatingPanel: NSPanel {
    convenience init(size: NSSize) {
        self.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hasShadow = true
        isOpaque = false
        backgroundColor = .clear
        hidesOnDeactivate = false
        isMovable = false
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        becomesKeyOnlyIfNeeded = true
    }

    // It never becomes key, so it does not take keyboard focus from other apps.
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    // Make buttons draw in active colours even when not the key window (focus is still not taken).
    override var isKeyWindow: Bool { true }
    // Lift the screen constraint so it can move over the menu bar when swiped away.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

extension KindAppearance.Tint {
    /// A system colour that changes correctly in both light and dark.
    var colour: NSColor {
        switch self {
        case .orange: return .systemOrange
        case .red: return .systemRed
        case .green: return .systemGreen
        case .blue: return .systemBlue
        }
    }
}

/// Glass (if possible), a clear background or a blurred background. Attaches content to the inner edges.
@MainActor
enum GlassBackground {
    /// Given a tint, the glass is coloured with it. Nobody passes one at present. A strong one paints opaque on macOS 27.
    /// Without a style, follows the settings (NUDGE_BACKGROUND > NUDGE_NO_GLASS > settings window "Background" > default glass).
    /// Newly made backgrounds follow it straight away.
    static func make(cornerRadius: CGFloat, content: NSView, tint: NSColor? = nil, style: BackgroundStyle? = nil) -> NSView {
        content.translatesAutoresizingMaskIntoConstraints = false

        // If the accessibility "Reduce transparency" option is on, draw an opaque card regardless of settings (decided 2026-12-23).
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            logOnChange("Background: opaque (Reduce transparency)")
            return makeOpaque(cornerRadius: cornerRadius, content: content)
        }

        switch style ?? SettingsStore.shared.effective.background.value {
        case .glass:
            if let glass = makeGlass(cornerRadius: cornerRadius, content: content, tint: tint) {
                logOnChange("Background: Liquid Glass (NSGlassEffectView)")
                return glass
            }
            logOnChange("Background: NSVisualEffectView (.hudWindow), system cannot use glass")
            return makeVisualEffect(cornerRadius: cornerRadius, content: content)
        case .clear:
            logOnChange("Background: Clear (NSVisualEffectView .fullScreenUI, light veil)")
            return makeClear(cornerRadius: cornerRadius, content: content)
        case .blur:
            logOnChange("Background: NSVisualEffectView (.hudWindow), glass turned off in settings")
            return makeVisualEffect(cornerRadius: cornerRadius, content: content)
        }
    }

    private static var loggedBackground: String?
    /// Logged only when the background kind changes, not for every notification.
    private static func logOnChange(_ message: String) {
        guard loggedBackground != message else { return }
        loggedBackground = message
        Log.info(message)
    }

    private static func makeGlass(cornerRadius: CGFloat, content: NSView, tint: NSColor?) -> NSView? {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.translatesAutoresizingMaskIntoConstraints = false
            glass.cornerRadius = cornerRadius
            if let tint { glass.tintColor = tint }
            glass.contentView = content
            // Bind directly so the glass view follows the size of contentView.
            // (Made explicit because the documentation does not make it certain that contentView fills automatically.)
            NSLayoutConstraint.activate([
                content.leadingAnchor.constraint(equalTo: glass.leadingAnchor),
                content.trailingAnchor.constraint(equalTo: glass.trailingAnchor),
                content.topAnchor.constraint(equalTo: glass.topAnchor),
                content.bottomAnchor.constraint(equalTo: glass.bottomAnchor),
            ])
            return glass
        }
        return nil
    }

    private static func makeOpaque(cornerRadius: CGFloat, content: NSView) -> NSView {
        let box = OpaqueCardView(cornerRadius: cornerRadius)
        box.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            content.topAnchor.constraint(equalTo: box.topAnchor),
            content.bottomAnchor.constraint(equalTo: box.bottomAnchor),
        ])
        return box
    }

    private static func makeVisualEffect(cornerRadius: CGFloat, content: NSView) -> NSView {
        let effect = makeEffectView(material: .hudWindow, cornerRadius: cornerRadius)
        effect.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            content.topAnchor.constraint(equalTo: effect.topAnchor),
            content.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])
        return effect
    }

    /// Clear: a clear background drawn the same way whether or not the window is key.
    /// Liquid Glass is clear only in the key window, and notification panels never become key, so it is always drawn hazy (measured 2026-12-23).
    /// So instead of NSGlassEffectView, a light veil, border and top light are drawn by hand over a blur fixed to state .active.
    ///
    /// The material is .fullScreenUI. Compared in dark mode on 2026-12-23 over a multicoloured test background,
    /// .fullScreenUI and .popover kept the colours behind best, while .underWindowBackground, .toolTip, .menu,
    /// .titlebar and .sidebar were a murky grey. .fullScreenUI was chosen for its slightly crisper colour.
    /// However, every material has a large blur radius, so text behind does not show through, and it is darker than Liquid Glass in a non-key window.
    private static func makeClear(cornerRadius: CGFloat, content: NSView) -> NSView {
        let effect = makeEffectView(material: .fullScreenUI, cornerRadius: cornerRadius)
        let overlay = ClearOverlayView(cornerRadius: cornerRadius)
        overlay.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(overlay)
        effect.addSubview(content)
        NSLayoutConstraint.activate([
            overlay.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            overlay.topAnchor.constraint(equalTo: effect.topAnchor),
            overlay.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            content.topAnchor.constraint(equalTo: effect.topAnchor),
            content.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])
        return effect
    }

    /// An effect view that blurs what is behind the window. With state .active it does not switch to the inactive look (flat grey) even when the window is not key.
    private static func makeEffectView(material: NSVisualEffectView.Material, cornerRadius: CGFloat) -> NSVisualEffectView {
        let effect = NSVisualEffectView()
        effect.translatesAutoresizingMaskIntoConstraints = false
        effect.material = material
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.maskImage = roundedMask(cornerRadius: cornerRadius)
        return effect
    }

    /// A stretchable rounded corner mask. behindWindow blur is not clipped by layer.cornerRadius, hence this.
    private static func roundedMask(cornerRadius: CGFloat) -> NSImage {
        let edge = cornerRadius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: cornerRadius, left: cornerRadius, bottom: cornerRadius, right: cornerRadius)
        image.resizingMode = .stretch
        return image
    }
}

/// An opaque card for Reduce transparency. Painted in the window background colour to suit light and dark, with a thin border.
final class OpaqueCardView: NSView {
    private let cornerRadius: CGFloat

    init(cornerRadius: CGFloat) {
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        guard let layer else { return }
        layer.cornerRadius = cornerRadius
        layer.cornerCurve = .continuous
        layer.masksToBounds = true
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer.backgroundColor = NSColor.windowBackgroundColor.cgColor
            layer.borderColor = NSColor.separatorColor.cgColor
        }
        layer.borderWidth = 1
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// The Clear background's light veil, 1px border and top light. Does not take the mouse.
/// In dark, a dark veil makes white text readable; in light, a bright veil does so for black text.
final class ClearOverlayView: NSView {
    private let cornerRadius: CGFloat

    init(cornerRadius: CGFloat) {
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let shape = NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius)

        // Light veil
        (dark ? NSColor.black.withAlphaComponent(0.12) : NSColor.white.withAlphaComponent(0.18)).setFill()
        shape.fill()

        // Top light. Coordinates are not flipped, so maxY is the top, and angle 90 paints from bottom to top.
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        let band = NSRect(x: bounds.minX, y: bounds.maxY - bounds.height * 0.4, width: bounds.width, height: bounds.height * 0.4)
        NSGradient(starting: .white.withAlphaComponent(0), ending: .white.withAlphaComponent(dark ? 0.10 : 0.22))?
            .draw(in: band, angle: 90)
        NSGraphicsContext.restoreGraphicsState()

        // 1px border. Inset half a pixel so the line falls inside the corner.
        let pixel = 1 / (window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2)
        let inset = bounds.insetBy(dx: pixel / 2, dy: pixel / 2)
        let border = NSBezierPath(roundedRect: inset, xRadius: cornerRadius - pixel / 2, yRadius: cornerRadius - pixel / 2)
        border.lineWidth = pixel
        NSColor.white.withAlphaComponent(dark ? 0.22 : 0.45).setStroke()
        border.stroke()
    }
}

/// Banner icon. app: service icon with a status badge at the bottom right. symbol: just the status symbol, in colour.
/// The only icon drawn in code is nudge (a white bell on a purple tile). The rest are PNGs from the user icon folder
/// drawn according to the sidecar (UserIconStyle): tile colour and image box size, or filled with no tile.
final class KindIconView: NSView {
    private let style: AppConfig.IconStyle
    private let size: CGFloat
    private let tile = NSView()
    private let glyph = NSImageView()
    private let badge = NSView()
    private let badgeGlyph = NSImageView()
    private var tint: NSColor = .systemBlue
    private var tileGradient = UserIconStyle.Tile.purple.gradient
    private let showsBadge: Bool

    /// showsBadge: false is for showing just the service icon without a status badge, as in the settings window icon list.
    init(size: CGFloat, style: AppConfig.IconStyle, showsBadge: Bool = true) {
        self.size = size
        self.style = style
        self.showsBadge = showsBadge
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        translatesAutoresizingMaskIntoConstraints = false
        for v in [tile, glyph, badge, badgeGlyph] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false }
        glyph.imageScaling = .scaleProportionallyDown
        badgeGlyph.imageScaling = .scaleProportionallyDown
        badgeGlyph.contentTintColor = .white
        addSubview(tile)
        addSubview(glyph)
        addSubview(badge)
        badge.addSubview(badgeGlyph)
        let badgeSize = size * 0.46
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size),
            tile.leadingAnchor.constraint(equalTo: leadingAnchor),
            tile.trailingAnchor.constraint(equalTo: trailingAnchor),
            tile.topAnchor.constraint(equalTo: topAnchor),
            tile.bottomAnchor.constraint(equalTo: bottomAnchor),
            glyph.centerXAnchor.constraint(equalTo: centerXAnchor),
            glyph.centerYAnchor.constraint(equalTo: centerYAnchor),
            badge.widthAnchor.constraint(equalToConstant: badgeSize),
            badge.heightAnchor.constraint(equalToConstant: badgeSize),
            badge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: badgeSize * 0.28),
            badge.bottomAnchor.constraint(equalTo: bottomAnchor, constant: badgeSize * 0.28),
            badgeGlyph.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            badgeGlyph.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
        ])
        tile.wantsLayer = true
        badge.wantsLayer = true
        tile.isHidden = style != .app
        badge.isHidden = style != .app || !showsBadge
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func apply(_ appearance: KindAppearance, icon: NotifyIcon = .nudge) {
        // If not nudge, look it up in IconLibrary. If absent (redrawing a deleted icon from the recent list or Show Again), draw nudge.
        let library = IconLibrary.shared
        if icon.builtIn == nil, let mark = library.image(named: icon.rawValue) {
            apply(appearance, mark: mark, iconStyle: library.style(named: icon.rawValue), name: icon.rawValue)
        } else {
            apply(appearance, mark: nil, iconStyle: nil, name: "Nudge")
        }
    }

    /// Takes the image and style directly. nil mark means nudge. The preview in the settings window's add sheet uses this too.
    func apply(_ appearance: KindAppearance, mark: NSImage?, iconStyle: UserIconStyle?, name: String) {
        tint = appearance.tint.colour
        switch style {
        case .app:
            if let mark = mark?.copy() as? NSImage {
                let iconStyle = iconStyle ?? .default
                tile.isHidden = iconStyle.layout == .fill
                tileGradient = iconStyle.tile.gradient
                // Fit within the image box (tile width x scale) keeping the aspect ratio. A wide image does not spill outside the tile either.
                let box = size * iconStyle.effectiveScale
                let fit = box / max(mark.size.width, mark.size.height, 1)
                mark.size = NSSize(width: mark.size.width * fit, height: mark.size.height * fit)
                glyph.image = mark
                glyph.contentTintColor = nil
            } else {
                tile.isHidden = false
                tileGradient = UserIconStyle.Tile.purple.gradient
                let config = NSImage.SymbolConfiguration(pointSize: size * 0.48, weight: .semibold)
                glyph.image = NSImage(systemSymbolName: "bell.fill", accessibilityDescription: "nudge")?
                    .withSymbolConfiguration(config)
                glyph.contentTintColor = .white
            }
            let small = NSImage.SymbolConfiguration(pointSize: size * 0.22, weight: .bold)
            badgeGlyph.image = NSImage(systemSymbolName: appearance.symbolName, accessibilityDescription: appearance.label)?
                .withSymbolConfiguration(small)
        case .symbol:
            let big = NSImage.SymbolConfiguration(pointSize: size * 0.72, weight: .regular)
                .applying(.init(hierarchicalColor: tint))
            glyph.image = NSImage(systemSymbolName: appearance.symbolName, accessibilityDescription: appearance.label)?
                .withSymbolConfiguration(big)
            glyph.contentTintColor = nil
        }
        setAccessibilityLabel("\(name): \(appearance.label)")
        needsDisplay = true
        tile.needsDisplay = true
        badge.needsDisplay = true
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        guard style == .app, let tileLayer = tile.layer, let badgeLayer = badge.layer else { return }
        tileLayer.cornerRadius = size * 0.225
        tileLayer.cornerCurve = .continuous
        tileLayer.masksToBounds = true
        let gradient: CAGradientLayer
        if let existing = tileLayer.sublayers?.first as? CAGradientLayer {
            gradient = existing
        } else {
            gradient = CAGradientLayer()
            tileLayer.insertSublayer(gradient, at: 0)
        }
        gradient.frame = tile.bounds
        gradient.colors = [tileGradient.top.cgColor, tileGradient.bottom.cgColor]
        badgeLayer.cornerRadius = size * 0.23
        badgeLayer.backgroundColor = tint.cgColor
        badgeLayer.borderWidth = 1.5
        badgeLayer.borderColor = NSColor.windowBackgroundColor.withAlphaComponent(0.9).cgColor
    }

    override func layout() {
        super.layout()
        needsDisplay = true
    }
}

extension UserIconStyle.RGB.Components {
    var cgColor: CGColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: 1).cgColor
    }
}

final class CircleIconView: NSView {
    private let imageView = NSImageView()
    private var tint: NSColor = .systemBlue
    private let diameter: CGFloat

    init(diameter: CGFloat) {
        self.diameter = diameter
        super.init(frame: NSRect(x: 0, y: 0, width: diameter, height: diameter))
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentTintColor = .white
        imageView.imageScaling = .scaleProportionallyDown
        addSubview(imageView)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: diameter),
            heightAnchor.constraint(equalToConstant: diameter),
            imageView.centerXAnchor.constraint(equalTo: centerXAnchor),
            imageView.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func apply(_ appearance: KindAppearance) {
        tint = appearance.tint.colour
        let config = NSImage.SymbolConfiguration(pointSize: diameter * 0.45, weight: .semibold)
        imageView.image = NSImage(systemSymbolName: appearance.symbolName, accessibilityDescription: appearance.label)?
            .withSymbolConfiguration(config)
        needsDisplay = true
    }

    override var wantsUpdateLayer: Bool { true }

    // Inside updateLayer effectiveAppearance is the current appearance, so cgColor resolves correctly for light/dark.
    override func updateLayer() {
        layer?.cornerRadius = diameter / 2
        layer?.backgroundColor = tint.cgColor
    }
}

/// A capsule-shaped button. Drawing is left to the NSButton cell and only the background is painted with a layer.
/// A system button. Glass style on macOS 26 and later, the default push style below that.
final class SystemButton: NSButton {
    var onPress: (() -> Void)?

    init(title: String, prominent: Bool) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        self.title = title
        setButtonType(.momentaryPushIn)
        controlSize = .regular
        font = .systemFont(ofSize: NSFont.systemFontSize(for: .regular))
        if #available(macOS 26.0, *) {
            bezelStyle = .glass
        } else {
            bezelStyle = .push
        }
        if prominent {
            bezelColor = .controlAccentColor
            keyEquivalent = "\r" // Draw as the default action button so the accent colour appears
        }
        target = self
        action = #selector(pressed)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    @objc private func pressed() { onPress?() }
}

/// A close button (ⓧ) that appears on mouse hover, like system notifications.
final class HoverCloseButton: NSButton {
    var onPress: (() -> Void)?

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isBordered = false
        imagePosition = .imageOnly
        image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Close")
        symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 17, weight: .regular)
            .applying(.init(hierarchicalColor: .secondaryLabelColor))
        target = self
        action = #selector(pressed)
        isHidden = true
        setAccessibilityLabel("Close")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    @objc private func pressed() { onPress?() }
}

final class CapsuleButton: NSButton {
    enum Role {
        case primary
        case secondary
    }

    var onPress: (() -> Void)?
    private let role: Role

    init(title: String, role: Role) {
        self.role = role
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isBordered = false
        wantsLayer = true
        setButtonType(.momentaryPushIn)
        target = self
        action = #selector(pressed)
        focusRingType = .none
        setTitleText(title)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func setTitleText(_ text: String) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let colour: NSColor = role == .primary ? .white : .labelColor
        attributedTitle = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: colour,
            .paragraphStyle: paragraph,
        ])
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: ceil(base.width) + 26, height: 26)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        refreshBackground()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshBackground()
    }

    private func refreshBackground() {
        guard let layer else { return }
        layer.cornerRadius = bounds.height / 2
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let fill: NSColor = self.role == .primary ? .controlAccentColor : .quaternaryLabelColor
            layer.backgroundColor = fill.cgColor
        }
    }

    @objc private func pressed() {
        onPress?()
    }
}

/// Label for small markers (×N, N waiting).
@MainActor
enum Labels {
    static func badge() -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        label.textColor = .secondaryLabelColor
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.setContentHuggingPriority(.required, for: .horizontal)
        return label
    }

    static func text(size: CGFloat, weight: NSFont.Weight, colour: NSColor, lines: Int) -> NSTextField {
        let label = lines == 1 ? NSTextField(labelWithString: "") : NSTextField(wrappingLabelWithString: "")
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: size, weight: weight)
        label.textColor = colour
        label.maximumNumberOfLines = lines
        label.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
        label.cell?.truncatesLastVisibleLine = true
        label.isSelectable = false
        return label
    }
}

@MainActor
enum ScreenLocator {
    /// The screen with the mouse.
    static func screenWithMouse() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    static func screen(containing point: NSPoint) -> NSScreen? {
        NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    /// The screen's UUID. The same CGDisplayCreateUUIDFromDisplayID string (upper case) after reconnecting or restarting. nil if unavailable.
    static func displayUUID(of screen: NSScreen) -> String? {
        guard let displayID = displayNumber(of: screen),
              let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue(),
              let text = CFUUIDCreateString(nil, uuid) as String?
        else { return nil }
        return text.uppercased()
    }

    static func displayNumber(of screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { CGDirectDisplayID($0.uint32Value) }
    }

    /// The screens currently connected (NSScreen.screens order, the first being the main screen).
    /// Ids are made with DisplayChooser.screenIDs so that they do not clash between screens (two monitors of the same model giving the same UUID are drawn separately).
    static func descriptors() -> [(descriptor: ScreenDescriptor, screen: NSScreen)] {
        let screens = NSScreen.screens
        let uuids = screens.map(displayUUID(of:))
        let numbers = screens.enumerated().map { index, screen in displayNumber(of: screen) ?? UInt32(index) }
        let ids = DisplayChooser.screenIDs(uuids: uuids, displayNumbers: numbers)
        return screens.indices.map { index in
            (ScreenDescriptor(id: ids[index], name: screens[index].localizedName, frame: screens[index].frame,
                              displayUUID: uuids[index]), screens[index])
        }
    }

    /// The frame of the frontmost normal window (layer 0) of the frontmost app, in AppKit coordinates. nil if not found.
    /// Window frames, owners and layers from CGWindowList are readable without Screen Recording permission (only window names need it).
    static func focusedWindowFrame() -> NSRect? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let primary = NSScreen.screens.first,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]]
        else { return nil }
        // The list is in front-to-back order. The app's first normal window is the frontmost.
        for info in list {
            guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  (info[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let raw = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: raw as CFDictionary),
                  bounds.width > 1, bounds.height > 1
            else { continue }
            return DisplayChooser.appKitRect(fromWindowBounds: bounds, primaryHeight: primary.frame.height)
        }
        return nil
    }
}
