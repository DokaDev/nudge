import AppKit
import NotifierCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var coordinator: NotificationCoordinator?
    private var menuController: StatusMenuController?
    private var server: HTTPServer?
    private let settingsModel = SettingsModel()
    private var settingsWindow: SettingsWindowController?

    /// The marker of the server whose state is drawn in the menu. The state of a new server on trial does not reach the menu.
    private var activeServerToken: UUID?
    /// Where we wait, when changing ports, for the new server to become ready or fail.
    private var trial: (token: UUID, continuation: CheckedContinuation<HTTPServer.ServerState, Never>)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Read the user icon folder. Image reading finishes off the main thread,
        // so the server below opens only after waiting for this first read. That way an earlier request does not treat a user icon as unknown and change it to nudge.
        let initialIconLoad = IconLibrary.shared.start()
        if let raw = SettingsResolver.ignoredBackgroundValue(environment: SettingsStore.shared.environment) {
            Log.error("NUDGE_BACKGROUND=\(raw) is an unknown value, ignoring it (one of glass, clear, blur)")
        }
        for (key, raw) in SettingsResolver.ignoredPositionValues(environment: SettingsStore.shared.environment) {
            Log.error("\(key)=\(raw) is an unreadable value, ignoring it")
        }
        // System notifications are used only when running as Nudge.app. Calling UNUserNotificationCenter without a bundle kills the process.
        let system: SystemNotifying = AppBundle.isApp ? UserNotificationCenterNotifier() : UnavailableSystemNotifier()
        Log.info(AppBundle.isApp ? "Running as Nudge.app: \(Bundle.main.bundlePath)" : "Running as an executable without a bundle: system notifications off")
        let coordinator = NotificationCoordinator(system: system)
        let menuController = StatusMenuController(coordinator: coordinator)
        coordinator.onStateChange = { [weak self, weak menuController] in
            menuController?.refresh()
            self?.settingsModel.doNotDisturb = coordinator.doNotDisturb
        }
        menuController.onOpenSettings = { [weak self] in
            self?.openSettings()
        }
        self.coordinator = coordinator
        self.menuController = menuController

        settingsModel.doNotDisturb = coordinator.doNotDisturb
        settingsModel.applyPort = { [weak self] port in
            guard let self else { return .failure(PortChangeError(message: "Nudge is shutting down.")) }
            return await self.changePort(to: port)
        }
        settingsModel.sendTestBanner = { [weak coordinator] in
            coordinator?.sendSettingsTestBanner()
        }
        settingsModel.sendTest = { [weak coordinator] test in
            coordinator?.sendSettingsTest(test)
        }
        settingsModel.relaunch = {
            Relauncher.relaunch()
        }
        settingsModel.systemNotification = SystemNotificationPermissionRules.presentation(for: system.permissionState)
        system.onAuthorizationChange = { [weak self, weak system] in
            guard let self, let system else { return }
            self.settingsModel.systemNotification = SystemNotificationPermissionRules.presentation(for: system.permissionState)
        }
        settingsModel.enableSystemNotifications = { [weak system] in
            system?.requestAuthorizationFromSettings()
        }
        settingsModel.refreshSystemNotifications = { [weak system] in
            system?.refreshAuthorization()
        }

        Task { @MainActor [weak self] in
            await initialIconLoad.value
            self?.startInitialServer(coordinator: coordinator)
        }
    }

    private func startInitialServer(coordinator: NotificationCoordinator) {
        // If the port was changed in the settings window while waiting for the first read and a server is already open, do not open a second.
        guard server == nil, trial == nil else { return }
        // Env var NUDGE_PORT > value saved in the settings window > default 47817.
        let port = SettingsStore.shared.effective.port.value
        coordinator.serverPort = port
        let token = UUID()
        activeServerToken = token
        let server = makeServer(port: port, token: token, coordinator: coordinator)
        do {
            try server.start()
            self.server = server
            Log.info("\(AppConfig.appName) \(AppConfig.version) started, port \(port)")
            if let c = NSColor.controlAccentColor.usingColorSpace(.sRGB) {
                Log.info(String(format: "Accent colour sRGB %.2f %.2f %.2f", c.redComponent, c.greenComponent, c.blueComponent))
            }
        } catch {
            Log.error("Could not start the HTTP server: \(error)")
            serverStateChanged(token: token, state: .failed("\(error)"))
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        server?.stop()
    }

    // MARK: - Settings window

    private func openSettings() {
        let controller = settingsWindow ?? SettingsWindowController(model: settingsModel)
        settingsWindow = controller
        controller.show()
    }

    // MARK: - Server

    private func makeServer(port: UInt16, token: UUID, coordinator: NotificationCoordinator) -> HTTPServer {
        HTTPServer(
            port: port,
            notifyHandler: { request in
                await coordinator.receive(request)
            },
            stateHandler: { [weak self] state in
                Task { @MainActor in
                    self?.serverStateChanged(token: token, state: state)
                }
            },
            questions: coordinator.questions,
            systemNotifications: AppBundle.isApp,
            customIconNames: { [snapshot = IconLibrary.shared.snapshot] in snapshot.get() }
        )
    }

    private func serverStateChanged(token: UUID, state: HTTPServer.ServerState) {
        if token == activeServerToken {
            menuController?.setServerState(state)
            settingsModel.serverStatus = state.statusText
            settingsModel.serverFailed = state.isFailed
        }
        if let trial, trial.token == token {
            switch state {
            case .ready, .failed:
                self.trial = nil
                trial.continuation.resume(returning: state)
            case .starting, .stopped:
                break
            }
        }
    }

    /// Applying the port in the settings window. Start accepting on the new port first, then stop the old server.
    /// If the new port cannot be opened, clear away only the new server and leave the old server and saved value as they are.
    private func changePort(to port: UInt16) async -> Result<UInt16, PortChangeError> {
        guard let coordinator else { return .failure(PortChangeError(message: "Nudge is not ready yet.")) }
        let oldPort = server?.port
        if port == oldPort, !settingsModel.serverFailed {
            SettingsStore.shared.setPort(port)
            return .success(port)
        }
        guard trial == nil else { return .failure(PortChangeError(message: "Another port change is in progress.")) }

        let token = UUID()
        let candidate = makeServer(port: port, token: token, coordinator: coordinator)
        var timeout: Task<Void, Never>?
        let state: HTTPServer.ServerState = await withCheckedContinuation { continuation in
            trial = (token, continuation)
            do {
                try candidate.start()
            } catch {
                serverStateChanged(token: token, state: .failed("\(error)"))
                return
            }
            // If neither ready nor failure arrives, treat it as failed after 3 seconds. Do nothing if the trial has already ended (even if it succeeded and became the active server).
            timeout = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, let self, self.trial?.token == token else { return }
                self.serverStateChanged(token: token, state: .failed("timed out"))
            }
        }
        timeout?.cancel()

        guard case .ready = state else {
            candidate.stop()
            let reason: String
            if case .failed(let message) = state { reason = message } else { reason = "unknown error" }
            Log.error("Could not move to port \(port): \(reason)")
            let keeping = oldPort.map { " Still listening on \($0)." } ?? ""
            return .failure(PortChangeError(message: "Couldn't listen on \(port): \(reason).\(keeping)"))
        }

        server?.stop()
        server = candidate
        activeServerToken = token
        coordinator.serverPort = port
        serverStateChanged(token: token, state: state)
        SettingsStore.shared.setPort(port)
        Log.info("Moved port from \(oldPort.map(String.init) ?? "-") to \(port)")
        return .success(port)
    }
}

/// Relaunches Nudge. Used to apply settings read only at launch, such as glass clarity.
@MainActor
enum Relauncher {
    static let launchdLabel = "uk.dokalab.nudge"

    static func relaunch() {
        let environment = ProcessInfo.processInfo.environment
        if environment["XPC_SERVICE_NAME"] == launchdLabel {
            // If launched by a LaunchAgent, leave it to launchd. -k ends this process and relaunches it at once.
            // It works even if ProgramArguments is Nudge.app/Contents/MacOS/Nudge, as the label is the same.
            run("/bin/launchctl", ["kickstart", "-k", "gui/\(getuid())/\(launchdLabel)"])
            return
        }
        // If launched directly, relaunch the same executable with the same arguments after this process exits and frees the port.
        // The same goes for Nudge.app. Even launching the executable (Contents/MacOS/Nudge) directly, Bundle.main is Nudge.app, so system notifications still work.
        let executable = Bundle.main.executablePath ?? CommandLine.arguments[0]
        let script = "while kill -0 \(getpid()) 2>/dev/null; do sleep 0.1; done; exec \"$0\" \"$@\""
        if run("/bin/sh", ["-c", script, executable] + CommandLine.arguments.dropFirst()) {
            NSApp.terminate(nil)
        }
    }

    @discardableResult
    private static func run(_ path: String, _ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.terminationHandler = { finished in
            if finished.terminationStatus != 0 {
                Log.error("Relaunch failed: \(path) exit code \(finished.terminationStatus)")
            }
        }
        do {
            try process.run()
            Log.info("Relaunching: \(path) \(arguments.joined(separator: " "))")
            return true
        } catch {
            Log.error("Relaunch failed: \(error)")
            return false
        }
    }
}
