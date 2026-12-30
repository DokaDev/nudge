import Foundation
import CoreGraphics

/// Which screen banner cards appear on (decided 2026-12-29: the "Display" setting).
/// storageValue is the notation shared by the saved value and the NUDGE_DISPLAY environment variable (mouse, focused, main, all, or a screen UUID).
public enum BannerDisplay: Sendable, Equatable, Hashable {
    /// The screen the mouse was on when the area first appeared. Stays on that screen until everything has gone (default, the previous behaviour).
    case followMouse
    /// The screen holding the frontmost app's window when the area first appears. The mouse screen if no window is found. Stays there until everything has gone.
    case focusedWindow
    /// The primary display (where the menu bar is first placed, with its origin at (0, 0); the first of NSScreen.screens).
    /// NSScreen.main is the screen with the key window, which means something different, so it is not used.
    case main
    /// The same area on every connected screen at once.
    case all
    /// One chosen screen. The UUID string (upper case) from CGDisplayCreateUUIDFromDisplayID. The primary display if it is not connected.
    case specific(String)

    public static let mouseValue = "mouse"
    public static let focusedValue = "focused"
    public static let mainValue = "main"
    public static let allValue = "all"

    public var storageValue: String {
        switch self {
        case .followMouse: return Self.mouseValue
        case .focusedWindow: return Self.focusedValue
        case .main: return Self.mainValue
        case .all: return Self.allValue
        case .specific(let uuid): return uuid
        }
    }

    /// Case and surrounding spaces are ignored. nil if it is neither a keyword nor a UUID.
    public static func parse(_ raw: String) -> BannerDisplay? {
        let text = raw.trimmingCharacters(in: .whitespaces)
        switch text.lowercased() {
        case mouseValue: return .followMouse
        case focusedValue: return .focusedWindow
        case mainValue: return .main
        case allValue: return .all
        default:
            // CFUUIDCreateString writes upper case. Upper-case it so that the same screen compares as the same text.
            guard let uuid = UUID(uuidString: text) else { return nil }
            return .specific(uuid.uuidString.uppercased())
        }
    }

    /// The UUID of the one chosen screen. nil in other cases.
    public var specificID: String? {
        if case .specific(let id) = self { return id }
        return nil
    }
}

/// A value holding only what is needed to pick a screen. Coordinates are AppKit screen coordinates (bottom-left origin).
public struct ScreenDescriptor: Sendable, Equatable {
    /// An id unique among the currently connected screens (DisplayChooser.screenIDs). The drawing side and the pinned screen are told apart by it.
    /// Usually just the screen UUID. It is not a value that gets saved.
    public var id: String
    public var name: String
    public var frame: CGRect
    /// The UUID (upper case) from CGDisplayCreateUUIDFromDisplayID. The value saved and matched as the "chosen screen". nil if unavailable.
    /// Two monitors of the same model without serial numbers can give the same UUID, so it is kept separate from id.
    public var displayUUID: String?

    public init(id: String, name: String, frame: CGRect, displayUUID: String? = nil) {
        self.id = id
        self.name = name
        self.frame = frame
        self.displayUUID = displayUUID
    }
}

/// Picks the screen for the banner area from the setting, the screen list, the mouse position and the frontmost window position.
/// The first of screens is taken as the primary display (same order as NSScreen.screens).
public enum DisplayChooser {
    /// The ids of the screens for the area. Every screen for all, otherwise one. An empty array if there are no screens.
    /// focusedWindow: position of the frontmost window (AppKit coordinates). Only used with the focusedWindow setting.
    public static func targets(for display: BannerDisplay, screens: [ScreenDescriptor],
                               mouse: CGPoint, focusedWindow: CGRect?) -> [String] {
        guard let primary = screens.first else { return [] }
        switch display {
        case .all:
            return screens.map(\.id)
        case .main:
            return [primary.id]
        case .followMouse:
            return [screen(containing: mouse, in: screens)?.id ?? primary.id]
        case .focusedWindow:
            if let focusedWindow, let best = screen(mostlyCovering: focusedWindow, in: screens) {
                return [best.id]
            }
            return [screen(containing: mouse, in: screens)?.id ?? primary.id]
        case .specific(let uuid):
            // If several screens share the UUID, the first one.
            return [screens.first { $0.displayUUID == uuid }?.id ?? primary.id]
        }
    }

    /// Whether the chosen screen is not connected and the primary display is being used instead. For the settings window note.
    public static func isFallingBack(_ display: BannerDisplay, screens: [ScreenDescriptor]) -> Bool {
        guard let uuid = display.specificID else { return false }
        return !screens.contains { $0.displayUUID == uuid }
    }

    /// Makes a unique id for each screen. uuids and displayNumbers are the UUIDs and CGDirectDisplayIDs in the same order (NSScreen.screens).
    /// The first occurrence of a UUID is used as is; if the same UUID appears again (same-model monitors without serials) it is told apart as "UUID#number".
    /// Without a UUID, "display-number".
    public static func screenIDs(uuids: [String?], displayNumbers: [UInt32]) -> [String] {
        var seen: Set<String> = []
        var ids: [String] = []
        for (index, uuid) in uuids.enumerated() {
            let number = index < displayNumbers.count ? displayNumbers[index] : UInt32(index)
            var id: String
            if let uuid {
                id = seen.contains(uuid) ? "\(uuid)#\(number)" : uuid
                seen.insert(uuid)
            } else {
                id = "display-\(number)"
            }
            // The numbers never clash, but even if they did the ids must not.
            while ids.contains(id) { id += "+" }
            ids.append(id)
        }
        return ids
    }

    /// The screens to list as chosen-screen options under "Display" in the settings window. Only screens with a UUID, and only the first of those sharing one.
    /// Screens that cannot be saved (no UUID), or same-UUID screens that would resolve to the earlier one if picked, are left off the list.
    public static func specificChoices(in screens: [ScreenDescriptor]) -> [ScreenDescriptor] {
        var seen: Set<String> = []
        return screens.filter { screen in
            guard let uuid = screen.displayUUID else { return false }
            return seen.insert(uuid).inserted
        }
    }

    /// The screen containing the point. As with NSMouseInRect (unflipped coordinates), the bottom edge is excluded and the top edge included,
    /// because pushing the mouse to the very top of the screen (the end of the menu bar) makes y equal to frame.maxY.
    public static func screen(containing point: CGPoint, in screens: [ScreenDescriptor]) -> ScreenDescriptor? {
        screens.first { screen in
            let frame = screen.frame
            return point.x >= frame.minX && point.x < frame.maxX && point.y > frame.minY && point.y <= frame.maxY
        }
    }

    /// The screen with the largest area overlapping the window. nil if it overlaps none. Ties go to the earlier screen.
    public static func screen(mostlyCovering window: CGRect, in screens: [ScreenDescriptor]) -> ScreenDescriptor? {
        var best: (screen: ScreenDescriptor, area: CGFloat)?
        for screen in screens {
            let overlap = screen.frame.intersection(window)
            guard !overlap.isNull, !overlap.isEmpty else { continue }
            let area = overlap.width * overlap.height
            if best == nil || area > best!.area { best = (screen, area) }
        }
        return best?.screen
    }

    /// Converts a CGWindowList window position (primary display's top-left origin, y downwards) to AppKit coordinates (bottom-left origin, y upwards).
    /// primaryHeight: height of the primary display.
    public static func appKitRect(fromWindowBounds bounds: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: bounds.minX, y: primaryHeight - bounds.maxY, width: bounds.width, height: bounds.height)
    }
}
