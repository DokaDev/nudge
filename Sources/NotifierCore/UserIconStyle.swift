import Foundation

/// How a user icon is drawn. Kept in <name>.json (sidecar) beside the PNG. The app handles reading and writing files.
///
/// Format: `{"style": "tile" | "fill", "tile": "dark" | "purple" | "orange" | "magenta" | "#RRGGBB", "scale": 0.2...1.0}`
/// - style tile: places the picture on a rounded tile, fitted in a box of size scale keeping its aspect ratio. fill: no tile, the picture fills the slot (app icon artwork).
/// - tile and scale default to dark and 0.64 if omitted. Not used by fill.
/// - Unknown keys are ignored. If a known key has a bad value, or it is not JSON, the whole sidecar is ignored and the default look (dark, 0.64) is drawn.
public struct UserIconStyle: Sendable, Equatable, Hashable {
    public enum Layout: String, Sendable, CaseIterable, Hashable {
        case tile
        case fill
    }

    /// Tile colour. Presets are two colours painted from top to bottom; #RRGGBB is a single colour.
    public enum Tile: Sendable, Equatable, Hashable {
        /// A dark solid. The default for user icons.
        case dark
        /// Nudge purple.
        case purple
        /// Orange (lighter at the top, #D97757 at the bottom).
        case orange
        /// AWS Developer Tools background colour #C925D1.
        case magenta
        case colour(RGB)

        public static let presets: [Tile] = [.dark, .purple, .orange, .magenta]

        public var storageValue: String {
            switch self {
            case .dark: return "dark"
            case .purple: return "purple"
            case .orange: return "orange"
            case .magenta: return "magenta"
            case .colour(let rgb): return rgb.hex
            }
        }

        public static func parse(_ raw: String) -> Tile? {
            switch raw.trimmingCharacters(in: .whitespaces).lowercased() {
            case "dark": return .dark
            case "purple": return .purple
            case "orange": return .orange
            case "magenta": return .magenta
            default: return RGB(hex: raw).map(Tile.colour)
            }
        }

        /// Top and bottom colours (sRGB, 0 to 1).
        public var gradient: (top: RGB.Components, bottom: RGB.Components) {
            switch self {
            case .dark:
                let c = RGB.Components(red: 0.10, green: 0.12, blue: 0.15)
                return (c, c)
            case .purple:
                return (RGB.Components(red: 0.47, green: 0.45, blue: 1.0), RGB.Components(red: 0.31, green: 0.25, blue: 0.86))
            case .orange:
                return (RGB.Components(red: 0.89, green: 0.54, blue: 0.41), RGB.Components(red: 0.85, green: 0.47, blue: 0.34))
            case .magenta:
                let c = RGB(red: 0xC9, green: 0x25, blue: 0xD1).components
                return (c, c)
            case .colour(let rgb):
                return (rgb.components, rgb.components)
            }
        }
    }

    /// A single #RRGGBB colour.
    public struct RGB: Sendable, Equatable, Hashable {
        public var red: UInt8
        public var green: UInt8
        public var blue: UInt8

        public struct Components: Sendable, Equatable, Hashable {
            public var red: Double
            public var green: Double
            public var blue: Double

            public init(red: Double, green: Double, blue: Double) {
                self.red = red
                self.green = green
                self.blue = blue
            }
        }

        public init(red: UInt8, green: UInt8, blue: UInt8) {
            self.red = red
            self.green = green
            self.blue = blue
        }

        /// Accepts only "#RRGGBB" (case ignored, surrounding spaces allowed).
        public init?(hex raw: String) {
            let text = raw.trimmingCharacters(in: .whitespaces)
            guard text.hasPrefix("#") else { return nil }
            let digits = text.dropFirst()
            guard digits.count == 6, digits.allSatisfy(\.isHexDigit), let value = UInt32(digits, radix: 16) else { return nil }
            red = UInt8((value >> 16) & 0xFF)
            green = UInt8((value >> 8) & 0xFF)
            blue = UInt8(value & 0xFF)
        }

        public var hex: String {
            String(format: "#%02X%02X%02X", UInt32(red), UInt32(green), UInt32(blue))
        }

        public var components: Components {
            Components(red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255)
        }
    }

    public var layout: Layout
    public var tile: Tile
    /// Size of the picture box relative to the tile width.
    public var scale: Double

    public static let defaultScale = 0.64
    public static let scaleRange: ClosedRange<Double> = 0.2...1.0
    /// Sidecars larger than this are not read.
    public static let maxSidecarBytes = 4_096
    /// The look when there is no sidecar or it is bad. 64% on a dark tile.
    public static let `default` = UserIconStyle(layout: .tile, tile: .dark, scale: defaultScale)

    public init(layout: Layout = .tile, tile: Tile = .dark, scale: Double = UserIconStyle.defaultScale) {
        self.layout = layout
        self.tile = tile
        self.scale = scale
    }

    /// Size of the picture box actually drawn. 1 for fill.
    public var effectiveScale: Double {
        layout == .fill ? 1.0 : scale
    }

    /// Reads a sidecar. nil if it is bad.
    public static func parse(_ data: Data) -> UserIconStyle? {
        guard data.count <= maxSidecarBytes,
              let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any]
        else { return nil }
        var style = UserIconStyle.default
        if let raw = dict["style"] {
            guard let text = raw as? String,
                  let layout = Layout(rawValue: text.trimmingCharacters(in: .whitespaces).lowercased())
            else { return nil }
            style.layout = layout
        }
        if let raw = dict["tile"] {
            guard let text = raw as? String, let tile = Tile.parse(text) else { return nil }
            style.tile = tile
        }
        if let raw = dict["scale"] {
            // JSONSerialization returns true/false as NSNumber too. Only numbers are accepted.
            guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            let value = number.doubleValue
            guard value.isFinite, scaleRange.contains(value) else { return nil }
            style.scale = value
        }
        return style
    }

    /// The default look if there is no sidecar (nil) or it is bad.
    public static func resolve(sidecar: Data?) -> UserIconStyle {
        sidecar.flatMap(parse) ?? .default
    }

    /// JSON to write as a sidecar. The key order is fixed so the same values give the same file.
    public func sidecarData() -> Data {
        var dict: [String: Any] = ["style": layout.rawValue]
        if layout == .tile {
            dict["tile"] = tile.storageValue
            // Putting a Double in as is produces things like 0.80000000000000004. Write it as a decimal to two places.
            dict["scale"] = NSDecimalNumber(string: String(format: "%.2f", scale), locale: Locale(identifier: "en_US_POSIX"))
        }
        let data = (try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys])) ?? Data("{}".utf8)
        return data + Data("\n".utf8)
    }
}
