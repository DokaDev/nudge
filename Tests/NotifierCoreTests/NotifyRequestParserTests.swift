import Foundation
import Testing
@testable import NotifierCore

@Suite("Request parsing and validation")
struct NotifyRequestParserTests {
    private func parse(_ json: String) -> Result<NotifyRequest, NotifyValidationError> {
        NotifyRequestParser.parse(Data(json.utf8))
    }

    @Test("ref is taken separately and rejected over 32 characters")
    func refField() throws {
        let request = try parse(#"{"title":"Sample notification","ref":"app-1"}"#).get()
        #expect(request.ref == "app-1")
        let long = String(repeating: "A", count: 33)
        #expect(parse("{\"title\":\"t\",\"ref\":\"\(long)\"}") == .failure(.refTooLong(33)))
        #expect(try parse(#"{"title":"t"}"#).get().ref == nil)
    }

    @Test("User icon names are accepted case-insensitively without a warning")
    func iconField() throws {
        let custom: Set<String> = ["example", "sample", "app-1", "demoicon"]
        #expect(try parse(#"{"title":"t"}"#).get().icon == .nudge)
        for (raw, name) in [("example", "example"), ("Example", "example"), ("sample", "sample"), ("SAMPLE", "sample"),
                            ("app-1", "app-1"), ("App-1", "app-1"), ("demoicon", "demoicon"), ("DemoIcon", "demoicon")] {
            let body = Data(#"{"title":"t","icon":"\#(raw)"}"#.utf8)
            let parsed = try NotifyRequestParser.parseWithWarning(body, customIcons: custom).get()
            #expect(parsed.request.icon == NotifyIcon(rawValue: name))
            #expect(parsed.warning == nil)
        }
    }

    @Test("An unknown icon is not rejected but gives nudge and a warning")
    func unknownIconFallsBack() throws {
        let parsed = try NotifyRequestParser.parseWithWarning(Data(#"{"title":"t","icon":"sample"}"#.utf8)).get()
        #expect(parsed.request.icon == .nudge)
        #expect(parsed.request.title == "t")
        #expect(parsed.warning == "unknown icon 'sample', used 'nudge'")
        // parse, which discards warnings, succeeds too.
        #expect(try parse(#"{"title":"t","icon":"sample"}"#).get().icon == .nudge)
    }

    @Test("An icon that breaks the naming rule also gives nudge and a warning", arguments: ["-x", "a_b", "é", "a b", String(repeating: "a", count: 33)])
    func malformedIconFallsBack(icon: String) throws {
        let body = try JSONSerialization.data(withJSONObject: ["title": "t", "icon": icon])
        let parsed = try NotifyRequestParser.parseWithWarning(body, customIcons: [icon]).get()
        #expect(parsed.request.icon == .nudge)
        #expect(parsed.warning != nil)
    }

    @Test("A user icon name works only when it is in the list the app passes, case-insensitively")
    func customIcon() throws {
        let custom: Set<String> = ["app-1", "sample"]
        let parsed = try NotifyRequestParser.parseWithWarning(Data(#"{"title":"t","icon":"App-1"}"#.utf8), customIcons: custom).get()
        #expect(parsed.request.icon == NotifyIcon(rawValue: "app-1"))
        #expect(parsed.request.icon.builtIn == nil)
        #expect(parsed.warning == nil)
        // A deleted icon (not in the list) becomes nudge
        let removed = try NotifyRequestParser.parseWithWarning(Data(#"{"title":"t","icon":"app-1"}"#.utf8), customIcons: ["sample"]).get()
        #expect(removed.request.icon == .nudge)
        #expect(removed.warning == "unknown icon 'app-1', used 'nudge'")
    }

    @Test("A non-string icon is rejected as at present; null and blank values give nudge")
    func iconTypeStillValidated() throws {
        #expect(parse(#"{"title":"t","icon":3}"#) == .failure(.wrongType(field: "icon")))
        #expect(parse(#"{"title":"t","icon":["sample"]}"#) == .failure(.wrongType(field: "icon")))
        let nullIcon = try NotifyRequestParser.parseWithWarning(Data(#"{"title":"t","icon":null}"#.utf8)).get()
        #expect(nullIcon.request.icon == .nudge && nullIcon.warning == nil)
        let blank = try NotifyRequestParser.parseWithWarning(Data(#"{"title":"t","icon":"  "}"#.utf8)).get()
        #expect(blank.request.icon == .nudge && blank.warning == nil)
    }

    @Test("Other validation is unchanged: even with an unknown icon, other errors give 400")
    func otherValidationUnchanged() {
        #expect(parse(#"{"title":"t","icon":"sample","kind":"weird"}"#) == .failure(.invalidKind("weird")))
    }

    @Test("A short icon name allows any case and surrounding whitespace", arguments: ["ex", "Ex", "EX", " ex "])
    func shortIcon(icon: String) throws {
        let request = try NotifyRequestParser.parse(Data(#"{"title":"Sample notification","icon":"\#(icon)"}"#.utf8), customIcons: ["ex"]).get()
        #expect(request.icon == NotifyIcon(rawValue: "ex"))
        #expect(request.icon.rawValue == "ex")
    }

    @Test("With only a title, kind is info and the rest are nil")
    func minimal() throws {
        let request = try parse(#"{"title":"Hello 👋"}"#).get()
        #expect(request.title == "Hello 👋")
        #expect(request.kind == .info)
        #expect(request.body == nil)
        #expect(request.style == nil)
        #expect(request.url == nil)
        #expect(request.key == nil)
        #expect(request.source == nil)
    }

    @Test("All fields")
    func allFields() throws {
        let json = #"""
        {"title":"Sample notification","body":"Example app-12","kind":"action","style":"cursor",
         "url":"https://example.com/items/app-12","key":"app-12","source":"example"}
        """#
        let request = try parse(json).get()
        #expect(request.kind == .action)
        #expect(request.style == .cursor)
        #expect(request.url?.absoluteString == "https://example.com/items/app-12")
        #expect(request.key == "app-12")
        #expect(request.source == "example")
        #expect(request.body == "Example app-12")
    }

    @Test("Rejected if the title is missing, empty or not a string")
    func missingTitle() {
        #expect(parse(#"{}"#) == .failure(.missingTitle))
        #expect(parse(#"{"title":"   "}"#) == .failure(.missingTitle))
        #expect(parse(#"{"title":null}"#) == .failure(.missingTitle))
        #expect(parse(#"{"title":3}"#) == .failure(.wrongType(field: "title")))
    }

    @Test("Boundaries of 120 characters for the title and 500 for the body")
    func lengthLimits() {
        let title120 = String(repeating: "€", count: 120)
        let title121 = String(repeating: "€", count: 121)
        #expect((try? parse(#"{"title":"\#(title120)"}"#).get())?.title == title120)
        #expect(parse(#"{"title":"\#(title121)"}"#) == .failure(.titleTooLong(121)))

        let body500 = String(repeating: "a", count: 500)
        let body501 = String(repeating: "a", count: 501)
        #expect((try? parse(#"{"title":"t","body":"\#(body500)"}"#).get())?.body == body500)
        #expect(parse(#"{"title":"t","body":"\#(body501)"}"#) == .failure(.bodyTooLong(501)))
    }

    @Test("kind and style take only set values, case-insensitively")
    func enums() throws {
        #expect(try parse(#"{"title":"t","kind":"FAILURE"}"#).get().kind == .failure)
        #expect(try parse(#"{"title":"t","style":"Banner"}"#).get().style == .banner)
        #expect(parse(#"{"title":"t","kind":"urgent"}"#) == .failure(.invalidKind("urgent")))
        #expect(parse(#"{"title":"t","style":"popup"}"#) == .failure(.invalidStyle("popup")))
        #expect(parse(#"{"title":"t","kind":1}"#) == .failure(.wrongType(field: "kind")))
    }

    @Test("url keeps only http/https and ignores the rest")
    func urlSanitising() throws {
        #expect(try parse(#"{"title":"t","url":"http://localhost:8080/x"}"#).get().url != nil)
        #expect(try parse(#"{"title":"t","url":"javascript:alert(1)"}"#).get().url == nil)
        #expect(try parse(#"{"title":"t","url":"file:///etc/passwd"}"#).get().url == nil)
        #expect(try parse(#"{"title":"t","url":"not a url"}"#).get().url == nil)
        #expect(try parse(#"{"title":"t","url":"https://"}"#).get().url == nil)
    }

    @Test("An empty key and null optional fields count as absent")
    func emptyOptionals() throws {
        let request = try parse(#"{"title":"t","key":"  ","body":null,"source":""}"#).get()
        #expect(request.key == nil)
        #expect(request.body == nil)
        #expect(request.source == nil)
    }

    @Test("Rejected if not JSON or not an object")
    func invalidJSON() {
        #expect(parse("not json") == .failure(.invalidJSON))
        #expect(parse(#"["title"]"#) == .failure(.notAnObject))
    }
}

@Suite("Choosing the display from the kind")
struct DisplayRoutingTests {
    @Test("action and failure use a banner / done and info use the cursor", arguments: [
        (NotifyKind.action, DisplayStyle.banner),
        (.failure, .banner),
        (.done, .cursor),
        (.info, .cursor),
    ])
    func defaultRouting(kind: NotifyKind, expected: DisplayStyle) {
        #expect(DisplayRouting.style(kind: kind, explicit: nil) == expected)
    }

    @Test("If style is given, follow it")
    func explicitWins() {
        #expect(DisplayRouting.style(kind: .action, explicit: .cursor) == .cursor)
        #expect(DisplayRouting.style(kind: .done, explicit: .banner) == .banner)
    }

    @Test("Time before disappearing automatically")
    func dismissIntervals() {
        #expect(DisplayRouting.autoDismissInterval(kind: .action, style: .banner) == 30)
        #expect(DisplayRouting.autoDismissInterval(kind: .failure, style: .banner) == 20)
        #expect(DisplayRouting.autoDismissInterval(kind: .done, style: .cursor) == 4)
        #expect(DisplayRouting.autoDismissInterval(kind: .action, style: .cursor) == 4)
    }
}
