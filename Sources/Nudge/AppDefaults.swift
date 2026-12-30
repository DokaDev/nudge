import Foundation
import NotifierCore

/// How Nudge is running. True when running as Nudge.app (Contents/MacOS/Nudge), false for a bare executable without a bundle (.build/…/Nudge).
/// System notifications (UserNotifications) need an app bundle.
enum AppBundle {
    static let isApp = AppBundleDetection.isAppBundle(
        bundlePath: Bundle.main.bundlePath,
        bundleIdentifier: Bundle.main.bundleIdentifier
    )
}

/// The UserDefaults holding settings and Do Not Disturb. Both ways of running use the uk.dokalab.nudge domain.
/// - Executable without a bundle: UserDefaults.standard is named after the executable (Nudge), so open a suite.
/// - Nudge.app: the bundle id is uk.dokalab.nudge, so UserDefaults.standard is that very domain.
///   Using your own bundle id as a suite name makes Foundation log a "meaningless suite" warning, so use standard.
enum NudgeDefaults {
    static let domain = "uk.dokalab.nudge"

    static func settings(suiteName: String = domain) -> UserDefaults {
        if Bundle.main.bundleIdentifier == suiteName { return .standard }
        return UserDefaults(suiteName: suiteName) ?? .standard
    }

    /// Moves values left in the old default domain (Nudge) into the settings domain once. Do Not Disturb was stored there.
    /// Call it at app launch before reading Do Not Disturb. Keys already in the settings domain are not overwritten.
    /// The old domain is not deleted, so that Do Not Disturb survives if you roll back to the old executable.
    static func migrateLegacyDefaultsIfNeeded() {
        let target = settings()
        let alreadyMigrated = target.bool(forKey: LegacyDefaultsMigration.markerKey)
        guard !alreadyMigrated else { return }
        let legacy = LegacyDefaultsMigration.legacyDomain as CFString
        let user = kCFPreferencesCurrentUser
        let host = kCFPreferencesAnyHost
        let legacyKeys = (CFPreferencesCopyKeyList(legacy, user, host) as? [String]) ?? []
        // dictionaryRepresentation also mixes in global domain values, so count only the keys actually stored in this domain.
        let existing = Set((CFPreferencesCopyKeyList(domain as CFString, user, host) as? [String]) ?? [])
        let keys = LegacyDefaultsMigration.keysToCopy(legacyKeys: legacyKeys, existingKeys: existing, alreadyMigrated: false)
        for key in keys {
            if let value = CFPreferencesCopyValue(key as CFString, legacy, user, host) {
                target.set(value, forKey: key)
            }
        }
        target.set(true, forKey: LegacyDefaultsMigration.markerKey)
        Log.info("Moved \(keys.count) keys from the old settings domain (\(LegacyDefaultsMigration.legacyDomain)): \(keys.joined(separator: ", "))")
    }
}
