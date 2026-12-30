import CoreGraphics
import Foundation
import Testing
@testable import NotifierCore

@Suite("Banner display setting")
struct BannerDisplayTests {
    private static let uuidA = "1E6E1A6B-0D0C-4C5B-9C34-6A6B9C0E1F2A"
    private static let uuidB = "37D8832A-2D66-02CA-B9F7-8F30A301B230"

    /// Two screens: a 1920x1080 external one to the right of the main screen (1440x900), with no portrait screen spanning above.
    private static let screens = [
        ScreenDescriptor(id: uuidA, name: "Built-in Retina Display", frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                         displayUUID: uuidA),
        ScreenDescriptor(id: uuidB, name: "DELL U2720Q", frame: CGRect(x: 1440, y: -180, width: 1920, height: 1080),
                         displayUUID: uuidB),
    ]

    @Test("Notation: reads words and UUIDs, and converts back to the stored value")
    func parse() {
        #expect(BannerDisplay.parse("mouse") == .followMouse)
        #expect(BannerDisplay.parse(" Focused ") == .focusedWindow)
        #expect(BannerDisplay.parse("MAIN") == .main)
        #expect(BannerDisplay.parse("all") == .all)
        #expect(BannerDisplay.parse(Self.uuidA.lowercased()) == .specific(Self.uuidA))
        #expect(BannerDisplay.parse("left") == nil)
        #expect(BannerDisplay.parse("") == nil)
        #expect(BannerDisplay.parse("1E6E1A6B") == nil)
        for display in [BannerDisplay.followMouse, .focusedWindow, .main, .all, .specific(Self.uuidB)] {
            #expect(BannerDisplay.parse(display.storageValue) == display)
        }
        #expect(BannerDisplay.specific(Self.uuidA).specificID == Self.uuidA)
        #expect(BannerDisplay.main.specificID == nil)
    }

    @Test("Precedence: NUDGE_DISPLAY > saved value > default mouse; unreadable values are skipped and become warning targets")
    func precedence() {
        #expect(SettingsResolver.display(environment: [:], saved: nil) == ResolvedSetting(value: .followMouse, source: .defaultValue))
        #expect(SettingsResolver.display(environment: [:], saved: .all) == ResolvedSetting(value: .all, source: .saved))
        #expect(SettingsResolver.display(environment: ["NUDGE_DISPLAY": "main"], saved: .all)
                == ResolvedSetting(value: .main, source: .environment("NUDGE_DISPLAY")))
        #expect(SettingsResolver.display(environment: ["NUDGE_DISPLAY": Self.uuidB], saved: nil)
                == ResolvedSetting(value: .specific(Self.uuidB), source: .environment("NUDGE_DISPLAY")))
        #expect(SettingsResolver.display(environment: ["NUDGE_DISPLAY": "second"], saved: .focusedWindow)
                == ResolvedSetting(value: .focusedWindow, source: .saved))
        #expect(SettingsResolver.display(environment: ["NUDGE_DISPLAY": " "], saved: nil)
                == ResolvedSetting(value: .followMouse, source: .defaultValue))

        let ignored = SettingsResolver.ignoredPositionValues(environment: ["NUDGE_DISPLAY": "second"])
        #expect(ignored.map(\.key) == ["NUDGE_DISPLAY"])
        #expect(ignored.map(\.value) == ["second"])
        #expect(SettingsResolver.ignoredPositionValues(environment: ["NUDGE_DISPLAY": " All "]).isEmpty)
        #expect(SettingsResolver.ignoredPositionValues(environment: ["NUDGE_DISPLAY": ""]).isEmpty)

        let effective = SettingsResolver.resolve(environment: [:], saved: SavedSettings(display: .main))
        #expect(effective.display == ResolvedSetting(value: .main, source: .saved))
    }

    @Test("Storage: writes and reads the display and name; a wrong value is treated as not saved")
    func storage() {
        let saved = SavedSettings(display: .specific(Self.uuidB), displayName: "DELL U2720Q")
        let storage = saved.storage
        #expect(storage["display"] as? String == Self.uuidB)
        #expect(storage["displayName"] as? String == "DELL U2720Q")
        let values = storage.compactMapValues { $0 }
        #expect(SavedSettings(lookup: { values[$0] }) == saved)

        #expect(SavedSettings(lookup: { $0 == "display" ? "nowhere" : nil }).display == nil)
        #expect(SavedSettings(lookup: { $0 == "display" ? "all" : nil }).display == .all)
        #expect(SavedSettings().storage["display"] as? String == nil)
    }

    @Test("Mouse: the screen with the mouse, including the top edge and excluding the bottom edge; the main screen if outside")
    func followMouse() {
        let pick = { (point: CGPoint) in
            DisplayChooser.targets(for: .followMouse, screens: Self.screens, mouse: point, focusedWindow: nil)
        }
        #expect(pick(CGPoint(x: 100, y: 100)) == [Self.uuidA])
        #expect(pick(CGPoint(x: 2000, y: 500)) == [Self.uuidB])
        // A mouse pinned to the very top of the menu bar (y == maxY) is on that screen.
        #expect(pick(CGPoint(x: 100, y: 900)) == [Self.uuidA])
        // The boundary x == 1440 belongs to the right-hand screen.
        #expect(pick(CGPoint(x: 1440, y: 100)) == [Self.uuidB])
        // If on no screen, the main screen.
        #expect(pick(CGPoint(x: -50, y: -50)) == [Self.uuidA])
        // The front window position is not used with the mouse setting.
        #expect(DisplayChooser.targets(for: .followMouse, screens: Self.screens, mouse: CGPoint(x: 100, y: 100),
                                       focusedWindow: CGRect(x: 2000, y: 0, width: 400, height: 300)) == [Self.uuidA])
    }

    @Test("Front window: the screen with the largest overlap; the mouse's screen if there is no window or it is off screen")
    func focusedWindow() {
        let mouseOnA = CGPoint(x: 100, y: 100)
        let mouseOnB = CGPoint(x: 2000, y: 100)
        #expect(DisplayChooser.targets(for: .focusedWindow, screens: Self.screens, mouse: mouseOnA,
                                       focusedWindow: CGRect(x: 1600, y: 0, width: 800, height: 600)) == [Self.uuidB])
        // If it spans two screens, the one with the larger overlap.
        #expect(DisplayChooser.targets(for: .focusedWindow, screens: Self.screens, mouse: mouseOnB,
                                       focusedWindow: CGRect(x: 1000, y: 0, width: 800, height: 600)) == [Self.uuidA])
        #expect(DisplayChooser.targets(for: .focusedWindow, screens: Self.screens, mouse: mouseOnB,
                                       focusedWindow: CGRect(x: 1300, y: 0, width: 800, height: 600)) == [Self.uuidB])
        #expect(DisplayChooser.targets(for: .focusedWindow, screens: Self.screens, mouse: mouseOnB,
                                       focusedWindow: nil) == [Self.uuidB])
        #expect(DisplayChooser.targets(for: .focusedWindow, screens: Self.screens, mouse: mouseOnB,
                                       focusedWindow: CGRect(x: 9000, y: 9000, width: 100, height: 100)) == [Self.uuidB])
    }

    @Test("Main screen, all screens, a chosen screen (the main screen if absent)")
    func mainAllSpecific() {
        let mouse = CGPoint(x: 2000, y: 100)
        #expect(DisplayChooser.targets(for: .main, screens: Self.screens, mouse: mouse, focusedWindow: nil) == [Self.uuidA])
        #expect(DisplayChooser.targets(for: .all, screens: Self.screens, mouse: mouse, focusedWindow: nil) == [Self.uuidA, Self.uuidB])
        #expect(DisplayChooser.targets(for: .specific(Self.uuidB), screens: Self.screens, mouse: .zero, focusedWindow: nil) == [Self.uuidB])
        let gone = BannerDisplay.specific("00000000-0000-0000-0000-000000000000")
        #expect(DisplayChooser.targets(for: gone, screens: Self.screens, mouse: mouse, focusedWindow: nil) == [Self.uuidA])
        #expect(DisplayChooser.isFallingBack(gone, screens: Self.screens))
        #expect(!DisplayChooser.isFallingBack(.specific(Self.uuidB), screens: Self.screens))
        #expect(!DisplayChooser.isFallingBack(.main, screens: Self.screens))
        // With no screens at all, show nowhere.
        #expect(DisplayChooser.targets(for: .all, screens: [], mouse: mouse, focusedWindow: nil).isEmpty)
        #expect(DisplayChooser.targets(for: .main, screens: [], mouse: mouse, focusedWindow: nil).isEmpty)
    }

    @Test("Two monitors of the same model giving the same UUID: separate ids, the chosen display is the first screen, and the list has one")
    func duplicateUUIDs() {
        let ids = DisplayChooser.screenIDs(uuids: [Self.uuidA, Self.uuidB, Self.uuidB, nil], displayNumbers: [1, 4, 5, 9])
        #expect(ids == [Self.uuidA, Self.uuidB, "\(Self.uuidB)#5", "display-9"])
        #expect(Set(ids).count == ids.count)

        let twins = [
            ScreenDescriptor(id: ids[0], name: "Built-in", frame: CGRect(x: 0, y: 0, width: 1440, height: 900), displayUUID: Self.uuidA),
            ScreenDescriptor(id: ids[1], name: "DELL P2419H", frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080), displayUUID: Self.uuidB),
            ScreenDescriptor(id: ids[2], name: "DELL P2419H", frame: CGRect(x: 3360, y: 0, width: 1920, height: 1080), displayUUID: Self.uuidB),
            ScreenDescriptor(id: ids[3], name: "Virtual", frame: CGRect(x: 0, y: 900, width: 800, height: 600), displayUUID: nil),
        ]
        // All screens: all four screens separately.
        #expect(DisplayChooser.targets(for: .all, screens: twins, mouse: .zero, focusedWindow: nil) == ids)
        // Mouse and front window: pick the second identical monitor as it is.
        #expect(DisplayChooser.targets(for: .followMouse, screens: twins, mouse: CGPoint(x: 4000, y: 500), focusedWindow: nil) == [ids[2]])
        #expect(DisplayChooser.targets(for: .focusedWindow, screens: twins, mouse: .zero,
                                       focusedWindow: CGRect(x: 3500, y: 100, width: 800, height: 600)) == [ids[2]])
        // Chosen screen: the UUID cannot tell them apart, so the first screen.
        #expect(DisplayChooser.targets(for: .specific(Self.uuidB), screens: twins, mouse: .zero, focusedWindow: nil) == [ids[1]])
        #expect(!DisplayChooser.isFallingBack(.specific(Self.uuidB), screens: twins))
        // List: leave out screens without a UUID, and only the first screen for the same UUID.
        #expect(DisplayChooser.specificChoices(in: twins).map(\.id) == [ids[0], ids[1]])
    }

    @Test("Converts CGWindowList window positions to AppKit coordinates")
    func windowBoundsConversion() {
        // With a main screen height of 900, a window 300 high and 100 down from the top is at y = 900 - 400 = 500 in AppKit.
        let rect = DisplayChooser.appKitRect(fromWindowBounds: CGRect(x: 50, y: 100, width: 600, height: 300), primaryHeight: 900)
        #expect(rect == CGRect(x: 50, y: 500, width: 600, height: 300))
        // A window on a screen placed above the main screen (negative y) goes above 900.
        let above = DisplayChooser.appKitRect(fromWindowBounds: CGRect(x: 0, y: -500, width: 100, height: 200), primaryHeight: 900)
        #expect(above == CGRect(x: 0, y: 1200, width: 100, height: 200))
    }
}
