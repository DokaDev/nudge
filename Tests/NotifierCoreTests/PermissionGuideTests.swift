import Foundation
import Testing
@testable import NotifierCore

@Suite("System notification permission guidance")
struct PermissionGuideTests {
    private typealias State = SystemNotificationPermissionState

    @Test("The settings window text, button name and task are right for each state")
    func presentation() {
        let cases: [(State, String, String, SystemNotificationSettingsAction)] = [
            (.notRequested, "Not requested", "Allow notifications…", .requestPermission),
            (.allowed, "Allowed", "Send Test", .sendTest),
            (.allowedAlerts, "Allowed (alerts)", "Send Test", .sendTest),
            (.allowedNoBanners, "Allowed (no banners)", "Send Test", .sendTest),
            (.provisional, "Allowed (delivered quietly)", "Send Test", .sendTest),
            (.denied, "Turned off in System Settings", "Show me how", .showGuide),
            (.unavailable, "Unavailable (not running as Nudge.app)", "Allow notifications…", .none),
            (.checking, "Checking…", "Allow notifications…", .none),
        ]
        for (state, status, button, action) in cases {
            let p = SystemNotificationPermissionRules.presentation(for: state)
            #expect(p.statusText == status, "\(state)")
            #expect(p.buttonTitle == button, "\(state)")
            #expect(p.action == action, "\(state)")
            #expect(p.buttonEnabled == (action != .none), "\(state)")
        }
    }

    @Test("Only permitted states are isGranted")
    func granted() {
        #expect(State.allowed.isGranted)
        #expect(State.allowedAlerts.isGranted)
        #expect(State.allowedNoBanners.isGranted)
        #expect(State.provisional.isGranted)
        #expect(!State.denied.isGranted)
        #expect(!State.notRequested.isGranted)
        #expect(!State.unavailable.isGranted)
        #expect(!State.checking.isGranted)
    }

    @Test("The guidance that follows from a request is offered only once, when not permitted")
    func offerOncePerLaunch() {
        #expect(SystemNotificationPermissionRules.shouldOfferGuide(after: .denied, alreadyOfferedThisLaunch: false))
        #expect(SystemNotificationPermissionRules.shouldOfferGuide(after: .notRequested, alreadyOfferedThisLaunch: false))
        #expect(!SystemNotificationPermissionRules.shouldOfferGuide(after: .denied, alreadyOfferedThisLaunch: true))
        #expect(!SystemNotificationPermissionRules.shouldOfferGuide(after: .allowed, alreadyOfferedThisLaunch: false))
        #expect(!SystemNotificationPermissionRules.shouldOfferGuide(after: .provisional, alreadyOfferedThisLaunch: false))
        // With no bundle, Nudge is not in System Settings, so guidance would be of no use.
        #expect(!SystemNotificationPermissionRules.shouldOfferGuide(after: .unavailable, alreadyOfferedThisLaunch: false))
        #expect(!SystemNotificationPermissionRules.shouldOfferGuide(after: .checking, alreadyOfferedThisLaunch: false))
        #expect(!SystemNotificationPermissionRules.shouldOfferGuide(after: .allowedNoBanners, alreadyOfferedThisLaunch: false))
    }

    @Test("If the permission request ends in an error and it has still not been asked, do not offer guidance (Nudge may not be in the System Settings list)")
    func noGuideAfterFailedRequest() {
        #expect(!SystemNotificationPermissionRules.shouldOfferGuide(after: .notRequested, alreadyOfferedThisLaunch: false,
                                                                    requestFailed: true))
        // A denial gets guidance regardless of the request error (Nudge is in the list).
        #expect(SystemNotificationPermissionRules.shouldOfferGuide(after: .denied, alreadyOfferedThisLaunch: false,
                                                                   requestFailed: true))
    }

    @Test("For the alert style ‘None’, it says that permission is granted but nothing appears on screen")
    func allowedNoBannersDetail() {
        let p = SystemNotificationPermissionRules.presentation(for: .allowedNoBanners)
        #expect(p.detailText?.contains("Banners or Alerts") == true)
    }

    @Test("Guide card: success when turned on, close after 3 minutes, wait until then")
    func timing() {
        #expect(PermissionGuideTiming.pollInterval == 1)
        #expect(PermissionGuideTiming.successHold == 1.5)
        #expect(PermissionGuideTiming.autoClose == 180)
        #expect(PermissionGuideTiming.step(elapsed: 0, state: .denied) == .keepWaiting)
        #expect(PermissionGuideTiming.step(elapsed: 179.9, state: .notRequested) == .keepWaiting)
        #expect(PermissionGuideTiming.step(elapsed: 180, state: .denied) == .close)
        #expect(PermissionGuideTiming.step(elapsed: 5, state: .allowed) == .showSuccess)
        #expect(PermissionGuideTiming.step(elapsed: 5, state: .allowedAlerts) == .showSuccess)
        // If the timeout and being turned on coincide, being turned on comes first.
        #expect(PermissionGuideTiming.step(elapsed: 200, state: .provisional) == .showSuccess)
    }
}
