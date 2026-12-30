import AppKit
import NotifierCore

/// The menu bar icon and menu.
@MainActor
final class StatusMenuController: NSObject, NSMenuDelegate {
    private let coordinator: NotificationCoordinator
    /// When "Settings…" is chosen.
    var onOpenSettings: (() -> Void)?
    private let statusItem: NSStatusItem
    private let menu = NSMenu()
    private var serverState: HTTPServer.ServerState = .starting
    private let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.unitsStyle = .short
        return formatter
    }()

    init(coordinator: NotificationCoordinator) {
        self.coordinator = coordinator
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        refreshIcon()
    }

    func setServerState(_ state: HTTPServer.ServerState) {
        serverState = state
        refreshIcon()
    }

    func refresh() {
        refreshIcon()
    }

    // MARK: - NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuild(menu)
    }

    // MARK: - Internal

    private func refreshIcon() {
        guard let button = statusItem.button else { return }
        let failed: Bool
        if case .failed = serverState { failed = true } else { failed = false }
        // A monochrome template shaped like the app icon (a flicked ball) (changed 2026-12-29: the stock bell symbol was commonplace).
        let state: MenuBarIcon.State = failed ? .failed : (coordinator.doNotDisturb ? .quiet : .normal)
        button.image = MenuBarIcon.image(state)
        button.toolTip = "Nudge: \(serverStatusText)"
    }

    private var serverStatusText: String { serverState.statusText }

    private func rebuild(_ menu: NSMenu) {
        menu.removeAllItems()

        let appTitle = NSMenuItem(title: "Nudge", action: nil, keyEquivalent: "")
        appTitle.isEnabled = false
        menu.addItem(appTitle)
        let status = NSMenuItem(title: serverStatusText, action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())

        let header = NSMenuItem(title: "Recent Notifications", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        let entries = coordinator.recents.entries
        if entries.isEmpty {
            let empty = NSMenuItem(title: "No notifications yet", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        } else {
            let now = Date()
            for entry in entries {
                menu.addItem(recentItem(entry, now: now))
            }
        }

        menu.addItem(.separator())

        let dnd = NSMenuItem(title: "Do Not Disturb", action: #selector(toggleDoNotDisturb), keyEquivalent: "")
        dnd.target = self
        dnd.state = coordinator.doNotDisturb ? .on : .off
        dnd.isEnabled = true
        menu.addItem(dnd)

        if coordinator.snoozedCount > 0 {
            let snoozed = NSMenuItem(title: "\(coordinator.snoozedCount) snoozed", action: nil, keyEquivalent: "")
            snoozed.isEnabled = false
            menu.addItem(snoozed)
        }

        let test = NSMenuItem(title: "Send Test Notification", action: #selector(sendTest), keyEquivalent: "t")
        test.target = self
        test.isEnabled = true
        menu.addItem(test)

        menu.addItem(.separator())

        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        settings.isEnabled = true
        menu.addItem(settings)

        let quit = NSMenuItem(title: "Quit Nudge", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        quit.isEnabled = true
        menu.addItem(quit)
    }

    private func recentItem(_ entry: RecentEntry, now: Date) -> NSMenuItem {
        let count = entry.count > 1 ? " ×\(entry.count)" : ""
        let title = truncate(entry.title, to: 48) + count
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")

        var details: [String] = [relativeFormatter.localizedString(for: entry.date, relativeTo: now)]
        if let source = entry.source { details.append(source) }
        if entry.suppressed { details.append("Received during Do Not Disturb") }
        // For questions, show the outcome (Answered: Yes, Expired, Answered elsewhere), or say so if it is still open.
        if let outcome = entry.outcome {
            details.append(outcome)
        } else if entry.isQuestion {
            details.append("Waiting for answer")
        }
        if let body = entry.body { details.append(truncate(body, to: 60)) }
        item.subtitle = details.joined(separator: " · ")

        let appearance = KindAppearance.of(entry.kind)
        let config = NSImage.SymbolConfiguration(paletteColors: [appearance.tint.colour])
        item.image = NSImage(systemSymbolName: appearance.symbolName, accessibilityDescription: appearance.label)?
            .withSymbolConfiguration(config)

        // Decided 2026-12-17: each item has a submenu with "Show Again" and (if there is a link) "Open Link".
        // Notifications without a link must be viewable again too, so items are always enabled; the tooltip and submenu show whether there is a link.
        let submenu = NSMenu()
        submenu.autoenablesItems = false

        let showAgain = NSMenuItem(title: "Show Again", action: #selector(showRecentAgain(_:)), keyEquivalent: "")
        showAgain.target = self
        showAgain.representedObject = entry.id
        showAgain.isEnabled = true
        submenu.addItem(showAgain)

        if let url = entry.url {
            let open = NSMenuItem(title: "Open Link", action: #selector(openRecent(_:)), keyEquivalent: "")
            open.target = self
            open.representedObject = url
            open.toolTip = url.absoluteString
            open.isEnabled = true
            submenu.addItem(open)
            item.toolTip = url.absoluteString
        } else {
            item.toolTip = "No link attached"
        }

        item.submenu = submenu
        item.isEnabled = true
        return item
    }

    private func truncate(_ text: String, to limit: Int) -> String {
        let single = text.replacingOccurrences(of: "\n", with: " ")
        guard single.count > limit else { return single }
        return String(single.prefix(limit - 1)) + "…"
    }

    @objc private func openRecent(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func showRecentAgain(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        coordinator.showAgain(entryID: id)
    }

    @objc private func toggleDoNotDisturb() {
        coordinator.doNotDisturb.toggle()
        refreshIcon()
    }

    @objc private func sendTest() {
        coordinator.sendTestNotifications()
    }

    @objc private func openSettings() {
        onOpenSettings?()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}

extension HTTPServer.ServerState {
    /// The server status text shared by the first menu line and the settings window.
    var statusText: String {
        switch self {
        case .starting: return "Starting…"
        case .ready(let port): return "Listening on 127.0.0.1:\(port)"
        case .failed(let message): return "Server error: \(message)"
        case .stopped: return "Stopped"
        }
    }

    var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }
}


/// Menu bar icon: a hanging notification sign, the same as the app logo. A monochrome template, so it is tinted to suit light and dark menu bars.
/// Do Not Disturb draws a slash across the sign; a server error puts a dot at the bottom right of the sign.
enum MenuBarIcon {
    enum State { case normal, quiet, failed }

    static func image(_ state: State) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.setStroke()
            NSColor.black.setFill()
            // Same shape as the app logo: a notification sign hanging by two cords from a top bar, swinging slightly tilted.
            func stroke(_ from: NSPoint, _ to: NSPoint, _ width: CGFloat) {
                let path = NSBezierPath()
                path.move(to: from)
                path.line(to: to)
                path.lineWidth = width
                path.lineCapStyle = .round
                path.stroke()
            }
            stroke(NSPoint(x: 1.0, y: 16.6), NSPoint(x: 17.0, y: 16.6), 1.6)
            stroke(NSPoint(x: 5.0, y: 16.6), NSPoint(x: 5.6, y: 10.6), 1.2)
            stroke(NSPoint(x: 13.0, y: 16.6), NSPoint(x: 12.4, y: 11.6), 1.2)
            let card = NSRect(x: 1.5, y: 3.4, width: 15, height: 7.6)
            let tilt = NSAffineTransform()
            tilt.translateX(by: 9, yBy: 7.2)
            tilt.rotate(byRadians: 0.12)
            tilt.translateX(by: -9, yBy: -7.2)
            let body = NSBezierPath(roundedRect: card, xRadius: card.height / 2, yRadius: card.height / 2)
            body.transform(using: tilt as AffineTransform)
            body.fill()
            // Status dot (hole) on the left of the sign
            let dotSize = card.height * 0.42
            let dot = NSBezierPath(ovalIn: NSRect(x: card.minX + (card.height - dotSize) / 2, y: card.midY - dotSize / 2,
                                                  width: dotSize, height: dotSize))
            dot.transform(using: tilt as AffineTransform)
            NSGraphicsContext.current?.compositingOperation = .clear
            dot.fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            switch state {
            case .normal:
                break
            case .quiet:
                // Slash: a line across the sign. Clear behind it so the sign and line look separate.
                let slash = NSBezierPath()
                slash.move(to: NSPoint(x: 2.0, y: 1.6))
                slash.line(to: NSPoint(x: 16.0, y: 13.6))
                NSGraphicsContext.current?.compositingOperation = .clear
                slash.lineWidth = 3.4
                slash.stroke()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                slash.lineWidth = 1.5
                slash.lineCapStyle = .round
                slash.stroke()
            case .failed:
                NSGraphicsContext.current?.compositingOperation = .clear
                NSBezierPath(ovalIn: NSRect(x: 11.6, y: 0.2, width: 6.6, height: 6.6)).fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                NSBezierPath(ovalIn: NSRect(x: 12.6, y: 1.2, width: 4.6, height: 4.6)).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Nudge"
        return image
    }
}
