import Foundation

/// Pure logic deciding the saved values of the settings window and the values actually used.
/// Precedence: environment variable (if set) > saved setting > default. When an environment variable is set, the settings window locks that field.

/// Background of banners and toasts. glass is NSGlassEffectView; clear is a clear background drawn by hand so that it looks the same
/// whether or not the window is key (a faint film, border and top light over NSVisualEffectView); blur is NSVisualEffectView(.hudWindow).
public enum BackgroundStyle: String, Sendable, Equatable, CaseIterable {
    case glass, clear, blur

    /// The value of the NUDGE_BACKGROUND environment variable. Case and surrounding spaces are ignored. nil for an unknown value.
    public static func parse(_ raw: String) -> BackgroundStyle? {
        BackgroundStyle(rawValue: raw.trimmingCharacters(in: .whitespaces).lowercased())
    }
}

/// Liquid Glass clarity value. With system, Nudge sets no value and follows the system setting.
public enum GlassTint: Sendable, Equatable {
    case system
    case amount(Double)

    /// The string notation shared by the environment variable and the saved value. "system" or a number from 0 to 1.
    /// nil if empty or unreadable.
    public static func parse(_ raw: String) -> GlassTint? {
        let text = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if text.isEmpty { return nil }
        if text == "system" { return .system }
        guard let value = Double(text), value.isFinite else { return nil }
        return .amount(min(max(value, 0), 1))
    }

    public var storageValue: String {
        switch self {
        case .system: return "system"
        case .amount(let value): return String(min(max(value, 0), 1))
        }
    }

    /// The value to put in the argument domain. Nothing is put in for system.
    public var amount: Double? {
        if case .amount(let value) = self { return value }
        return nil
    }
}

/// Where on screen the banner area is attached (decided 2026-12-23: because another app's notch widget covers the top centre).
/// rawValue is the notation shared by the saved value and the NUDGE_POSITION environment variable.
public enum BannerPosition: String, Sendable, Equatable, CaseIterable {
    case topCentre = "top-center"
    case topRight = "top-right"
    case topLeft = "top-left"

    /// Case and surrounding spaces are ignored. nil for an unknown value.
    public static func parse(_ raw: String) -> BannerPosition? {
        BannerPosition(rawValue: raw.trimmingCharacters(in: .whitespaces).lowercased())
    }
}

/// Setting for the direction of the two-finger swipe that dismisses a banner (decided 2026-12-24). rawValue is the notation shared by the saved value and the NUDGE_SWIPE environment variable.
/// auto depends on the position (right for top centre and top right, left for top left). off disables swipe dismissal.
public enum SwipeDismissal: String, Sendable, Equatable, CaseIterable {
    case auto, right, left, up, off

    /// Case and surrounding spaces are ignored. nil for an unknown value.
    public static func parse(_ raw: String) -> SwipeDismissal? {
        SwipeDismissal(rawValue: raw.trimmingCharacters(in: .whitespaces).lowercased())
    }

    /// The direction to swipe at this position. nil if off (no swipe dismissal).
    public func direction(for position: BannerPosition) -> SwipeDirection? {
        switch self {
        case .auto:
            switch position {
            case .topCentre, .topRight: return .right
            case .topLeft: return .left
            }
        case .right: return .right
        case .left: return .left
        case .up: return .up
        case .off: return nil
        }
    }
}

/// The actual swipe-dismissal direction.
public enum SwipeDirection: String, Sendable, Equatable, CaseIterable {
    case right, left, up

    /// Distance (pt) the fingers moved in this direction in one scroll event (negative if the opposite way).
    /// Measured by the fingers, regardless of the natural scrolling setting (isDirectionInvertedFromDevice).
    /// If the other axis moved more, it is not treated as a swipe and returns nil.
    /// With natural scrolling the content follows the fingers, so fingers to the right give a positive deltaX and fingers upwards a negative deltaY.
    /// With it off, both are the opposite.
    public func fingerTravel(deltaX: Double, deltaY: Double, invertedFromDevice: Bool) -> Double? {
        switch self {
        case .right, .left:
            guard abs(deltaX) >= abs(deltaY) else { return nil }
            let right = invertedFromDevice ? deltaX : -deltaX
            return self == .right ? right : -right
        case .up:
            guard abs(deltaY) >= abs(deltaX) else { return nil }
            return invertedFromDevice ? -deltaY : deltaY
        }
    }
}

/// How a banner card is laid out. rawValue is the notation shared by the saved value and the NUDGE_CARD_LAYOUT environment variable.
/// compact puts the icon on the left and the buttons at the bottom right; split has a sender strip on top and full-width answer cells at the bottom.
public enum CardLayout: String, Sendable, Equatable, CaseIterable {
    case compact, split

    /// Case and surrounding spaces are ignored. nil for an unknown value.
    public static func parse(_ raw: String) -> CardLayout? {
        CardLayout(rawValue: raw.trimmingCharacters(in: .whitespaces).lowercased())
    }
}

/// Values saved in the settings window. nil means never saved.
public struct SavedSettings: Sendable, Equatable {
    public var port: UInt16?
    public var iconStyle: AppConfig.IconStyle?
    public var background: BackgroundStyle?
    public var glassTint: GlassTint?
    public var position: BannerPosition?
    /// Extra distance to lower from the top edge (pt, 0...300). 0 means just the default margin of 24, as now.
    public var topOffset: Int?
    /// Horizontal shift (pt, -300...300). Positive is right, negative is left. The same for every position.
    public var sideOffset: Int?
    public var swipe: SwipeDismissal?
    /// The screen on which banners appear.
    public var display: BannerDisplay?
    /// The screen's name when display is one chosen screen. Stored too so the settings window can show it while disconnected.
    public var displayName: String?
    public var cardLayout: CardLayout?

    public init(port: UInt16? = nil, iconStyle: AppConfig.IconStyle? = nil,
                background: BackgroundStyle? = nil, glassTint: GlassTint? = nil,
                position: BannerPosition? = nil, topOffset: Int? = nil,
                sideOffset: Int? = nil, swipe: SwipeDismissal? = nil,
                display: BannerDisplay? = nil, displayName: String? = nil,
                cardLayout: CardLayout? = nil) {
        self.port = port
        self.iconStyle = iconStyle
        self.background = background
        self.glassTint = glassTint
        self.position = position
        self.topOffset = topOffset
        self.sideOffset = sideOffset
        self.swipe = swipe
        self.display = display
        self.displayName = displayName
        self.cardLayout = cardLayout
    }

    /// UserDefaults keys. Shared by the app's store and the tests.
    public enum Key {
        public static let port = "port"
        public static let iconStyle = "iconStyle"
        public static let background = "background"
        public static let glassTint = "glassTint"
        public static let position = "position"
        public static let topOffset = "topOffset"
        public static let sideOffset = "sideOffset"
        public static let swipe = "swipe"
        public static let display = "display"
        public static let displayName = "displayName"
        public static let cardLayout = "cardLayout"
    }

    /// Reads from the store. Malformed values are treated as not saved.
    public init(lookup: (String) -> Any?) {
        if let raw = lookup(Key.port) as? Int, let port = UInt16(exactly: raw), SettingsResolver.portRange.contains(port) {
            self.port = port
        }
        if let raw = lookup(Key.iconStyle) as? String {
            iconStyle = AppConfig.IconStyle(rawValue: raw)
        }
        if let raw = lookup(Key.background) as? String {
            background = BackgroundStyle(rawValue: raw)
        }
        if let raw = lookup(Key.glassTint) as? String {
            glassTint = GlassTint.parse(raw)
        }
        if let raw = lookup(Key.position) as? String {
            position = BannerPosition(rawValue: raw)
        }
        // Out-of-range values are treated as not saved (the settings window only writes values in range).
        if let raw = lookup(Key.topOffset) as? Int, SettingsResolver.topOffsetRange.contains(raw) {
            topOffset = raw
        }
        if let raw = lookup(Key.sideOffset) as? Int, SettingsResolver.sideOffsetRange.contains(raw) {
            sideOffset = raw
        }
        if let raw = lookup(Key.swipe) as? String {
            swipe = SwipeDismissal(rawValue: raw)
        }
        if let raw = lookup(Key.display) as? String {
            display = BannerDisplay.parse(raw)
        }
        if let raw = lookup(Key.displayName) as? String, !raw.isEmpty {
            displayName = raw
        }
        if let raw = lookup(Key.cardLayout) as? String {
            cardLayout = CardLayout(rawValue: raw)
        }
    }

    /// Values to write to the store. A nil field means delete it.
    public var storage: [String: Any?] {
        [
            Key.port: port.map { Int($0) },
            Key.iconStyle: iconStyle?.rawValue,
            Key.background: background?.rawValue,
            Key.glassTint: glassTint?.storageValue,
            Key.position: position?.rawValue,
            Key.topOffset: topOffset,
            Key.sideOffset: sideOffset,
            Key.swipe: swipe?.rawValue,
            Key.display: display?.storageValue,
            Key.displayName: displayName,
            Key.cardLayout: cardLayout?.rawValue,
        ]
    }
}

/// The value actually used and where it came from.
public struct ResolvedSetting<Value: Sendable & Equatable>: Sendable, Equatable {
    public enum Source: Sendable, Equatable {
        /// Set by the environment variable of this name. Cannot be changed in the settings window.
        case environment(String)
        case saved
        case defaultValue
    }

    public var value: Value
    public var source: Source

    public init(value: Value, source: Source) {
        self.value = value
        self.source = source
    }

    /// The name of the environment variable, if one set it.
    public var environmentKey: String? {
        if case .environment(let key) = source { return key }
        return nil
    }
}

/// All the effective setting values at once.
public struct EffectiveSettings: Sendable, Equatable {
    public var port: ResolvedSetting<UInt16>
    public var iconStyle: ResolvedSetting<AppConfig.IconStyle>
    public var background: ResolvedSetting<BackgroundStyle>
    public var glassTint: ResolvedSetting<GlassTint>
    public var position: ResolvedSetting<BannerPosition>
    public var topOffset: ResolvedSetting<Int>
    public var sideOffset: ResolvedSetting<Int>
    public var swipe: ResolvedSetting<SwipeDismissal>
    public var display: ResolvedSetting<BannerDisplay>
    public var cardLayout: ResolvedSetting<CardLayout>

    /// The direction to swipe at the current position. nil if swipe dismissal is off.
    public var swipeDirection: SwipeDirection? {
        swipe.value.direction(for: position.value)
    }
}

public enum SettingsResolver {
    /// Port range accepted by the settings window. Below 1024 needs administrator rights, so it is not accepted.
    public static let portRange: ClosedRange<UInt16> = 1024...65535

    public static let portEnvironmentKeys = [AppConfig.portEnvironmentKey]
    public static let iconStyleEnvironmentKeys = ["NUDGE_ICON_STYLE"]
    /// If NUDGE_BACKGROUND holds a readable value, it takes precedence over NUDGE_NO_GLASS.
    public static let backgroundStyleEnvironmentKey = AppConfig.backgroundEnvironmentKey
    public static let backgroundEnvironmentKeys = [AppConfig.noGlassEnvironmentKey]
    public static let glassTintEnvironmentKeys = [AppConfig.glassTintEnvironmentKey]
    public static let positionEnvironmentKey = "NUDGE_POSITION"
    public static let topOffsetEnvironmentKey = "NUDGE_TOP_OFFSET"
    /// Range of "Offset from top" (pt).
    public static let topOffsetRange: ClosedRange<Int> = 0...300
    public static let sideOffsetEnvironmentKey = "NUDGE_SIDE_OFFSET"
    /// Range of "Horizontal offset" (pt). Positive is right, negative is left.
    public static let sideOffsetRange: ClosedRange<Int> = -300...300
    public static let swipeEnvironmentKey = "NUDGE_SWIPE"
    public static let displayEnvironmentKey = "NUDGE_DISPLAY"
    public static let cardLayoutEnvironmentKey = "NUDGE_CARD_LAYOUT"

    /// Checks the text in the settings window's port field. nil if out of range or not a number.
    public static func validatedPort(_ text: String) -> UInt16? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let value = Int(trimmed), value >= Int(portRange.lowerBound), value <= Int(portRange.upperBound) else { return nil }
        return UInt16(value)
    }

    /// Name of the first environment variable in the list whose value is not empty.
    static func setKey(_ keys: [String], in environment: [String: String]) -> String? {
        keys.first { !(environment[$0] ?? "").trimmingCharacters(in: .whitespaces).isEmpty }
    }

    public static func port(environment: [String: String], saved: UInt16?) -> ResolvedSetting<UInt16> {
        if let key = setKey(portEnvironmentKeys, in: environment) {
            // The environment value is interpreted by the existing rule (default if invalid).
            return ResolvedSetting(value: AppConfig.port(environment: environment), source: .environment(key))
        }
        if let saved, portRange.contains(saved) {
            return ResolvedSetting(value: saved, source: .saved)
        }
        return ResolvedSetting(value: AppConfig.defaultPort, source: .defaultValue)
    }

    public static func iconStyle(environment: [String: String], saved: AppConfig.IconStyle?) -> ResolvedSetting<AppConfig.IconStyle> {
        if let key = setKey(iconStyleEnvironmentKeys, in: environment) {
            return ResolvedSetting(value: AppConfig.iconStyle(environment: environment), source: .environment(key))
        }
        if let saved { return ResolvedSetting(value: saved, source: .saved) }
        return ResolvedSetting(value: .app, source: .defaultValue)
    }

    /// NUDGE_BACKGROUND (glass, clear, blur) > NUDGE_NO_GLASS > saved value > default glass.
    /// If NUDGE_BACKGROUND is empty or unknown it is treated as absent and the next step applies.
    public static func background(environment: [String: String], saved: BackgroundStyle?) -> ResolvedSetting<BackgroundStyle> {
        if let raw = environment[backgroundStyleEnvironmentKey], let style = BackgroundStyle.parse(raw) {
            return ResolvedSetting(value: style, source: .environment(backgroundStyleEnvironmentKey))
        }
        if let key = setKey(backgroundEnvironmentKeys, in: environment) {
            let blur = AppConfig.glassDisabled(environment: environment)
            return ResolvedSetting(value: blur ? .blur : .glass, source: .environment(key))
        }
        if let saved { return ResolvedSetting(value: saved, source: .saved) }
        return ResolvedSetting(value: .glass, source: .defaultValue)
    }

    /// Returns the NUDGE_BACKGROUND value if set but not glass, clear or blur (for a typo warning). nil if absent, empty or valid.
    public static func ignoredBackgroundValue(environment: [String: String]) -> String? {
        guard let raw = environment[backgroundStyleEnvironmentKey],
              !raw.trimmingCharacters(in: .whitespaces).isEmpty,
              BackgroundStyle.parse(raw) == nil
        else { return nil }
        return raw
    }

    public static func glassTint(environment: [String: String], saved: GlassTint?) -> ResolvedSetting<GlassTint> {
        if let key = setKey(glassTintEnvironmentKeys, in: environment) {
            let value = GlassTint.parse(environment[key] ?? "") ?? .amount(AppConfig.defaultGlassTint)
            return ResolvedSetting(value: value, source: .environment(key))
        }
        if let saved { return ResolvedSetting(value: saved, source: .saved) }
        return ResolvedSetting(value: .amount(AppConfig.defaultGlassTint), source: .defaultValue)
    }

    /// NUDGE_POSITION (top-center, top-right, top-left) > saved value > default top-center.
    /// If empty or unknown it is treated as absent and the next step applies (same rule as NUDGE_BACKGROUND).
    public static func position(environment: [String: String], saved: BannerPosition?) -> ResolvedSetting<BannerPosition> {
        if let raw = environment[positionEnvironmentKey], let position = BannerPosition.parse(raw) {
            return ResolvedSetting(value: position, source: .environment(positionEnvironmentKey))
        }
        if let saved { return ResolvedSetting(value: saved, source: .saved) }
        return ResolvedSetting(value: .topCentre, source: .defaultValue)
    }

    /// Reads the text of NUDGE_TOP_OFFSET. A number is clamped to 0...300 (decimals rounded); nil if not a number.
    public static func parseTopOffset(_ raw: String) -> Int? {
        parseOffset(raw, in: topOffsetRange)
    }

    /// Reads the text of NUDGE_SIDE_OFFSET. A number is clamped to -300...300 (decimals rounded); nil if not a number.
    public static func parseSideOffset(_ raw: String) -> Int? {
        parseOffset(raw, in: sideOffsetRange)
    }

    static func parseOffset(_ raw: String, in range: ClosedRange<Int>) -> Int? {
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, let value = Double(text), !value.isNaN else { return nil }
        // Text such as "inf" or "infinity" is not treated as a number. A number beyond the range of Double (1e400) is read as infinity,
        // so if the text has no i it is treated as a number and clamped to the end of the range (exponent notation contains no i).
        if value.isInfinite, text.contains(where: { $0 == "i" || $0 == "I" }) { return nil }
        // Converting a value beyond the range of Int (1e20 etc.) with Int(_:) would trap, so clamp in Double first.
        let lower = Double(range.lowerBound), upper = Double(range.upperBound)
        return Int(min(max(value.rounded(), lower), upper))
    }

    /// NUDGE_TOP_OFFSET (0...300, clamped if outside) > saved value > default 0.
    /// If not a number or empty it is treated as absent and the next step applies.
    public static func topOffset(environment: [String: String], saved: Int?) -> ResolvedSetting<Int> {
        if let raw = environment[topOffsetEnvironmentKey], let value = parseTopOffset(raw) {
            return ResolvedSetting(value: value, source: .environment(topOffsetEnvironmentKey))
        }
        if let saved, topOffsetRange.contains(saved) { return ResolvedSetting(value: saved, source: .saved) }
        return ResolvedSetting(value: 0, source: .defaultValue)
    }

    /// NUDGE_SIDE_OFFSET (-300...300, clamped if outside) > saved value > default 0.
    /// If not a number or empty it is treated as absent and the next step applies.
    public static func sideOffset(environment: [String: String], saved: Int?) -> ResolvedSetting<Int> {
        if let raw = environment[sideOffsetEnvironmentKey], let value = parseSideOffset(raw) {
            return ResolvedSetting(value: value, source: .environment(sideOffsetEnvironmentKey))
        }
        if let saved, sideOffsetRange.contains(saved) { return ResolvedSetting(value: saved, source: .saved) }
        return ResolvedSetting(value: 0, source: .defaultValue)
    }

    /// NUDGE_SWIPE (auto, right, left, up, off) > saved value > default auto.
    /// If empty or unknown it is treated as absent and the next step applies.
    public static func swipe(environment: [String: String], saved: SwipeDismissal?) -> ResolvedSetting<SwipeDismissal> {
        if let raw = environment[swipeEnvironmentKey], let value = SwipeDismissal.parse(raw) {
            return ResolvedSetting(value: value, source: .environment(swipeEnvironmentKey))
        }
        if let saved { return ResolvedSetting(value: saved, source: .saved) }
        return ResolvedSetting(value: .auto, source: .defaultValue)
    }

    /// NUDGE_DISPLAY (mouse, focused, main, all, screen UUID) > saved value > default mouse.
    /// If empty or unknown it is treated as absent and the next step applies.
    public static func display(environment: [String: String], saved: BannerDisplay?) -> ResolvedSetting<BannerDisplay> {
        if let raw = environment[displayEnvironmentKey], let value = BannerDisplay.parse(raw) {
            return ResolvedSetting(value: value, source: .environment(displayEnvironmentKey))
        }
        if let saved { return ResolvedSetting(value: saved, source: .saved) }
        return ResolvedSetting(value: .followMouse, source: .defaultValue)
    }

    /// NUDGE_CARD_LAYOUT (compact, split) > saved value > default compact.
    /// If empty or unknown it is treated as absent and the next step applies.
    public static func cardLayout(environment: [String: String], saved: CardLayout?) -> ResolvedSetting<CardLayout> {
        if let raw = environment[cardLayoutEnvironmentKey], let value = CardLayout.parse(raw) {
            return ResolvedSetting(value: value, source: .environment(cardLayoutEnvironmentKey))
        }
        if let saved { return ResolvedSetting(value: saved, source: .saved) }
        return ResolvedSetting(value: .compact, source: .defaultValue)
    }

    /// Banner area environment variables (name, value) that have a value but were ignored as unreadable: position, offsets, swipe direction, display, card layout. For the settings window note and the startup log.
    public static func ignoredPositionValues(environment: [String: String]) -> [(key: String, value: String)] {
        var ignored: [(key: String, value: String)] = []
        if let raw = environment[positionEnvironmentKey], !raw.trimmingCharacters(in: .whitespaces).isEmpty,
           BannerPosition.parse(raw) == nil {
            ignored.append((positionEnvironmentKey, raw))
        }
        if let raw = environment[topOffsetEnvironmentKey], !raw.trimmingCharacters(in: .whitespaces).isEmpty,
           parseTopOffset(raw) == nil {
            ignored.append((topOffsetEnvironmentKey, raw))
        }
        if let raw = environment[sideOffsetEnvironmentKey], !raw.trimmingCharacters(in: .whitespaces).isEmpty,
           parseSideOffset(raw) == nil {
            ignored.append((sideOffsetEnvironmentKey, raw))
        }
        if let raw = environment[swipeEnvironmentKey], !raw.trimmingCharacters(in: .whitespaces).isEmpty,
           SwipeDismissal.parse(raw) == nil {
            ignored.append((swipeEnvironmentKey, raw))
        }
        if let raw = environment[displayEnvironmentKey], !raw.trimmingCharacters(in: .whitespaces).isEmpty,
           BannerDisplay.parse(raw) == nil {
            ignored.append((displayEnvironmentKey, raw))
        }
        if let raw = environment[cardLayoutEnvironmentKey], !raw.trimmingCharacters(in: .whitespaces).isEmpty,
           CardLayout.parse(raw) == nil {
            ignored.append((cardLayoutEnvironmentKey, raw))
        }
        return ignored
    }

    public static func resolve(environment: [String: String], saved: SavedSettings) -> EffectiveSettings {
        EffectiveSettings(
            port: port(environment: environment, saved: saved.port),
            iconStyle: iconStyle(environment: environment, saved: saved.iconStyle),
            background: background(environment: environment, saved: saved.background),
            glassTint: glassTint(environment: environment, saved: saved.glassTint),
            position: position(environment: environment, saved: saved.position),
            topOffset: topOffset(environment: environment, saved: saved.topOffset),
            sideOffset: sideOffset(environment: environment, saved: saved.sideOffset),
            swipe: swipe(environment: environment, saved: saved.swipe),
            display: display(environment: environment, saved: saved.display),
            cardLayout: cardLayout(environment: environment, saved: saved.cardLayout)
        )
    }
}
