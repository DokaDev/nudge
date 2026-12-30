import AppKit
import NotifierCore

@main
enum NudgeApp {
    @MainActor
    static func main() {
        // On the first launch as Nudge.app, UserDefaults.standard changes from Nudge to uk.dokalab.nudge.
        // Move values left in the old domain, such as Do Not Disturb, once before anything is read.
        NudgeDefaults.migrateLegacyDefaultsIfNeeded()
        // Put the glass clarity value into this app's argument domain (env var NUDGE_GLASS_TINT > value saved in the settings window > default 0).
        // The notification window never becomes key, so it is always drawn as inactive glass; lowering this value makes it less hazy (measured with a comparison window, 2026-12-23).
        // It must be set before AppKit reads it, so call this before NSApplication is created.
        SettingsStore.shared.applyGlassTintBeforeLaunch()
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        // Lives only in the menu bar, with no Dock icon.
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}
