import Foundation
import Testing
@testable import NotifierCore

@Suite("Icon name rules and selection")
struct IconCatalogueTests {
    @Test("Names that follow the rule", arguments: ["a", "0", "my-ci", "abc-123", "a-", String(repeating: "a", count: 32)])
    func validNames(name: String) {
        #expect(IconCatalogue.isValidName(name))
    }

    @Test("Names that break the rule", arguments: ["", "-a", "My", "a_b", "a.b", "a b", "é", "ǂ", String(repeating: "a", count: 33)])
    func invalidNames(name: String) {
        #expect(!IconCatalogue.isValidName(name))
    }

    @Test("User icon name check: empty, rule, clash with an app icon")
    func checkCustomName() {
        #expect(IconCatalogue.checkCustomName("") == .empty)
        #expect(IconCatalogue.checkCustomName("Sample") == .invalid)
        #expect(IconCatalogue.checkCustomName(" sample") == .invalid)
        #expect(IconCatalogue.checkCustomName("nudge") == .builtIn)
        // Other names are free for user icons.
        #expect(IconCatalogue.checkCustomName("example") == nil)
        #expect(IconCatalogue.checkCustomName("sample") == nil)
    }

    @Test("All app icon names follow the rule")
    func builtInsAreValid() {
        for icon in BuiltInIcon.allCases {
            #expect(IconCatalogue.isValidName(icon.rawValue))
            #expect(NotifyIcon(icon).builtIn == icon)
        }
    }

    @Test("From folder file names, count only those that follow the rule and do not clash with app icons")
    func customNamesFromFiles() {
        let names = IconCatalogue.customNames(fromFileStems: ["sample", "example", "nudge", "Bad", ".hidden", "ok-2", "a_b"])
        #expect(names == ["sample", "example", "ok-2"])
    }

    @Test("The only icon included in the app is nudge")
    func onlyNudgeIsBuiltIn() {
        #expect(BuiltInIcon.allCases == [.nudge])
        #expect(IconCatalogue.builtInNames == ["nudge"])
    }

    @Test("Selection: app icon > user icon > nudge and a warning")
    func resolve() {
        let custom: Set<String> = ["sample", "example"]
        #expect(IconCatalogue.resolve(requested: nil, customNames: custom) == .init(icon: .nudge))
        #expect(IconCatalogue.resolve(requested: "Nudge", customNames: []) == .init(icon: .nudge))
        #expect(IconCatalogue.resolve(requested: "ExAmple", customNames: custom) == .init(icon: NotifyIcon(rawValue: "example")))
        // An icon that is not in the folder (never added, or deleted) also gives nudge and a warning.
        #expect(IconCatalogue.resolve(requested: "app-1", customNames: custom)
            == .init(icon: .nudge, warning: "unknown icon 'app-1', used 'nudge'"))
        #expect(IconCatalogue.resolve(requested: "sample", customNames: custom) == .init(icon: NotifyIcon(rawValue: "sample")))
        #expect(IconCatalogue.resolve(requested: " Sample ", customNames: custom) == .init(icon: NotifyIcon(rawValue: "sample")))
        #expect(IconCatalogue.resolve(requested: "app-2", customNames: custom)
            == .init(icon: .nudge, warning: "unknown icon 'app-2', used 'nudge'"))
        #expect(IconCatalogue.resolve(requested: "app-2", customNames: [])
            == .init(icon: .nudge, warning: "unknown icon 'app-2', used 'nudge'"))
    }

    @Test("The value echoed back in the warning is cut at 40 characters")
    func longWarningIsTruncated() {
        let long = String(repeating: "x", count: 100)
        let warning = IconCatalogue.resolve(requested: long, customNames: []).warning
        #expect(warning == "unknown icon '\(String(repeating: "x", count: 40))...', used 'nudge'")
    }

    @Test("The response warning is attached at the top and existing fields are unchanged")
    func responseWarning() throws {
        let id = UUID()
        let single = ReceiveBatchResult(
            results: [ReceiveResult(id: id, disposition: .shown, style: .banner, count: 1, pending: 0)],
            usesStyles: false
        )
        let plain = single.apiResponse(warning: nil)
        #expect(plain == single.apiResponse)
        let warned = single.apiResponse(warning: "unknown icon 'x', used 'nudge'")
        #expect(warned.status == "shown" && warned.id == id.uuidString.lowercased())
        let json = try #require(String(data: HTTPResponse.json(.ok, warned).body, encoding: .utf8))
        #expect(json.contains(#""warning":"unknown icon 'x', used 'nudge'""#))
        #expect(!String(decoding: HTTPResponse.json(.ok, plain).body, as: UTF8.self).contains("warning"))

        let multi = ReceiveBatchResult(results: [
            ReceiveResult(id: id, disposition: .shown, style: .banner, count: 1, pending: 0),
            ReceiveResult(id: id, disposition: .queued, style: .cursor, count: 1, pending: 1),
        ], usesStyles: true).apiResponse(warning: "w")
        #expect(multi.warning == "w")
        #expect(multi.results?.count == 2)
        #expect(multi.results?.allSatisfy { $0.warning == nil } == true)
    }
}
