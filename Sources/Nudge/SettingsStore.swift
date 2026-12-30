import Foundation
import Observation
import NotifierCore

/// Values saved in the settings window. Kept in the UserDefaults domain uk.dokalab.nudge
/// (~/Library/Preferences/uk.dokalab.nudge.plist).
/// The executable without a bundle opens a suite with a fixed name, since UserDefaults.standard uses the executable name (Nudge.plist),
/// while Nudge.app uses standard, since its bundle id is that same name (NudgeDefaults.settings).
@MainActor
@Observable
final class SettingsStore {
    static let suiteName = "uk.dokalab.nudge"
    static let shared = SettingsStore()
    /// The banner area placement (Position, Offset from top, Horizontal offset) changed. Used to move visible cards to the new spot at once.
    static let areaPositionDidChange = Notification.Name("NudgeAreaPositionDidChange")
    /// The display for banners (Display) changed. Used to move visible cards to the new screen at once, or show them on every screen.
    static let areaDisplayDidChange = Notification.Name("NudgeAreaDisplayDidChange")

    /// The card layout changed. Used to redraw visible cards at once.
    static let cardLayoutDidChange = Notification.Name("NudgeCardLayoutDidChange")

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored let environment: [String: String]
    private(set) var saved: SavedSettings

    /// The glass clarity value put into the argument domain at launch. nil if none was put there (system value or launch argument).
    /// AppKit reads this value only once at launch, so a changed value only shows after relaunching (confirmed with a test tool, 2026-12-23).
    @ObservationIgnored private(set) var launchedGlassTint: GlassTint?
    /// The value received from the launch argument `-NSGlassTintAmount`. If present, it beats the saved value and the same argument is attached on relaunch,
    /// so the settings window locks the glass clarity field, as it does for an env var.
    @ObservationIgnored private(set) var glassTintLaunchArgument: String?

    init(defaults: UserDefaults = NudgeDefaults.settings(),
         environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.defaults = defaults
        self.environment = environment
        self.saved = SavedSettings(lookup: { defaults.object(forKey: $0) })
    }

    var effective: EffectiveSettings {
        SettingsResolver.resolve(environment: environment, saved: saved)
    }

    func setIconStyle(_ style: AppConfig.IconStyle) {
        update { $0.iconStyle = style }
    }

    func setBackground(_ background: BackgroundStyle) {
        update { $0.background = background }
    }

    func setGlassTint(_ tint: GlassTint) {
        update { $0.glassTint = tint }
    }

    func setPosition(_ position: BannerPosition) {
        update { $0.position = position }
    }

    /// Clamps values outside 0...300 into that range.
    func setTopOffset(_ offset: Int) {
        let range = SettingsResolver.topOffsetRange
        update { $0.topOffset = min(max(offset, range.lowerBound), range.upperBound) }
    }

    /// Clamps values outside -300...300 into that range.
    func setSideOffset(_ offset: Int) {
        let range = SettingsResolver.sideOffsetRange
        update { $0.sideOffset = min(max(offset, range.lowerBound), range.upperBound) }
    }

    /// Swipe-to-dismiss direction. Cards read this value each time a swipe starts, so it applies immediately.
    func setSwipe(_ swipe: SwipeDismissal) {
        update { $0.swipe = swipe }
    }

    /// The display for banners. For a single chosen screen, its name is stored too (to show in the settings window when it is disconnected).
    func setDisplay(_ display: BannerDisplay, name: String?) {
        update {
            $0.display = display
            $0.displayName = display.specificID == nil ? nil : name
        }
    }

    func setCardLayout(_ layout: CardLayout) {
        update { $0.cardLayout = layout }
    }

    /// Call only after the server has moved to the new port.
    func setPort(_ port: UInt16) {
        update { $0.port = port }
    }

    /// Whether the saved glass clarity differs from the value put in at launch, so a relaunch is needed.
    var glassTintNeedsRelaunch: Bool {
        guard glassTintLaunchArgument == nil else { return false }
        return effective.glassTint.value != (launchedGlassTint ?? .system)
    }

    /// Call before NSApplication is created. Puts the glass clarity value into this app's argument domain.
    /// The same as the launch argument `-NSGlassTintAmount 0`. If already given as a launch argument, keep that value.
    func applyGlassTintBeforeLaunch() {
        let standard = UserDefaults.standard
        var arguments = standard.volatileDomain(forName: UserDefaults.argumentDomain)
        if let given = arguments["NSGlassTintAmount"] {
            // The launch argument wins. The settings window locks this field and shows that the launch argument set it.
            Log.info("Glass clarity: using launch argument value \(given)")
            glassTintLaunchArgument = "\(given)"
            launchedGlassTint = (given as? NSNumber).map { .amount($0.doubleValue) }
                ?? (given as? String).flatMap(GlassTint.parse)
            return
        }
        let tint = effective.glassTint.value
        launchedGlassTint = tint
        guard let amount = tint.amount else { return }
        arguments["NSGlassTintAmount"] = amount
        standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
    }

    private func update(_ change: (inout SavedSettings) -> Void) {
        var next = saved
        change(&next)
        guard next != saved else { return }
        let before = effective
        saved = next
        for (key, value) in next.storage {
            if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        Log.info("Settings saved: \(next)")
        let after = effective
        if before.position.value != after.position.value || before.topOffset.value != after.topOffset.value
            || before.sideOffset.value != after.sideOffset.value {
            NotificationCenter.default.post(name: Self.areaPositionDidChange, object: self)
        }
        if before.display.value != after.display.value {
            NotificationCenter.default.post(name: Self.areaDisplayDidChange, object: self)
        }
        if before.cardLayout.value != after.cardLayout.value {
            NotificationCenter.default.post(name: Self.cardLayoutDidChange, object: self)
        }
    }
}
