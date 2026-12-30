import Foundation
import Testing
@testable import NotifierCore

@Suite("Settings precedence")
struct SettingsResolverTests {
    @Test("Port: environment variable > saved value > default")
    func portPrecedence() {
        let none = SettingsResolver.port(environment: [:], saved: nil)
        #expect(none == ResolvedSetting(value: 47817, source: .defaultValue))

        let saved = SettingsResolver.port(environment: [:], saved: 50000)
        #expect(saved == ResolvedSetting(value: 50000, source: .saved))

        let env = SettingsResolver.port(environment: ["NUDGE_PORT": "47900"], saved: 50000)
        #expect(env == ResolvedSetting(value: 47900, source: .environment("NUDGE_PORT")))
        #expect(env.environmentKey == "NUDGE_PORT")

        // Even when an environment variable gives the same value as the default, as with a LaunchAgent, treat it as set by the environment variable.
        let sameAsDefault = SettingsResolver.port(environment: ["NUDGE_PORT": "47817"], saved: 50000)
        #expect(sameAsDefault == ResolvedSetting(value: 47817, source: .environment("NUDGE_PORT")))
    }

    @Test("Port: an empty environment variable counts as absent; an invalid one gives the default, following the existing rule")
    func portEnvEdgeCases() {
        #expect(SettingsResolver.port(environment: ["NUDGE_PORT": "  "], saved: 50000).source == .saved)
        let bad = SettingsResolver.port(environment: ["NUDGE_PORT": "abc"], saved: 50000)
        #expect(bad == ResolvedSetting(value: 47817, source: .environment("NUDGE_PORT")))
    }

    @Test("Port: a saved value out of range is ignored")
    func portSavedOutOfRange() {
        #expect(SettingsResolver.port(environment: [:], saved: 80) == ResolvedSetting(value: 47817, source: .defaultValue))
    }

    @Test("The port field check is 1024–65535")
    func validatedPort() {
        #expect(SettingsResolver.validatedPort("47817") == 47817)
        #expect(SettingsResolver.validatedPort(" 1024 ") == 1024)
        #expect(SettingsResolver.validatedPort("65535") == 65535)
        #expect(SettingsResolver.validatedPort("1023") == nil)
        #expect(SettingsResolver.validatedPort("65536") == nil)
        #expect(SettingsResolver.validatedPort("0") == nil)
        #expect(SettingsResolver.validatedPort("") == nil)
        #expect(SettingsResolver.validatedPort("47a") == nil)
        #expect(SettingsResolver.validatedPort("-5") == nil)
    }

    @Test("Icon style")
    func iconStyle() {
        #expect(SettingsResolver.iconStyle(environment: [:], saved: nil) == ResolvedSetting(value: .app, source: .defaultValue))
        #expect(SettingsResolver.iconStyle(environment: [:], saved: .symbol) == ResolvedSetting(value: .symbol, source: .saved))
        #expect(SettingsResolver.iconStyle(environment: ["NUDGE_ICON_STYLE": "app"], saved: .symbol)
                == ResolvedSetting(value: .app, source: .environment("NUDGE_ICON_STYLE")))
        #expect(SettingsResolver.iconStyle(environment: ["NUDGE_ICON_STYLE": "SYMBOL"], saved: .app)
                == ResolvedSetting(value: .symbol, source: .environment("NUDGE_ICON_STYLE")))
    }

    @Test("Background: if NUDGE_NO_GLASS is present, use its value; it locks even when 0")
    func background() {
        #expect(SettingsResolver.background(environment: [:], saved: nil) == ResolvedSetting(value: .glass, source: .defaultValue))
        #expect(SettingsResolver.background(environment: [:], saved: .blur) == ResolvedSetting(value: .blur, source: .saved))
        #expect(SettingsResolver.background(environment: ["NUDGE_NO_GLASS": "1"], saved: .glass)
                == ResolvedSetting(value: .blur, source: .environment("NUDGE_NO_GLASS")))
        #expect(SettingsResolver.background(environment: ["NUDGE_NO_GLASS": "0"], saved: .blur)
                == ResolvedSetting(value: .glass, source: .environment("NUDGE_NO_GLASS")))
    }

    @Test("Background: saves Clear and reads it back")
    func backgroundClearSaved() {
        #expect(SettingsResolver.background(environment: [:], saved: .clear) == ResolvedSetting(value: .clear, source: .saved))
        let saved = SavedSettings(background: .clear)
        let read = SavedSettings(lookup: { saved.storage[$0] ?? nil })
        #expect(read.background == .clear)
        #expect(SavedSettings(lookup: { $0 == "background" ? "CLEAR" : nil }).background == nil)
    }

    @Test("Background: NUDGE_BACKGROUND comes before NUDGE_NO_GLASS")
    func backgroundEnvironmentStyle() {
        #expect(SettingsResolver.background(environment: ["NUDGE_BACKGROUND": "clear"], saved: .blur)
                == ResolvedSetting(value: .clear, source: .environment("NUDGE_BACKGROUND")))
        #expect(SettingsResolver.background(environment: ["NUDGE_BACKGROUND": " Glass ", "NUDGE_NO_GLASS": "1"], saved: .blur)
                == ResolvedSetting(value: .glass, source: .environment("NUDGE_BACKGROUND")))
        #expect(SettingsResolver.background(environment: ["NUDGE_BACKGROUND": "BLUR"], saved: .clear)
                == ResolvedSetting(value: .blur, source: .environment("NUDGE_BACKGROUND")))
        // If empty or unknown, fall through to NUDGE_NO_GLASS, then the saved value.
        #expect(SettingsResolver.background(environment: ["NUDGE_BACKGROUND": "frosted", "NUDGE_NO_GLASS": "1"], saved: .clear)
                == ResolvedSetting(value: .blur, source: .environment("NUDGE_NO_GLASS")))
        #expect(SettingsResolver.background(environment: ["NUDGE_BACKGROUND": ""], saved: .clear)
                == ResolvedSetting(value: .clear, source: .saved))
        #expect(BackgroundStyle.parse("clear") == .clear)
        #expect(BackgroundStyle.parse("nope") == nil)
    }

    @Test("Background: returns only unknown NUDGE_BACKGROUND values as warning targets")
    func ignoredBackgroundValue() {
        #expect(SettingsResolver.ignoredBackgroundValue(environment: ["NUDGE_BACKGROUND": "claer"]) == "claer")
        #expect(SettingsResolver.ignoredBackgroundValue(environment: ["NUDGE_BACKGROUND": " Clear "]) == nil)
        #expect(SettingsResolver.ignoredBackgroundValue(environment: ["NUDGE_BACKGROUND": "  "]) == nil)
        #expect(SettingsResolver.ignoredBackgroundValue(environment: [:]) == nil)
    }

    @Test("Glass clarity")
    func glassTint() {
        #expect(SettingsResolver.glassTint(environment: [:], saved: nil) == ResolvedSetting(value: .amount(0), source: .defaultValue))
        #expect(SettingsResolver.glassTint(environment: [:], saved: .system) == ResolvedSetting(value: .system, source: .saved))
        #expect(SettingsResolver.glassTint(environment: [:], saved: .amount(0.4)) == ResolvedSetting(value: .amount(0.4), source: .saved))
        #expect(SettingsResolver.glassTint(environment: ["NUDGE_GLASS_TINT": "system"], saved: .amount(0.4))
                == ResolvedSetting(value: .system, source: .environment("NUDGE_GLASS_TINT")))
        #expect(SettingsResolver.glassTint(environment: ["NUDGE_GLASS_TINT": "0.3"], saved: .system)
                == ResolvedSetting(value: .amount(0.3), source: .environment("NUDGE_GLASS_TINT")))
        #expect(SettingsResolver.glassTint(environment: ["NUDGE_GLASS_TINT": "abc"], saved: .system)
                == ResolvedSetting(value: .amount(0), source: .environment("NUDGE_GLASS_TINT")))
    }

    @Test("Resolving everything at once")
    func resolveAll() {
        let saved = SavedSettings(port: 50000, iconStyle: .symbol, background: .blur, glassTint: .amount(0.5))
        let effective = SettingsResolver.resolve(environment: ["NUDGE_PORT": "47817"], saved: saved)
        #expect(effective.port == ResolvedSetting(value: 47817, source: .environment("NUDGE_PORT")))
        #expect(effective.iconStyle == ResolvedSetting(value: .symbol, source: .saved))
        #expect(effective.background == ResolvedSetting(value: .blur, source: .saved))
        #expect(effective.glassTint == ResolvedSetting(value: .amount(0.5), source: .saved))
        #expect(effective.position == ResolvedSetting(value: .topCentre, source: .defaultValue))
        #expect(effective.topOffset == ResolvedSetting(value: 0, source: .defaultValue))
        #expect(effective.sideOffset == ResolvedSetting(value: 0, source: .defaultValue))
        #expect(effective.swipe == ResolvedSetting(value: .auto, source: .defaultValue))
        #expect(effective.swipeDirection == .right)
    }

    @Test("Position: NUDGE_POSITION > saved value > default top-center; unknown values are skipped")
    func positionPrecedence() {
        #expect(SettingsResolver.position(environment: [:], saved: nil) == ResolvedSetting(value: .topCentre, source: .defaultValue))
        #expect(SettingsResolver.position(environment: [:], saved: .topLeft) == ResolvedSetting(value: .topLeft, source: .saved))
        let env = SettingsResolver.position(environment: ["NUDGE_POSITION": " Top-Right "], saved: .topLeft)
        #expect(env == ResolvedSetting(value: .topRight, source: .environment("NUDGE_POSITION")))
        #expect(env.environmentKey == "NUDGE_POSITION")
        #expect(SettingsResolver.position(environment: ["NUDGE_POSITION": "middle"], saved: .topLeft)
                == ResolvedSetting(value: .topLeft, source: .saved))
        #expect(SettingsResolver.position(environment: ["NUDGE_POSITION": ""], saved: nil)
                == ResolvedSetting(value: .topCentre, source: .defaultValue))
        #expect(BannerPosition.parse("top-left") == .topLeft)
        #expect(BannerPosition.parse("left") == nil)
    }

    @Test("Top offset: NUDGE_TOP_OFFSET (clamped to 0...300) > saved value > default 0; skipped if not a number")
    func topOffsetPrecedence() {
        #expect(SettingsResolver.topOffset(environment: [:], saved: nil) == ResolvedSetting(value: 0, source: .defaultValue))
        #expect(SettingsResolver.topOffset(environment: [:], saved: 80) == ResolvedSetting(value: 80, source: .saved))
        #expect(SettingsResolver.topOffset(environment: [:], saved: 400) == ResolvedSetting(value: 0, source: .defaultValue))
        #expect(SettingsResolver.topOffset(environment: ["NUDGE_TOP_OFFSET": "40"], saved: 80)
                == ResolvedSetting(value: 40, source: .environment("NUDGE_TOP_OFFSET")))
        #expect(SettingsResolver.topOffset(environment: ["NUDGE_TOP_OFFSET": "999"], saved: 80)
                == ResolvedSetting(value: 300, source: .environment("NUDGE_TOP_OFFSET")))
        #expect(SettingsResolver.topOffset(environment: ["NUDGE_TOP_OFFSET": "-5"], saved: 80)
                == ResolvedSetting(value: 0, source: .environment("NUDGE_TOP_OFFSET")))
        #expect(SettingsResolver.topOffset(environment: ["NUDGE_TOP_OFFSET": "12.6"], saved: nil).value == 13)
        // Large numbers beyond the Int range are also clamped without trapping.
        #expect(SettingsResolver.parseTopOffset("1e20") == 300)
        #expect(SettingsResolver.parseTopOffset("-1e30") == 0)
        #expect(SettingsResolver.parseTopOffset("99999999999999999999") == 300)
        // A number beyond even the Double range reads as infinity, but it is a number, so clamp it to the end of the range.
        #expect(SettingsResolver.parseTopOffset("1e400") == 300)
        #expect(SettingsResolver.parseTopOffset("-1e400") == 0)
        #expect(SettingsResolver.parseTopOffset("inf") == nil)
        #expect(SettingsResolver.topOffset(environment: ["NUDGE_TOP_OFFSET": "abc"], saved: 80)
                == ResolvedSetting(value: 80, source: .saved))
        #expect(SettingsResolver.topOffset(environment: ["NUDGE_TOP_OFFSET": " "], saved: nil)
                == ResolvedSetting(value: 0, source: .defaultValue))
    }

    @Test("Position: returns only unreadable environment variables as warning targets")
    func ignoredPositionValues() {
        let ignored = SettingsResolver.ignoredPositionValues(environment: ["NUDGE_POSITION": "middle", "NUDGE_TOP_OFFSET": "lots"])
        #expect(ignored.map(\.key) == ["NUDGE_POSITION", "NUDGE_TOP_OFFSET"])
        #expect(ignored.map(\.value) == ["middle", "lots"])
        #expect(SettingsResolver.ignoredPositionValues(environment: ["NUDGE_POSITION": "top-left", "NUDGE_TOP_OFFSET": "500"]).isEmpty)
        #expect(SettingsResolver.ignoredPositionValues(environment: [:]).isEmpty)
        let more = SettingsResolver.ignoredPositionValues(environment: ["NUDGE_SIDE_OFFSET": "far", "NUDGE_SWIPE": "down"])
        #expect(more.map(\.key) == ["NUDGE_SIDE_OFFSET", "NUDGE_SWIPE"])
        #expect(more.map(\.value) == ["far", "down"])
        #expect(SettingsResolver.ignoredPositionValues(environment: ["NUDGE_SIDE_OFFSET": "-999", "NUDGE_SWIPE": " OFF "]).isEmpty)
        #expect(SettingsResolver.ignoredPositionValues(environment: ["NUDGE_SIDE_OFFSET": " ", "NUDGE_SWIPE": ""]).isEmpty)
    }

    @Test("Side offset: NUDGE_SIDE_OFFSET (clamped to -300...300) > saved value > default 0; skipped if not a number")
    func sideOffsetPrecedence() {
        #expect(SettingsResolver.sideOffset(environment: [:], saved: nil) == ResolvedSetting(value: 0, source: .defaultValue))
        #expect(SettingsResolver.sideOffset(environment: [:], saved: -80) == ResolvedSetting(value: -80, source: .saved))
        #expect(SettingsResolver.sideOffset(environment: [:], saved: 301) == ResolvedSetting(value: 0, source: .defaultValue))
        #expect(SettingsResolver.sideOffset(environment: ["NUDGE_SIDE_OFFSET": "40"], saved: -80)
                == ResolvedSetting(value: 40, source: .environment("NUDGE_SIDE_OFFSET")))
        #expect(SettingsResolver.sideOffset(environment: ["NUDGE_SIDE_OFFSET": " -40 "], saved: 80)
                == ResolvedSetting(value: -40, source: .environment("NUDGE_SIDE_OFFSET")))
        #expect(SettingsResolver.sideOffset(environment: ["NUDGE_SIDE_OFFSET": "999"], saved: nil).value == 300)
        #expect(SettingsResolver.sideOffset(environment: ["NUDGE_SIDE_OFFSET": "-999"], saved: nil).value == -300)
        #expect(SettingsResolver.sideOffset(environment: ["NUDGE_SIDE_OFFSET": "-12.6"], saved: nil).value == -13)
        // Large numbers beyond the Int range are also clamped without trapping.
        #expect(SettingsResolver.parseSideOffset("1e20") == 300)
        #expect(SettingsResolver.parseSideOffset("-1e30") == -300)
        #expect(SettingsResolver.parseSideOffset("-99999999999999999999") == -300)
        #expect(SettingsResolver.parseSideOffset("1e400") == 300)
        #expect(SettingsResolver.parseSideOffset("-1e400") == -300)
        #expect(SettingsResolver.parseSideOffset("inf") == nil)
        #expect(SettingsResolver.parseSideOffset("-Infinity") == nil)
        #expect(SettingsResolver.parseSideOffset("nan") == nil)
        #expect(SettingsResolver.sideOffset(environment: ["NUDGE_SIDE_OFFSET": "abc"], saved: 80)
                == ResolvedSetting(value: 80, source: .saved))
        #expect(SettingsResolver.sideOffset(environment: ["NUDGE_SIDE_OFFSET": ""], saved: nil)
                == ResolvedSetting(value: 0, source: .defaultValue))
    }

    @Test("Swipe direction: NUDGE_SWIPE > saved value > default auto; unknown values are skipped")
    func swipePrecedence() {
        #expect(SettingsResolver.swipe(environment: [:], saved: nil) == ResolvedSetting(value: .auto, source: .defaultValue))
        #expect(SettingsResolver.swipe(environment: [:], saved: .up) == ResolvedSetting(value: .up, source: .saved))
        let env = SettingsResolver.swipe(environment: ["NUDGE_SWIPE": " Off "], saved: .up)
        #expect(env == ResolvedSetting(value: .off, source: .environment("NUDGE_SWIPE")))
        #expect(env.environmentKey == "NUDGE_SWIPE")
        #expect(SettingsResolver.swipe(environment: ["NUDGE_SWIPE": "down"], saved: .left)
                == ResolvedSetting(value: .left, source: .saved))
        #expect(SettingsResolver.swipe(environment: ["NUDGE_SWIPE": ""], saved: nil)
                == ResolvedSetting(value: .auto, source: .defaultValue))
        for value in SwipeDismissal.allCases { #expect(SwipeDismissal.parse(value.rawValue) == value) }
    }

    @Test("Card layout: NUDGE_CARD_LAYOUT > saved value > default compact; unknown values are skipped and become warning targets")
    func cardLayoutPrecedence() {
        #expect(SettingsResolver.cardLayout(environment: [:], saved: nil) == ResolvedSetting(value: .compact, source: .defaultValue))
        #expect(SettingsResolver.cardLayout(environment: [:], saved: .split) == ResolvedSetting(value: .split, source: .saved))
        let env = SettingsResolver.cardLayout(environment: ["NUDGE_CARD_LAYOUT": " Split "], saved: .compact)
        #expect(env == ResolvedSetting(value: .split, source: .environment("NUDGE_CARD_LAYOUT")))
        #expect(env.environmentKey == "NUDGE_CARD_LAYOUT")
        #expect(SettingsResolver.cardLayout(environment: ["NUDGE_CARD_LAYOUT": "wide"], saved: .split)
                == ResolvedSetting(value: .split, source: .saved))
        #expect(SettingsResolver.cardLayout(environment: ["NUDGE_CARD_LAYOUT": " "], saved: nil)
                == ResolvedSetting(value: .compact, source: .defaultValue))
        for value in CardLayout.allCases { #expect(CardLayout.parse(value.rawValue) == value) }

        let ignored = SettingsResolver.ignoredPositionValues(environment: ["NUDGE_CARD_LAYOUT": "wide"])
        #expect(ignored.map(\.key) == ["NUDGE_CARD_LAYOUT"])
        #expect(ignored.map(\.value) == ["wide"])
        #expect(SettingsResolver.ignoredPositionValues(environment: ["NUDGE_CARD_LAYOUT": "COMPACT"]).isEmpty)
        #expect(SettingsResolver.ignoredPositionValues(environment: ["NUDGE_CARD_LAYOUT": ""]).isEmpty)

        let effective = SettingsResolver.resolve(environment: [:], saved: SavedSettings(cardLayout: .split))
        #expect(effective.cardLayout == ResolvedSetting(value: .split, source: .saved))
    }

    @Test("Swipe direction: Auto is right for top centre and top right, left for top left. A set direction is independent of position, Off has none")
    func swipeDirectionResolution() {
        #expect(SwipeDismissal.auto.direction(for: .topCentre) == .right)
        #expect(SwipeDismissal.auto.direction(for: .topRight) == .right)
        #expect(SwipeDismissal.auto.direction(for: .topLeft) == .left)
        for position in BannerPosition.allCases {
            #expect(SwipeDismissal.right.direction(for: position) == .right)
            #expect(SwipeDismissal.left.direction(for: position) == .left)
            #expect(SwipeDismissal.up.direction(for: position) == .up)
            #expect(SwipeDismissal.off.direction(for: position) == nil)
        }
        let effective = SettingsResolver.resolve(environment: ["NUDGE_POSITION": "top-left"], saved: SavedSettings())
        #expect(effective.swipeDirection == .left)
        let off = SettingsResolver.resolve(environment: [:], saved: SavedSettings(swipe: .off))
        #expect(off.swipeDirection == nil)
    }

    @Test("Swipe distance: based on the finger regardless of natural scrolling being on or off; ignored if the other axis is larger")
    func fingerTravel() {
        // Finger right: deltaX is positive with natural scrolling, negative without.
        #expect(SwipeDirection.right.fingerTravel(deltaX: 5, deltaY: 0, invertedFromDevice: true) == 5)
        #expect(SwipeDirection.right.fingerTravel(deltaX: -5, deltaY: 0, invertedFromDevice: false) == 5)
        #expect(SwipeDirection.left.fingerTravel(deltaX: 5, deltaY: 0, invertedFromDevice: true) == -5)
        // Finger left.
        #expect(SwipeDirection.left.fingerTravel(deltaX: -5, deltaY: 0, invertedFromDevice: true) == 5)
        #expect(SwipeDirection.left.fingerTravel(deltaX: 5, deltaY: 0, invertedFromDevice: false) == 5)
        // Finger up: deltaY is negative with natural scrolling, positive without.
        #expect(SwipeDirection.up.fingerTravel(deltaX: 0, deltaY: -5, invertedFromDevice: true) == 5)
        #expect(SwipeDirection.up.fingerTravel(deltaX: 0, deltaY: 5, invertedFromDevice: false) == 5)
        #expect(SwipeDirection.up.fingerTravel(deltaX: 0, deltaY: 5, invertedFromDevice: true) == -5)
        // If the other axis is larger, it is not treated as a swipe.
        #expect(SwipeDirection.right.fingerTravel(deltaX: 2, deltaY: 6, invertedFromDevice: true) == nil)
        #expect(SwipeDirection.left.fingerTravel(deltaX: -2, deltaY: 6, invertedFromDevice: true) == nil)
        #expect(SwipeDirection.up.fingerTravel(deltaX: 6, deltaY: -2, invertedFromDevice: true) == nil)
    }
}

@Suite("Settings storage format")
struct SavedSettingsTests {
    @Test("GlassTint string notation")
    func glassTintParse() {
        #expect(GlassTint.parse("system") == .system)
        #expect(GlassTint.parse(" System ") == .system)
        #expect(GlassTint.parse("0.25") == .amount(0.25))
        #expect(GlassTint.parse("7") == .amount(1))
        #expect(GlassTint.parse("-1") == .amount(0))
        #expect(GlassTint.parse("") == nil)
        #expect(GlassTint.parse("nan") == nil)
        #expect(GlassTint.parse("abc") == nil)
        #expect(GlassTint.amount(0.25).storageValue == "0.25")
        #expect(GlassTint.system.storageValue == "system")
        #expect(GlassTint.system.amount == nil)
        #expect(GlassTint.amount(0.25).amount == 0.25)
    }

    @Test("Storage round trip")
    func roundTrip() {
        let original = SavedSettings(port: 50000, iconStyle: .symbol, background: .blur, glassTint: .amount(0.25),
                                     position: .topRight, topOffset: 120, sideOffset: -40, swipe: .up,
                                     display: .all, cardLayout: .split)
        #expect(original.storage["cardLayout"] as? String == "split")
        var store: [String: Any] = [:]
        for (key, value) in original.storage {
            if let value { store[key] = value }
        }
        #expect(SavedSettings(lookup: { store[$0] }) == original)
    }

    @Test("Unsaved fields are removed")
    func emptyStorage() {
        let storage = SavedSettings().storage
        // 11 fields: port, icon, background, glass clarity, position, top offset, side offset, swipe, display, display name, card layout.
        #expect(storage.count == 11)
        #expect(storage.values.allSatisfy { $0 == nil })
        #expect(SavedSettings(lookup: { _ in nil }) == SavedSettings())
    }

    @Test("Values in the wrong format are treated as not saved")
    func malformed() {
        let store: [String: Any] = [
            "port": 80,
            "iconStyle": "round",
            "background": 1,
            "glassTint": "cloudy",
            "position": "middle",
            "topOffset": 301,
            "sideOffset": -301,
            "swipe": "down",
            "cardLayout": "wide",
        ]
        #expect(SavedSettings(lookup: { store[$0] }) == SavedSettings())
        let big: [String: Any] = ["port": 70000]
        #expect(SavedSettings(lookup: { big[$0] }).port == nil)
    }
}
