import Foundation
import Testing
@testable import NotifierCore

@Suite("User icon sidecars")
struct UserIconStyleTests {
    private func parse(_ json: String) -> UserIconStyle? {
        UserIconStyle.parse(Data(json.utf8))
    }

    @Test("Without a sidecar, the default style: 64% on a dark tile")
    func missingSidecarIsDefault() {
        let style = UserIconStyle.resolve(sidecar: nil)
        #expect(style == .default)
        #expect(style.layout == .tile && style.tile == .dark && style.scale == 0.64)
    }

    @Test("An empty object is the default style; keys override one at a time")
    func partialSidecar() {
        #expect(parse("{}") == .default)
        #expect(parse(#"{"tile":"orange"}"#) == UserIconStyle(tile: .orange))
        #expect(parse(#"{"scale":0.8}"#) == UserIconStyle(scale: 0.8))
        #expect(parse(#"{"style":"fill"}"#) == UserIconStyle(layout: .fill))
        #expect(parse(#"{"style":" Tile ","tile":"MAGENTA","scale":1}"#) == UserIconStyle(tile: .magenta, scale: 1.0))
    }

    @Test("#RRGGBB tile colour", arguments: ["#1a2B3c", " #1A2B3C "])
    func hexTile(raw: String) throws {
        let style = try #require(parse("{\"tile\":\"\(raw)\"}"))
        #expect(style.tile == .colour(.init(red: 0x1A, green: 0x2B, blue: 0x3C)))
        #expect(style.tile.storageValue == "#1A2B3C")
    }

    @Test("A wrong sidecar is nil, and resolve gives the default style", arguments: [
        "", "not json", "[]", "\"tile\"",
        #"{"style":"round"}"#, #"{"style":1}"#,
        #"{"tile":"blue"}"#, ##"{"tile":"#12345"}"##, ##"{"tile":"#GGGGGG"}"##, #"{"tile":"123456"}"#, #"{"tile":7}"#,
        #"{"scale":0}"#, #"{"scale":1.5}"#, #"{"scale":0.1}"#, #"{"scale":"0.8"}"#, #"{"scale":true}"#,
    ])
    func invalidSidecar(json: String) {
        #expect(parse(json) == nil)
        #expect(UserIconStyle.resolve(sidecar: Data(json.utf8)) == .default)
    }

    @Test("Unknown keys are ignored")
    func unknownKeysIgnored() {
        #expect(parse(#"{"style":"tile","note":"hi","tile":"purple"}"#) == UserIconStyle(tile: .purple))
    }

    @Test("A sidecar that is too large is not read")
    func oversizedSidecar() {
        let padding = String(repeating: " ", count: UserIconStyle.maxSidecarBytes)
        #expect(parse("{\"tile\":\"orange\"}" + padding) == nil)
    }

    @Test("Writing and reading back gives the same value", arguments: [
        UserIconStyle.default,
        UserIconStyle(tile: .orange, scale: 0.64),
        UserIconStyle(tile: .magenta, scale: 0.8),
        UserIconStyle(tile: .purple, scale: 1.0),
        UserIconStyle(tile: .colour(.init(red: 1, green: 2, blue: 255)), scale: 0.5),
        UserIconStyle(layout: .fill),
    ])
    func roundTrip(style: UserIconStyle) throws {
        let data = style.sidecarData()
        let parsed = try #require(UserIconStyle.parse(data))
        if style.layout == .fill {
            #expect(parsed.layout == .fill)
        } else {
            #expect(parsed == style)
        }
    }

    @Test("Sidecar JSON shape")
    func sidecarJSON() {
        #expect(String(decoding: UserIconStyle(tile: .magenta, scale: 0.8).sidecarData(), as: UTF8.self)
            == "{\"scale\":0.8,\"style\":\"tile\",\"tile\":\"magenta\"}\n")
        #expect(String(decoding: UserIconStyle(layout: .fill).sidecarData(), as: UTF8.self) == "{\"style\":\"fill\"}\n")
    }

    @Test("fill is 100% without a tile; tile keeps scale as it is")
    func effectiveScale() {
        #expect(UserIconStyle(layout: .fill, scale: 0.64).effectiveScale == 1.0)
        #expect(UserIconStyle(tile: .dark, scale: 0.8).effectiveScale == 0.8)
    }

    @Test("Tile colours have the expected values")
    func tileColours() {
        let dark = UserIconStyle.Tile.dark.gradient
        #expect(dark.top == .init(red: 0.10, green: 0.12, blue: 0.15) && dark.bottom == dark.top)
        let purple = UserIconStyle.Tile.purple.gradient
        #expect(purple.top == .init(red: 0.47, green: 0.45, blue: 1.0))
        #expect(purple.bottom == .init(red: 0.31, green: 0.25, blue: 0.86))
        let orange = UserIconStyle.Tile.orange.gradient
        #expect(orange.top == .init(red: 0.89, green: 0.54, blue: 0.41))
        #expect(orange.bottom == .init(red: 0.85, green: 0.47, blue: 0.34))
        let magenta = UserIconStyle.Tile.magenta.gradient
        let expected = UserIconStyle.RGB.Components(red: 201.0 / 255.0, green: 37.0 / 255.0, blue: 209.0 / 255.0)
        #expect(magenta.top == expected)
        #expect(UserIconStyle.RGB(hex: "#C925D1")?.components == expected)
    }
}
