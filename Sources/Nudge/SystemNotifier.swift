import AppKit
import Observation
import UserNotifications
import NotifierCore

/// System notification permission state. Shown in General in the settings window.
enum SystemNotificationAuthorization: Equatable {
    /// Cannot be used, as this is an executable without a bundle.
    case unavailable
    /// Not read yet (just after launch).
    case unknown
    case notDetermined
    case denied
    case authorized
    case provisional

    /// The state seen by the settings window and guide card. alertStyle is the notification style in System Settings (none, banner, alert).
    func permissionState(alertStyle: UNAlertStyle) -> SystemNotificationPermissionState {
        switch self {
        case .unavailable: return .unavailable
        case .unknown: return .checking
        case .notDetermined: return .notRequested
        case .denied: return .denied
        case .authorized:
            switch alertStyle {
            case .alert: return .allowedAlerts
            case .none: return .allowedNoBanners
            default: return .allowed
            }
        case .provisional: return .provisional
        }
    }

    /// Whether system can be sent when an HTTP request arrives.
    var availability: SystemNotificationAvailability {
        switch self {
        case .unavailable: return .notBundled
        case .denied: return .denied
        case .unknown, .notDetermined, .authorized, .provisional: return .available
        }
    }
}

/// The sender of system notifications. Pure rules (SystemNotificationRules) live in Core; only UserNotifications is handled here.
/// Tests and runs without a bundle use UnavailableSystemNotifier.
@MainActor
protocol SystemNotifying: AnyObject {
    var authorization: SystemNotificationAuthorization { get }
    /// The state that picks the settings window text and button (SystemNotificationPermissionRules).
    var permissionState: SystemNotificationPermissionState { get }
    /// When the permission changes (redraws the settings window).
    var onAuthorizationChange: (() -> Void)? { get set }
    /// When a button on a question notification is pressed. (question id, button id)
    var onAnswer: ((UUID, String) -> Void)? { get set }
    /// Sends. If there is no permission (denied, turned off in System Settings) or sending fails, calls onFailure on the main actor.
    /// A question withdrawn by remove before that is neither sent nor reported through onFailure.
    func deliver(_ request: NotifyRequest, id: UUID, onFailure: @escaping @MainActor () -> Void)
    /// Removes a sent notification from Notification Centre (when the question ended elsewhere).
    func remove(identifier: String)
    func refreshAuthorization()
    /// The settings window button. If not yet asked, asks; if denied or off, opens the Nudge notification screen in System Settings and shows the guide card.
    /// If on, sends a test notification.
    func requestAuthorizationFromSettings()
    /// When a system request was turned into a banner because permission is already off. The first time in this run, guide to System Settings.
    func offerPermissionGuideIfNeeded()
}

/// A placeholder used by the executable without a bundle. Sends nothing (requests already arrive turned into banners by the Core rules).
@MainActor
final class UnavailableSystemNotifier: SystemNotifying {
    let authorization = SystemNotificationAuthorization.unavailable
    let permissionState = SystemNotificationPermissionState.unavailable
    var onAuthorizationChange: (() -> Void)?
    var onAnswer: ((UUID, String) -> Void)?
    func deliver(_ request: NotifyRequest, id: UUID, onFailure: @escaping @MainActor () -> Void) {
        Log.error("Cannot send system notification (no bundle): \(request.title)")
        Task { @MainActor in onFailure() }
    }
    func remove(identifier: String) {}
    func refreshAuthorization() {}
    func requestAuthorizationFromSettings() {}
    func offerPermissionGuideIfNeeded() {}
}

/// The sender using UNUserNotificationCenter. Created only when running as Nudge.app (UNUserNotificationCenter crashes without a bundle).
@MainActor
final class UserNotificationCenterNotifier: NSObject, SystemNotifying {
    private static let systemSettingsURL = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=uk.dokalab.nudge")

    /// Changed only in apply. When it changes (including the alert style), onAuthorizationChange is called.
    private(set) var authorization: SystemNotificationAuthorization = .unknown
    private var timeSensitiveAllowed = false
    /// The notification style in System Settings (none, banner, alert).
    private var alertStyle: UNAlertStyle = .banner
    var permissionState: SystemNotificationPermissionState { authorization.permissionState(alertStyle: alertStyle) }
    /// Whether the last permission request ended in an error (a bundle with a broken signature, etc.). Then Nudge may be missing from the System Settings list, so no guidance is given.
    private var lastAuthorizationRequestFailed = false
    /// Whether the guide card has been shown in this run. Guidance arising from a system notification request is shown only once.
    private var guideOfferedThisLaunch = false
    private lazy var guide = PermissionGuideController(
        readState: { [weak self] in await self?.readPermissionState() ?? .denied },
        openSettings: { [weak self] in self?.openSystemSettings() },
        onGranted: { [weak self] in self?.refreshAuthorization() }
    )
    var onAuthorizationChange: (() -> Void)?
    var onAnswer: ((UUID, String) -> Void)?

    private let centre = UNUserNotificationCenter.current()
    /// Registered question categories. setNotificationCategories replaces the whole set, so keep all those used so far.
    private var categories: Set<SystemNotificationCategory> = []
    /// Asks only once, on first use. Requests arriving while asking wait until it is done.
    private var authorizationTask: Task<Void, Never>?
    /// Identifiers waiting for permission, for which centre.add has not yet been called (counted, as the same key can overlap).
    private var inFlight: [String: Int] = [:]
    /// Identifiers removed before add. add is skipped so a finished question's notification is not posted late and left behind.
    private var cancelledBeforeAdd: Set<String> = []

    override init() {
        super.init()
        centre.delegate = self
        refreshAuthorization()
        // Register the predefined button sets at launch (registration is asynchronous, so a first-time question does not appear without buttons).
        for category in SystemNotificationRules.presetCategories { categories.insert(category) }
        centre.setNotificationCategories(makeCategories())
        removeStaleQuestionNotifications()
    }

    /// Removes question notifications sent by the previous process. The question ledger is in memory only, so a new process has no open questions.
    /// Left there, pressing their buttons would reach nothing (after a relaunch or abnormal exit).
    private func removeStaleQuestionNotifications() {
        centre.getDeliveredNotifications { [weak self] notifications in
            let stale = notifications
                .filter { $0.request.content.userInfo[UserInfoKey.questionID] != nil }
                .map(\.request.identifier)
            guard !stale.isEmpty else { return }
            Task { @MainActor in
                guard let self else { return }
                self.centre.removeDeliveredNotifications(withIdentifiers: stale)
                Log.info("Removed \(stale.count) question notifications from the previous run")
            }
        }
    }

    func refreshAuthorization() {
        centre.getNotificationSettings { [weak self] settings in
            let snapshot = Snapshot(settings)
            Task { @MainActor in
                self?.apply(snapshot)
            }
        }
    }

    func requestAuthorizationFromSettings() {
        switch SystemNotificationPermissionRules.presentation(for: permissionState).action {
        case .sendTest:
            // If already on, send one test notification to confirm.
            deliver(NotifyRequest(title: "Nudge", body: "macOS notifications are enabled.", kind: .info,
                                  source: "nudge-settings", styles: [.system]), id: UUID()) {
                Log.error("Could not send the test system notification")
            }
        case .showGuide:
            showGuide()
        case .requestPermission:
            // Show the macOS permission prompt. If denied (or the prompt is just closed without allowing), guide to System Settings straight away.
            Task { [weak self] in
                guard let self else { return }
                await self.ensureAuthorized()
                if SystemNotificationPermissionRules.shouldOfferGuide(after: self.permissionState,
                                                                      alreadyOfferedThisLaunch: false,
                                                                      requestFailed: self.lastAuthorizationRequestFailed) {
                    self.showGuide()
                } else if !self.permissionState.isGranted {
                    Log.error("The system notification permission request finished without permission, not guiding (\(self.permissionState), request error \(self.lastAuthorizationRequestFailed))")
                }
            }
        case .none:
            // If still reading, read again (the button is disabled).
            refreshAuthorization()
        }
    }

    /// Opens the Nudge notification screen in System Settings and shows the guide card. If already shown, just reopens settings.
    private func showGuide() {
        guideOfferedThisLaunch = true
        guide.show()
    }

    /// When a system notification request could not go out because of permission. The first time in this run, guide.
    private func offerGuideAfterRequestIfNeeded() {
        guard SystemNotificationPermissionRules.shouldOfferGuide(after: permissionState,
                                                                 alreadyOfferedThisLaunch: guideOfferedThisLaunch,
                                                                 requestFailed: lastAuthorizationRequestFailed) else { return }
        Log.info("No system notification permission, guiding to System Settings (first time in this run)")
        showGuide()
    }

    func offerPermissionGuideIfNeeded() {
        guard !guideOfferedThisLaunch else { return }
        // The held value may be stale (it may have been turned on in System Settings since). Read again, then decide.
        Task { [weak self] in
            guard let self else { return }
            self.apply(await self.currentSettings())
            self.offerGuideAfterRequestIfNeeded()
        }
    }

    private func openSystemSettings() {
        if let url = Self.systemSettingsURL { NSWorkspace.shared.open(url) }
    }

    /// Called by the guide card every second. Applies the value read at once, so the settings window changes too.
    private func readPermissionState() async -> SystemNotificationPermissionState {
        apply(await currentSettings())
        return permissionState
    }

    func deliver(_ request: NotifyRequest, id: UUID, onFailure: @escaping @MainActor () -> Void) {
        // Build the icon image in advance on the main actor (IconLibrary).
        let iconFile = SystemNotificationIcon.writeTemporaryPNG(for: request.icon)
        let identifier = SystemNotificationRules.identifier(for: request, id: id)
        inFlight[identifier, default: 0] += 1
        Task { [weak self] in
            guard let self else { return }
            // Read the permission again on every send (so changes made in System Settings are not missed).
            await self.ensureAuthorized()
            let plan = SystemNotificationRules.plan(for: request, id: id, timeSensitiveAllowed: self.timeSensitiveAllowed)
            if let category = plan.category { await self.register(category) }
            let cancelled = self.finishInFlight(identifier)
            if cancelled {
                Log.info("Skipped system notification (ended before sending): \(request.title)")
                if let iconFile { try? FileManager.default.removeItem(at: iconFile) }
                return
            }
            guard self.authorization == .authorized || self.authorization == .provisional else {
                Log.error("Not sent, no system notification permission (\(self.authorization)): \(request.title)")
                if let iconFile { try? FileManager.default.removeItem(at: iconFile) }
                onFailure()
                self.offerGuideAfterRequestIfNeeded()
                return
            }
            self.add(plan, iconFile: iconFile, onFailure: onFailure)
        }
    }

    func remove(identifier: String) {
        if inFlight[identifier] != nil {
            cancelledBeforeAdd.insert(identifier)
        }
        centre.removeDeliveredNotifications(withIdentifiers: [identifier])
        centre.removePendingNotificationRequests(withIdentifiers: [identifier])
    }

    /// Finishes one send. True if it was removed in the meantime.
    private func finishInFlight(_ identifier: String) -> Bool {
        let cancelled = cancelledBeforeAdd.contains(identifier)
        let left = (inFlight[identifier] ?? 1) - 1
        if left > 0 {
            inFlight[identifier] = left
        } else {
            inFlight[identifier] = nil
            cancelledBeforeAdd.remove(identifier)
        }
        return cancelled
    }

    // MARK: - Internal

    /// Only the values used from the notification settings (so that UNNotificationSettings is not passed outside the actor).
    private struct Snapshot: Sendable {
        var status: UNAuthorizationStatus
        var timeSensitive: Bool
        var alertStyle: UNAlertStyle

        init(_ settings: UNNotificationSettings) {
            status = settings.authorizationStatus
            timeSensitive = settings.timeSensitiveSetting == .enabled
            alertStyle = settings.alertStyle
        }
    }

    private func apply(_ snapshot: Snapshot) {
        let before = permissionState
        let beforeAuthorization = authorization
        timeSensitiveAllowed = snapshot.timeSensitive
        alertStyle = snapshot.alertStyle
        switch snapshot.status {
        case .notDetermined: authorization = .notDetermined
        case .denied: authorization = .denied
        case .authorized: authorization = .authorized
        case .provisional: authorization = .provisional
        @unknown default: authorization = .denied
        }
        if before != permissionState || beforeAuthorization != authorization { onAuthorizationChange?() }
    }

    /// Asks if not yet asked. Asks only once even when several requests arrive together.
    private func ensureAuthorized() async {
        apply(await currentSettings())
        guard authorization == .notDetermined else { return }
        if let authorizationTask {
            await authorizationTask.value
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let (granted, failed): (Bool, Bool) = await withCheckedContinuation { continuation in
                self.centre.requestAuthorization(options: [.alert, .sound]) { granted, error in
                    if let error { Log.error("System notification permission request failed: \(error)") }
                    continuation.resume(returning: (granted, error != nil))
                }
            }
            self.lastAuthorizationRequestFailed = failed
            Log.info("System notification permission: \(granted ? "granted" : "denied")")
            self.apply(await self.currentSettings())
        }
        authorizationTask = task
        await task.value
        authorizationTask = nil
    }

    private func currentSettings() async -> Snapshot {
        await withCheckedContinuation { continuation in
            centre.getNotificationSettings { settings in
                continuation.resume(returning: Snapshot(settings))
            }
        }
    }

    private func add(_ plan: SystemNotificationPlan, iconFile: URL?, onFailure: @escaping @MainActor () -> Void) {
        let content = UNMutableNotificationContent()
        content.title = plan.title
        if let subtitle = plan.subtitle { content.subtitle = subtitle }
        if let body = plan.body { content.body = body }
        content.threadIdentifier = plan.threadIdentifier
        content.interruptionLevel = switch plan.interruption {
        case .passive: .passive
        case .active: .active
        case .timeSensitive: .timeSensitive
        }
        content.sound = plan.playsSound ? .default : nil
        var userInfo: [String: String] = [:]
        if let url = plan.url { userInfo[UserInfoKey.url] = url.absoluteString }
        if let questionID = plan.questionID { userInfo[UserInfoKey.questionID] = questionID.uuidString }
        content.userInfo = userInfo
        if let category = plan.category {
            content.categoryIdentifier = category.identifier
        }
        if let iconFile {
            // Once attached, Notification Centre moves the file into its own store. If this fails, send without the image.
            if let attachment = try? UNNotificationAttachment(identifier: "icon", url: iconFile, options: nil) {
                content.attachments = [attachment]
            } else {
                try? FileManager.default.removeItem(at: iconFile)
            }
        }
        // Sending with the same identifier (same key) makes Notification Centre swap out the previous notification.
        let request = UNNotificationRequest(identifier: plan.identifier, content: content, trigger: nil)
        centre.add(request) { error in
            guard let error else { return }
            Log.error("Failed to send system notification: \(error)")
            Task { @MainActor in onFailure() }
        }
        Log.info("System notification: \(plan.title) (\(plan.identifier))")
    }

    /// Registers a question button set as a category and waits until it is actually in Notification Centre.
    /// setNotificationCategories is asynchronous, so adding at once can make the first notification appear without action buttons. Wait at most 1 second.
    private func register(_ category: SystemNotificationCategory) async {
        if categories.insert(category).inserted {
            centre.setNotificationCategories(makeCategories())
        }
        for _ in 0..<20 {
            let registered: Set<String> = await withCheckedContinuation { continuation in
                centre.getNotificationCategories { continuation.resume(returning: Set($0.map(\.identifier))) }
            }
            if registered.contains(category.identifier) { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
        Log.error("Could not confirm registration of system notification category: \(category.identifier)")
    }

    /// setNotificationCategories replaces the whole set, so build every category used so far.
    private func makeCategories() -> Set<UNNotificationCategory> {
        Set(categories.map { category in
            UNNotificationCategory(
                identifier: category.identifier,
                actions: category.actions.map { action in
                    UNNotificationAction(identifier: action.identifier, title: action.title,
                                         options: action.destructive ? [.destructive] : [])
                },
                intentIdentifiers: [],
                options: []
            )
        })
    }

    fileprivate enum UserInfoKey {
        static let url = "url"
        static let questionID = "questionID"
    }

    /// The result of pressing in Notification Centre. Handled on the main actor.
    fileprivate func handleResponse(actionIdentifier: String, questionID: String?, url: String?) {
        if let buttonID = SystemNotificationRules.buttonID(fromActionIdentifier: actionIdentifier),
           let questionID, let id = UUID(uuidString: questionID) {
            onAnswer?(id, buttonID)
            return
        }
        // Pressing the body opens the link (for a question it only opens, without answering, like the card).
        if actionIdentifier == UNNotificationDefaultActionIdentifier,
           let url, let parsed = NotifyRequestParser.sanitiseURL(url) {
            NSWorkspace.shared.open(parsed)
        }
    }
}

extension UserNotificationCenterNotifier: UNUserNotificationCenterDelegate {
    /// Shows the banner even when Nudge is in front (with the settings window open).
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let actionIdentifier = response.actionIdentifier
        let userInfo = response.notification.request.content.userInfo
        let questionID = userInfo[UserInfoKey.questionID] as? String
        let url = userInfo[UserInfoKey.url] as? String
        Task { @MainActor [weak self] in
            self?.handleResponse(actionIdentifier: actionIdentifier, questionID: questionID, url: url)
        }
        completionHandler()
    }
}

/// The icon image attached as the notification thumbnail. Drawn the same as the banner's app-icon-style tile (the app style of KindIconView, no badge).
@MainActor
enum SystemNotificationIcon {
    static let size: CGFloat = 128

    /// Writes a PNG to the temporary folder. nil on failure (send without the image).
    static func writeTemporaryPNG(for icon: NotifyIcon) -> URL? {
        guard let data = pngData(for: icon) else { return nil }
        let url = FileManager.default.temporaryDirectory
            .appending(path: "nudge-icon-\(UUID().uuidString).png")
        do {
            try data.write(to: url)
            return url
        } catch {
            return nil
        }
    }

    static func pngData(for icon: NotifyIcon) -> Data? {
        let library = IconLibrary.shared
        let mark: NSImage?
        let style: UserIconStyle?
        if icon.builtIn == nil, let image = library.image(named: icon.rawValue) {
            mark = image
            style = library.style(named: icon.rawValue)
        } else {
            mark = nil
            style = nil
        }
        let side = Int(size)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        defer { NSGraphicsContext.restoreGraphicsState() }

        let bounds = NSRect(x: 0, y: 0, width: size, height: size)
        let iconStyle = style ?? .default
        let drawsTile = mark == nil || iconStyle.layout != .fill
        if drawsTile {
            let colours = (mark == nil ? UserIconStyle.Tile.purple : iconStyle.tile).gradient
            let tile = NSBezierPath(roundedRect: bounds, xRadius: size * 0.225, yRadius: size * 0.225)
            let gradient = NSGradient(starting: colours.top.nsColor, ending: colours.bottom.nsColor)
            gradient?.draw(in: tile, angle: -90)
        }
        if let mark {
            let box = size * iconStyle.effectiveScale
            let fit = box / max(mark.size.width, mark.size.height, 1)
            let drawn = NSSize(width: mark.size.width * fit, height: mark.size.height * fit)
            let rect = NSRect(x: (size - drawn.width) / 2, y: (size - drawn.height) / 2,
                              width: drawn.width, height: drawn.height)
            mark.draw(in: rect)
        } else {
            let config = NSImage.SymbolConfiguration(pointSize: size * 0.48, weight: .semibold)
                .applying(.init(paletteColors: [.white]))
            if let bell = NSImage(systemSymbolName: "bell.fill", accessibilityDescription: "nudge")?
                .withSymbolConfiguration(config) {
                let rect = NSRect(x: (size - bell.size.width) / 2, y: (size - bell.size.height) / 2,
                                  width: bell.size.width, height: bell.size.height)
                bell.draw(in: rect)
            }
        }
        context.flushGraphics()
        return rep.representation(using: .png, properties: [:])
    }
}

private extension UserIconStyle.RGB.Components {
    var nsColor: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
}
