import Foundation

/// Icon name rules and picking the request's icon value. No files are read (the app passes in the list of user icon names).
public enum IconCatalogue {
    /// Maximum name length. ^[a-z0-9][a-z0-9-]{0,31}$
    public static let maxNameLength = 32
    /// The icon used instead when the name is unknown.
    public static let fallback = NotifyIcon.nudge
    /// Maximum length of the request value echoed back in the warning text. Long values are not returned as they are.
    static let warningValueMaxLength = 40

    public static var builtInNames: Set<String> {
        Set(BuiltInIcon.allCases.map(\.rawValue))
    }

    /// Name rule: starts with a lowercase letter or digit, then only lowercase letters, digits and hyphens, up to 32 characters.
    public static func isValidName(_ name: String) -> Bool {
        let scalars = Array(name.unicodeScalars)
        guard (1...maxNameLength).contains(scalars.count) else { return false }
        func isAlnum(_ s: Unicode.Scalar) -> Bool {
            ("a"..."z").contains(s) || ("0"..."9").contains(s)
        }
        guard isAlnum(scalars[0]) else { return false }
        return scalars.dropFirst().allSatisfy { isAlnum($0) || $0 == "-" }
    }

    /// Why a name cannot be used for a user icon.
    public enum NameProblem: Sendable, Equatable {
        case empty
        case invalid
        case builtIn

        public var message: String {
            switch self {
            case .empty:
                return "Enter a name."
            case .invalid:
                return "Use 1 to \(IconCatalogue.maxNameLength) lowercase letters, digits or hyphens, starting with a letter or digit."
            case .builtIn:
                return "This name is used by a built-in icon."
            }
        }
    }

    /// Checks a name about to be added in the settings window. nil if there is no problem.
    /// Surrounding spaces are left in place for the user to fix, and treated as invalid.
    public static func checkCustomName(_ name: String) -> NameProblem? {
        if name.isEmpty { return .empty }
        if builtInNames.contains(name) { return .builtIn }
        guard isValidName(name) else { return .invalid }
        return nil
    }

    /// From the file names found in the folder (without extension), keeps only those that count as user icons.
    public static func customNames(fromFileStems stems: some Sequence<String>) -> Set<String> {
        Set(stems.filter { isValidName($0) && !builtInNames.contains($0) })
    }

    /// The result of the choice. warning goes out as the warning in the response JSON.
    public struct Resolution: Sendable, Equatable {
        public var icon: NotifyIcon
        public var warning: String?

        public init(icon: NotifyIcon, warning: String? = nil) {
            self.icon = icon
            self.warning = warning
        }
    }

    /// Picks the request's icon value. Case is ignored.
    /// App icon > user icon > otherwise (including values that break the rule) nudge plus a warning. The request is not rejected.
    public static func resolve(requested: String?, customNames: Set<String>) -> Resolution {
        guard let requested else { return Resolution(icon: fallback) }
        let name = requested.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if name.isEmpty { return Resolution(icon: fallback) }
        if let builtIn = BuiltInIcon(rawValue: name) {
            return Resolution(icon: NotifyIcon(builtIn))
        }
        if isValidName(name), customNames.contains(name) {
            return Resolution(icon: NotifyIcon(rawValue: name))
        }
        return Resolution(icon: fallback, warning: unknownWarning(requested))
    }

    static func unknownWarning(_ requested: String) -> String {
        var shown = requested
        if shown.count > warningValueMaxLength {
            shown = String(shown.prefix(warningValueMaxLength)) + "..."
        }
        return "unknown icon '\(shown)', used '\(fallback.rawValue)'"
    }
}
