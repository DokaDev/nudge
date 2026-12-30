import Foundation
import Testing
@testable import NotifierCore

@Suite("System notifications (system in styles)")
struct SystemNotificationTests {
    private func parse(_ json: String) -> Result<NotifyRequest, NotifyValidationError> {
        NotifyRequestParser.parse(Data(json.utf8))
    }

    // MARK: Reading requests

    @Test("Accepts system in styles and style")
    func parsesSystem() throws {
        #expect(try parse(#"{"title":"t","styles":["system"]}"#).get().resolvedStyles == [.system])
        #expect(try parse(#"{"title":"t","styles":["banner","SYSTEM","system"]}"#).get().resolvedStyles == [.banner, .system])
        #expect(try parse(#"{"title":"t","styles":["cursor","system"]}"#).get().resolvedStyles == [.cursor, .system])
        #expect(try parse(#"{"title":"t","style":"system"}"#).get().resolvedStyles == [.system])
        #expect(parse(#"{"title":"t","styles":["systems"]}"#) == .failure(.invalidStyles))
        #expect(parse(#"{"title":"t","style":"notification"}"#) == .failure(.invalidStyle("notification")))
    }

    @Test("system does not block durationMs: 0 (only cursor does)")
    func persistentSystem() throws {
        #expect(try parse(#"{"title":"t","styles":["system"],"durationMs":0}"#).get().durationMs == 0)
        #expect(parse(#"{"title":"t","styles":["system","cursor"],"durationMs":0}"#) == .failure(.persistentCursor))
        let request = try parse(#"{"title":"t","styles":["system"],"durationMs":5000}"#).get()
        #expect(request.autoDismissInterval(for: .system) == nil)
    }

    @Test("A question is accepted with system alone or with a banner, and cursor alone is rejected")
    func questionStyles() throws {
        let systemOnly = try parse(#"{"title":"q","buttons":"yesNo","styles":["system"]}"#).get()
        #expect(systemOnly.resolvedStyles == [.system])
        #expect(systemOnly.question?.buttons.count == 2)
        #expect(try parse(#"{"title":"q","buttons":"ok","style":"system"}"#).get().resolvedStyles == [.system])
        #expect(try parse(#"{"title":"q","buttons":"ok","styles":["banner","system"]}"#).get().resolvedStyles == [.banner, .system])
        #expect(try parse(#"{"title":"q","buttons":"ok","styles":["cursor","system"]}"#).get().resolvedStyles == [.cursor, .system])
        #expect(parse(#"{"title":"q","buttons":"ok","styles":["cursor"]}"#) == .failure(.questionCursorOnly))
    }

    // MARK: Substitution when there is no bundle

    @Test("Unchanged if it can be sent, and unchanged if system was not chosen")
    func adaptUnchanged() throws {
        let system = try parse(#"{"title":"t","styles":["system"]}"#).get()
        let kept = SystemNotificationRules.adapt(system, availability: .available)
        #expect(kept.request == system)
        #expect(kept.warning == nil)
        let banner = try parse(#"{"title":"t","styles":["banner"]}"#).get()
        #expect(SystemNotificationRules.adapt(banner, availability: .notBundled).request == banner)
        #expect(SystemNotificationRules.adapt(banner, availability: .notBundled).warning == nil)
        let legacy = try parse(#"{"title":"t","kind":"failure"}"#).get()
        #expect(SystemNotificationRules.adapt(legacy, availability: .denied).warning == nil)
    }

    @Test("Without a bundle, a system-only request becomes a banner; if mixed, only system is removed. A warning is attached")
    func adaptFallback() throws {
        let only = SystemNotificationRules.adapt(try parse(#"{"title":"t","styles":["system"]}"#).get(), availability: .notBundled)
        #expect(only.request.resolvedStyles == [.banner])
        #expect(only.request.styles == [.banner])
        #expect(only.warning == "system notifications need Nudge.app")

        let mixed = SystemNotificationRules.adapt(try parse(#"{"title":"t","styles":["cursor","system"]}"#).get(), availability: .notBundled)
        #expect(mixed.request.resolvedStyles == [.cursor])
        #expect(mixed.warning == SystemNotificationAvailability.notBundledWarning)

        let single = SystemNotificationRules.adapt(try parse(#"{"title":"t","style":"system"}"#).get(), availability: .notBundled)
        #expect(single.request.style == .banner)
        #expect(single.request.resolvedStyles == [.banner])

        let question = SystemNotificationRules.adapt(try parse(#"{"title":"q","buttons":"ok","styles":["system"]}"#).get(), availability: .notBundled)
        #expect(question.request.resolvedStyles == [.banner])
        #expect(question.request.question != nil)
    }

    @Test("If permission is off, the same substitution is made with a different warning")
    func adaptDenied() throws {
        let denied = SystemNotificationRules.adapt(try parse(#"{"title":"t","styles":["banner","system"]}"#).get(), availability: .denied)
        #expect(denied.request.resolvedStyles == [.banner])
        #expect(denied.warning == SystemNotificationAvailability.deniedWarning)
    }

    @Test("The substitution warning is attached to the top-level warning along with the parser warning")
    func warningInResponse() {
        let result = ReceiveBatchResult(
            results: [ReceiveResult(id: UUID(), disposition: .shown, style: .banner, count: 1, pending: 0, placement: .feed)],
            usesStyles: true,
            warning: SystemNotificationAvailability.notBundledWarning
        )
        #expect(result.apiResponse(warning: nil).warning == "system notifications need Nudge.app")
        #expect(result.apiResponse(warning: "icon x missing").warning == "icon x missing; system notifications need Nudge.app")
        let plain = ReceiveBatchResult(results: [], usesStyles: true)
        #expect(plain.apiResponse(warning: nil).warning == nil)
    }

    @Test("A system result goes out with placement system")
    func systemPlacement() throws {
        let result = ReceiveResult(id: UUID(), disposition: .shown, style: .system, count: 1, pending: 0, placement: .system)
        let data = try JSONEncoder().encode(result.apiResponse)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["style"] as? String == "system")
        #expect(object["placement"] as? String == "system")
    }

    @Test("system is in capabilities only when bundled")
    func capabilities() {
        #expect(!AppConfig.capabilities(systemNotifications: false).contains("system"))
        #expect(AppConfig.capabilities(systemNotifications: true).contains("system"))
        #expect(AppConfig.capabilities(systemNotifications: false) == AppConfig.capabilities)
    }

    // MARK: Kind mapping

    @Test("Interruption level and sound for each kind")
    func kindMapping() {
        #expect(SystemNotificationRules.interruption(for: .failure, timeSensitiveAllowed: true) == .timeSensitive)
        #expect(SystemNotificationRules.interruption(for: .action, timeSensitiveAllowed: true) == .timeSensitive)
        #expect(SystemNotificationRules.interruption(for: .failure, timeSensitiveAllowed: false) == .active)
        #expect(SystemNotificationRules.interruption(for: .action, timeSensitiveAllowed: false) == .active)
        #expect(SystemNotificationRules.interruption(for: .done, timeSensitiveAllowed: true) == .active)
        #expect(SystemNotificationRules.interruption(for: .info, timeSensitiveAllowed: true) == .active)
        #expect(SystemNotificationRules.playsSound(for: .failure))
        #expect(SystemNotificationRules.playsSound(for: .action))
        #expect(!SystemNotificationRules.playsSound(for: .done))
        #expect(!SystemNotificationRules.playsSound(for: .info))
    }

    @Test("The subtitle is ref, otherwise source and host")
    func subtitle() {
        #expect(SystemNotificationRules.subtitle(for: NotifyRequest(title: "t", source: "ci", ref: "app-1", host: "box")) == "app-1")
        #expect(SystemNotificationRules.subtitle(for: NotifyRequest(title: "t", source: "ci", host: "box")) == "ci (box)")
        #expect(SystemNotificationRules.subtitle(for: NotifyRequest(title: "t", source: "ci")) == "ci")
        #expect(SystemNotificationRules.subtitle(for: NotifyRequest(title: "t", host: "box")) == "box")
        #expect(SystemNotificationRules.subtitle(for: NotifyRequest(title: "t")) == nil)
    }

    @Test("The grouping is group, otherwise source and host, and nudge if there is neither")
    func threadIdentifier() {
        #expect(SystemNotificationRules.threadIdentifier(for: NotifyRequest(title: "t", source: "ci", group: "example")) == "group:example")
        #expect(SystemNotificationRules.threadIdentifier(for: NotifyRequest(title: "t", source: "ci", host: "box")) == "source:ci@box")
        #expect(SystemNotificationRules.threadIdentifier(for: NotifyRequest(title: "t", source: "ci")) == "source:ci@local")
        #expect(SystemNotificationRules.threadIdentifier(for: NotifyRequest(title: "t", host: "box")) == "host:box")
        #expect(SystemNotificationRules.threadIdentifier(for: NotifyRequest(title: "t")) == "nudge")
        // Questions go in the same group too (the banner's burst grouping does not group questions).
        let question = NotifyRequest(title: "q", source: "ci", question: QuestionSpec(buttons: QuestionButtonPreset.ok.buttons))
        #expect(question.groupingKey == nil)
        #expect(SystemNotificationRules.threadIdentifier(for: question) == "source:ci@local")
    }

    @Test("The same key gives the same identifier; with no key, or for a question, it is the id")
    func identifiers() {
        let id = UUID()
        #expect(SystemNotificationRules.identifier(for: NotifyRequest(title: "t", key: "build"), id: id) == "key:build")
        #expect(SystemNotificationRules.identifier(for: NotifyRequest(title: "t"), id: id) == id.uuidString.lowercased())
        let question = NotifyRequest(title: "q", key: "build", question: QuestionSpec(buttons: QuestionButtonPreset.ok.buttons))
        #expect(SystemNotificationRules.identifier(for: question, id: id) == SystemNotificationRules.identifier(forID: id))
    }

    // MARK: Question categories

    @Test("Question buttons become actions in the same order, preserving destructive")
    func categoryActions() {
        let spec = QuestionSpec(buttons: [
            QuestionButton(id: "start", label: "Start", role: .default),
            QuestionButton(id: "wipe", label: "Wipe", role: .destructive),
            QuestionButton(id: "later", label: "Later"),
        ])
        let category = SystemNotificationRules.category(for: spec)
        #expect(category.actions.map(\.identifier) == ["nudge.button.start", "nudge.button.wipe", "nudge.button.later"])
        #expect(category.actions.map(\.title) == ["Start", "Wipe", "Later"])
        #expect(category.actions.map(\.destructive) == [false, true, false])
        #expect(category.identifier.hasPrefix("nudge.question."))
    }

    @Test("The same set of buttons gives the same category, a different set a different one")
    func categoryIdentity() {
        let yesNo = SystemNotificationRules.category(for: QuestionSpec(buttons: QuestionButtonPreset.yesNo.buttons))
        #expect(yesNo == SystemNotificationRules.category(for: QuestionSpec(buttons: QuestionButtonPreset.yesNo.buttons, expiresInMs: 5_000)))
        #expect(yesNo.identifier != SystemNotificationRules.category(for: QuestionSpec(buttons: QuestionButtonPreset.okCancel.buttons)).identifier)
        let relabelled = QuestionSpec(buttons: [QuestionButton(id: "yes", label: "Sure", role: .default),
                                               QuestionButton(id: "no", label: "No", role: .cancel)])
        #expect(yesNo.identifier != SystemNotificationRules.category(for: relabelled).identifier)
        // The value must not change between runs (Swift hashValue is not used).
        #expect(SystemNotificationRules.stableHash("abc") == "e71fa2190541574b")
    }

    @Test("At most 4 actions")
    func categoryCap() {
        let buttons = (1...5).map { QuestionButton(id: "b\($0)", label: "B\($0)") }
        #expect(SystemNotificationRules.category(for: QuestionSpec(buttons: buttons)).actions.count == 4)
    }

    @Test("Preset button categories are one per preset and match the categories questions use")
    func presetCategories() {
        let presets = SystemNotificationRules.presetCategories
        #expect(presets.count == QuestionButtonPreset.allCases.count)
        #expect(Set(presets.map(\.identifier)).count == presets.count)
        let yesNo = SystemNotificationRules.category(for: QuestionSpec(buttons: QuestionButtonPreset.yesNo.buttons))
        #expect(presets.contains(yesNo))
    }

    // MARK: Falling back to a banner when sending fails

    @Test("If a system notification cannot be sent: a question falls back to a banner only while it is open and has no card; others only if system alone was chosen")
    func bannerFallbackAfterFailedDelivery() {
        // Question
        #expect(SystemNotificationRules.needsBannerFallback(otherStyles: [], isQuestion: true, questionOpen: true, hasLiveCard: false))
        #expect(!SystemNotificationRules.needsBannerFallback(otherStyles: [.banner], isQuestion: true, questionOpen: true, hasLiveCard: true))
        #expect(!SystemNotificationRules.needsBannerFallback(otherStyles: [], isQuestion: true, questionOpen: false, hasLiveCard: false))
        // Even if cursor was also chosen, a cursor toast cannot be answered, so show a card.
        #expect(SystemNotificationRules.needsBannerFallback(otherStyles: [.cursor], isQuestion: true, questionOpen: true, hasLiveCard: false))
        // Ordinary notification
        #expect(SystemNotificationRules.needsBannerFallback(otherStyles: [], isQuestion: false, questionOpen: false, hasLiveCard: false))
        #expect(!SystemNotificationRules.needsBannerFallback(otherStyles: [.cursor], isQuestion: false, questionOpen: false, hasLiveCard: false))
        #expect(!SystemNotificationRules.needsBannerFallback(otherStyles: [.banner], isQuestion: false, questionOpen: false, hasLiveCard: false))
    }

    @Test("Extracts the button id from the action identifier")
    func buttonIDFromAction() {
        #expect(SystemNotificationRules.buttonID(fromActionIdentifier: "nudge.button.yes") == "yes")
        #expect(SystemNotificationRules.buttonID(fromActionIdentifier: "nudge.button.") == nil)
        #expect(SystemNotificationRules.buttonID(fromActionIdentifier: "com.apple.UNNotificationDefaultActionIdentifier") == nil)
    }

    @Test("Plan: a category and question id for a question, none for an ordinary notification")
    func plan() throws {
        let id = UUID()
        let request = try parse(#"{"title":"Example?","body":"sample","kind":"action","buttons":"yesNo","styles":["system"],"source":"ci","url":"https://example.com/run/1","icon":"nudge"}"#).get()
        let plan = SystemNotificationRules.plan(for: request, id: id, timeSensitiveAllowed: false)
        #expect(plan.identifier == id.uuidString.lowercased())
        #expect(plan.title == "Example?")
        #expect(plan.body == "sample")
        #expect(plan.subtitle == "ci")
        #expect(plan.threadIdentifier == "source:ci@local")
        #expect(plan.interruption == .active)
        #expect(plan.playsSound)
        #expect(plan.questionID == id)
        #expect(plan.category?.actions.map(\.identifier) == ["nudge.button.yes", "nudge.button.no"])
        #expect(plan.url?.absoluteString == "https://example.com/run/1")
        #expect(plan.icon == .nudge)

        let done = SystemNotificationRules.plan(for: NotifyRequest(title: "Built", kind: .done, key: "build"), id: id,
                                                timeSensitiveAllowed: true)
        #expect(done.identifier == "key:build")
        #expect(done.questionID == nil)
        #expect(done.category == nil)
        #expect(done.interruption == .active)
        #expect(!done.playsSound)
    }

    // MARK: Migrating settings and detecting the bundle

    @Test("Old domain keys are moved only once, and only those the new side lacks")
    func legacyMigration() {
        #expect(LegacyDefaultsMigration.keysToCopy(legacyKeys: ["doNotDisturb", "NSStatusItem Preferred Position Item-0"],
                                                   existingKeys: [], alreadyMigrated: false)
                == ["NSStatusItem Preferred Position Item-0", "doNotDisturb"])
        #expect(LegacyDefaultsMigration.keysToCopy(legacyKeys: ["doNotDisturb", "port"], existingKeys: ["port"], alreadyMigrated: false)
                == ["doNotDisturb"])
        #expect(LegacyDefaultsMigration.keysToCopy(legacyKeys: ["doNotDisturb"], existingKeys: [], alreadyMigrated: true).isEmpty)
        #expect(LegacyDefaultsMigration.keysToCopy(legacyKeys: [LegacyDefaultsMigration.markerKey], existingKeys: [],
                                                   alreadyMigrated: false).isEmpty)
    }

    @Test("Detecting an app bundle")
    func bundleDetection() {
        #expect(AppBundleDetection.isAppBundle(bundlePath: "/x/build/Nudge.app", bundleIdentifier: "uk.dokalab.nudge"))
        #expect(!AppBundleDetection.isAppBundle(bundlePath: "/x/.build/release", bundleIdentifier: nil))
        #expect(!AppBundleDetection.isAppBundle(bundlePath: "/x/.build/release", bundleIdentifier: "uk.dokalab.nudge"))
        #expect(!AppBundleDetection.isAppBundle(bundlePath: "/x/build/Nudge.app", bundleIdentifier: nil))
    }
}
