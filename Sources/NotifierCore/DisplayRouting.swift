import Foundation

/// Picks the display style from the kind and decides how long it shows.
public enum DisplayRouting {
    /// Decided 2026-10-06: action and failure are banners, done and info go to the cursor.
    /// An explicit style is followed.
    public static func style(kind: NotifyKind, explicit: DisplayStyle?) -> DisplayStyle {
        if let explicit { return explicit }
        switch kind {
        case .action, .failure: return .banner
        case .done, .info: return .cursor
        }
    }

    /// Time until it disappears automatically (seconds).
    /// Banner: action 30, failure 20, done/info (made banners by style) 10.
    /// Cursor: always 4. System notifications are closed by macOS so this is not used for them, but the same value as banner is returned.
    public static func autoDismissInterval(kind: NotifyKind, style: DisplayStyle) -> TimeInterval {
        switch style {
        case .cursor:
            return 4
        case .banner, .system:
            switch kind {
            case .action: return 30
            case .failure: return 20
            case .done, .info: return 10
            }
        }
    }
}
