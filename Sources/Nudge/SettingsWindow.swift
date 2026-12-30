import AppKit
import SwiftUI
import NotifierCore

/// The settings window's screen state and app-side actions. AppDelegate creates and fills it.
@MainActor
@Observable
final class SettingsModel {
    /// The same server status text as the first menu line.
    var serverStatus = ""
    var serverFailed = false
    /// Result of applying the port. isError false on success.
    var portMessage: (text: String, isError: Bool)?
    var applyingPort = false

    @ObservationIgnored var applyPort: (UInt16) async -> Result<UInt16, PortChangeError> = { .success($0) }
    /// Shows one case of "Try it" on screen. Returns why nothing was shown, if so.
    @ObservationIgnored var sendTest: (NotificationTest) -> String? = { _ in nil }
    @ObservationIgnored var clearTests: () -> Void = {}
    @ObservationIgnored var relaunch: () -> Void = {}

    /// System notification (the system style in styles) permission status text and button. Shown in the General tab and beside its button in "Try it".
    var systemNotification = SystemNotificationPermissionRules.presentation(for: .checking)
    @ObservationIgnored var enableSystemNotifications: () -> Void = {}
    @ObservationIgnored var refreshSystemNotifications: () -> Void = {}
}

struct PortChangeError: Error {
    var message: String
}

/// The window opened by "Settings…" in the menu. Only one window is made and reused.
/// The height of the settings window tab content. A value at which the window does not exceed the screen even on a laptop.
/// The combined height of "Try it" with the preview at the top (fixed) and the Form below (scrolling).
enum SettingsLayout {
    static let formHeight: CGFloat = 660
    static let generalHeight: CGFloat = 400
}

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let model: SettingsModel
    private var window: NSWindow?
    /// The real notification panel of the Appearance tab preview (a child window of the settings window).
    private let previewPanels = PreviewPanels()

    init(model: SettingsModel) {
        self.model = model
    }

    func show() {
        let window = self.window ?? makeWindow()
        self.window = window
        installEditMenuIfNeeded()
        // A menu bar app (.accessory) does not come to the front by itself, so activate the app and raise the window.
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        previewPanels.parentDidShow(window)
    }

    // Closing or minimising the window also clears away the preview panels. On reopening, show() brings them up again.
    func windowWillClose(_ notification: Notification) {
        previewPanels.parentWillHide()
    }

    func windowWillMiniaturize(_ notification: Notification) {
        previewPanels.parentWillHide()
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        guard let window else { return }
        previewPanels.parentDidShow(window)
    }

    private func makeWindow() -> NSWindow {
        PreviewSamples.measure()
        // Tabs are toolbar icons under the window title bar (the standard form of macOS settings windows).
        // SwiftUI TabView draws a bordered box around the content, adding another line inside the window (checked on screen, 2026-12-23).
        let tabs = SettingsTabViewController()
        let panels = previewPanels
        // When a tab change starts, clear away the panels and block them. During the change (window resize animation, cross-fade), do not remake them
        // even though the Appearance view is still attached to the window. Open again only if the new tab is Appearance.
        tabs.onWillSelect = { _ in panels.setTabAllowed(false) }
        tabs.onDidSelect = { item in panels.setTabAllowed(item?.identifier as? String == Self.appearanceTabID) }
        tabs.tabStyle = .toolbar
        tabs.canPropagateSelectedChildViewControllerTitle = false
        tabs.addTabViewItem(Self.tab(
            "General", symbol: "gearshape",
            NSHostingController(rootView: SettingsView(page: .general, store: SettingsStore.shared, model: model, previewPanels: previewPanels))))
        // Appearance gets its own tab, with the preview at the top and the items that change it below (decided 2026-12-23).
        tabs.addTabViewItem(Self.tab(
            "Appearance", symbol: "paintbrush",
            NSHostingController(rootView: SettingsView(page: .appearance, store: SettingsStore.shared, model: model, previewPanels: previewPanels))))
        // Icons get their own tab so that a long user icon list does not make the window exceed the screen.
        tabs.addTabViewItem(Self.tab(
            "Icons", symbol: "square.grid.2x2",
            NSHostingController(rootView: IconsSettingsView(library: IconLibrary.shared))))
        let window = NSWindow(contentViewController: tabs)
        window.title = "Nudge Settings"
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        return window
    }

    private static let appearanceTabID = "appearance"

    private static func tab<V: View>(_ label: String, symbol: String, _ hosting: NSHostingController<V>) -> NSTabViewItem {
        // Fit the window size to the tab content size. Changing tabs changes the window to that tab's size.
        hosting.sizingOptions = [.preferredContentSize]
        let item = NSTabViewItem(viewController: hosting)
        item.identifier = label.lowercased()
        item.label = label
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        return item
    }

    /// As a menu bar app there is no main menu, so ⌘C, ⌘V, ⌘A and ⌘W do not work in text fields. An invisible main menu wires up just the shortcuts.
    private func installEditMenuIfNeeded() {
        guard NSApp.mainMenu == nil else { return }
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "Nudge")
        appMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)

        NSApp.mainMenu = main
    }
}

// MARK: - Views

struct SettingsView: View {
    enum Page { case general, appearance }
    let page: Page
    @Bindable var store: SettingsStore
    @Bindable var model: SettingsModel
    let previewPanels: PreviewPanels

    @State private var portText = ""
    @State private var tintDraft: Double = AppConfig.defaultGlassTint
    /// Do not save while dragging; save once on release.
    @State private var sliderEditing = false
    /// The "Offset from top" slider value. Only the text changes while dragging, and it is saved on release.
    @State private var offsetDraft: Double = 0
    @State private var offsetEditing = false
    /// The "Horizontal offset" slider value. Saved on release, like Offset from top.
    @State private var sideDraft: Double = 0
    @State private var sideEditing = false
    /// The connected screens shown in the "Display" list. Reread when screens are plugged in or unplugged.
    @State private var screens: [ScreenDescriptor] = []
    /// The case pressed last in "Try it", drawn in the preview.
    @State private var tried = NotificationTest.done
    /// Why the case pressed last could not be shown.
    @State private var tryError: String?

    private var effective: EffectiveSettings { store.effective }

    /// Filled only once, on first appearance, so that unapplied port input is not erased when switching tabs.
    @State private var filled = false

    var body: some View {
        content
            .onAppear {
                guard !filled else { return }
                filled = true
                portText = String(effective.port.value)
                tintDraft = effective.glassTint.value.amount ?? AppConfig.defaultGlassTint
                offsetDraft = Double(effective.topOffset.value)
                sideDraft = Double(effective.sideOffset.value)
            }
    }

    @ViewBuilder
    private var content: some View {
        switch page {
        case .general:
            Form {
                generalSection
                systemNotificationSection
            }
                .formStyle(.grouped)
                .frame(width: 540, height: SettingsLayout.generalHeight)
                // Permission may have been changed in System Settings before coming back, so reread on every opening.
                .onAppear { model.refreshSystemNotifications() }
        case .appearance:
            appearancePage
        }
    }

    private var appearancePage: some View {
        VStack(spacing: 0) {
            // The preview is fixed at the top, outside the scrolling Form. The child panel placed over it need not follow scrolling.
            trySection
            Divider()
            Form { appearanceSection }
                .formStyle(.grouped)
        }
        // A Form inside a TabView does not report its intrinsic height, so the window shrinks to the height of the tab bar (checked on screen, 2026-12-23).
        // Give it a height and let the Form scroll by itself if the content is longer.
        .frame(width: 540, height: SettingsLayout.formHeight)
        .onAppear {
            refreshScreens()
            model.refreshSystemNotifications()
        }
        // The permission may have been changed in System Settings while this window stayed open.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshSystemNotifications()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            refreshScreens()
        }
        .onChange(of: effective.glassTint.value) { _, tint in
            if let amount = tint.amount { tintDraft = amount }
        }
        // Changes by keyboard (arrows, Page Up/Down) or accessibility give no editing callback, so also save when the value changes.
        .onChange(of: tintDraft) { _, _ in
            if !sliderEditing { saveTintDraft() }
        }
        .onChange(of: effective.topOffset.value) { _, offset in
            if !offsetEditing { offsetDraft = Double(offset) }
        }
        .onChange(of: offsetDraft) { _, _ in
            if !offsetEditing { saveOffsetDraft() }
        }
        .onChange(of: effective.sideOffset.value) { _, offset in
            if !sideEditing { sideDraft = Double(offset) }
        }
        .onChange(of: sideDraft) { _, _ in
            if !sideEditing { saveSideDraft() }
        }
    }

    // MARK: General

    private var generalSection: some View {
        Section("General") {
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent("Port") {
                    HStack(spacing: 8) {
                        TextField("Port", text: $portText, prompt: Text(String(AppConfig.defaultPort)))
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            .frame(width: 90)
                            .onSubmit(applyPort)
                        Button("Apply", action: applyPort)
                            .disabled(!canApplyPort)
                    }
                }
                .disabled(effective.port.environmentKey != nil || model.applyingPort)

                if let key = effective.port.environmentKey {
                    lockedNote(key)
                }
                if let message = model.portMessage {
                    Text(message.text)
                        .font(.caption)
                        .foregroundStyle(message.isError ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                        .fixedSize(horizontal: false, vertical: true)
                } else if !portText.isEmpty, SettingsResolver.validatedPort(portText) == nil {
                    Text("Enter a port between \(SettingsResolver.portRange.lowerBound) and \(SettingsResolver.portRange.upperBound).")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                Text(model.serverStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Senders send to \(String(AppConfig.defaultPort)) unless they set NUDGE_PORT. If you change the port, change them too.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // The icon style (App icon, Symbol) is not in the settings window. It is not something to choose (decided 2026-12-23). NUDGE_ICON_STYLE is still honoured.
        }
    }

    // MARK: macOS notifications

    /// The system style in styles (macOS Notification Centre) permission. Decided 2026-12-28: ask on first use, and it can be turned on here too.
    /// If denied or off, the button opens the Nudge notification screen in System Settings and shows the guide card (decided the same day).
    private var systemNotificationSection: some View {
        Section("macOS Notifications") {
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent {
                    if let title = model.systemNotification.buttonTitle {
                        Button(title) { model.enableSystemNotifications() }
                            .disabled(!model.systemNotification.buttonEnabled)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Status")
                        Text(model.systemNotification.statusText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if let detail = model.systemNotification.detailText {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("Requests with \"styles\": [\"system\"] go to Notification Centre. Nudge's Do Not Disturb holds them too, and macOS Focus applies on its own.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var canApplyPort: Bool {
        guard let port = SettingsResolver.validatedPort(portText) else { return false }
        return port != effective.port.value || model.serverFailed
    }

    private func applyPort() {
        guard canApplyPort, let port = SettingsResolver.validatedPort(portText), !model.applyingPort else { return }
        model.applyingPort = true
        model.portMessage = nil
        Task {
            let result = await model.applyPort(port)
            model.applyingPort = false
            switch result {
            case .success(let port):
                model.portMessage = ("Now listening on 127.0.0.1:\(port).", false)
            case .failure(let error):
                model.portMessage = (error.message, true)
                portText = String(effective.port.value)
            }
        }
    }

    // MARK: Appearance

    private var appearanceSection: some View {
        Section {
            // First, right under the preview that shows it.
            VStack(alignment: .leading, spacing: 6) {
                Picker("Card layout", selection: Binding(
                    get: { effective.cardLayout.value },
                    set: { store.setCardLayout($0) }
                )) {
                    Text("Compact").tag(CardLayout.compact)
                    Text("Split").tag(CardLayout.split)
                }
                .pickerStyle(.menu)
                .disabled(effective.cardLayout.environmentKey != nil)
                if let key = effective.cardLayout.environmentKey {
                    lockedNote(key)
                } else if let ignored = ignoredPositionValue(SettingsResolver.cardLayoutEnvironmentKey) {
                    Text("\(SettingsResolver.cardLayoutEnvironmentKey)=\(ignored) is ignored (use compact or split).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            // Placement (decided 2026-12-23: another app's notch widget covered the top centre). Changing it moves visible cards at once too.
            VStack(alignment: .leading, spacing: 6) {
                Picker("Position", selection: Binding(
                    get: { effective.position.value },
                    set: { store.setPosition($0) }
                )) {
                    Text("Top centre").tag(BannerPosition.topCentre)
                    Text("Top right").tag(BannerPosition.topRight)
                    Text("Top left").tag(BannerPosition.topLeft)
                }
                .pickerStyle(.menu)
                .disabled(effective.position.environmentKey != nil)
                if let key = effective.position.environmentKey {
                    lockedNote(key)
                } else if let ignored = ignoredPositionValue(SettingsResolver.positionEnvironmentKey) {
                    Text("\(SettingsResolver.positionEnvironmentKey)=\(ignored) is ignored (use top-center, top-right or top-left).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            displayPicker

            VStack(alignment: .leading, spacing: 6) {
                LabeledContent("Offset from top") {
                    Text("\(Int(offsetDraft.rounded())) pt")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Slider(value: $offsetDraft,
                       in: Double(SettingsResolver.topOffsetRange.lowerBound)...Double(SettingsResolver.topOffsetRange.upperBound),
                       step: 1) { editing in
                    offsetEditing = editing
                    if !editing { saveOffsetDraft() }
                }
                .labelsHidden()
                .disabled(effective.topOffset.environmentKey != nil)
                if let key = effective.topOffset.environmentKey {
                    lockedNote(key)
                } else if let ignored = ignoredPositionValue(SettingsResolver.topOffsetEnvironmentKey) {
                    Text("\(SettingsResolver.topOffsetEnvironmentKey)=\(ignored) is ignored (use a number from 0 to 300).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            // Horizontal margin (decided 2026-12-24). Positive is right and negative left, meaning the same at any position. Clamped so it does not leave the screen.
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent("Horizontal offset") {
                    Text(Self.signedPoints(Int(sideDraft.rounded())))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Slider(value: $sideDraft,
                       in: Double(SettingsResolver.sideOffsetRange.lowerBound)...Double(SettingsResolver.sideOffsetRange.upperBound),
                       step: 1) { editing in
                    sideEditing = editing
                    if !editing { saveSideDraft() }
                }
                .labelsHidden()
                .disabled(effective.sideOffset.environmentKey != nil)
                if let key = effective.sideOffset.environmentKey {
                    lockedNote(key)
                } else if let ignored = ignoredPositionValue(SettingsResolver.sideOffsetEnvironmentKey) {
                    Text("\(SettingsResolver.sideOffsetEnvironmentKey)=\(ignored) is ignored (use a number from -300 to 300).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            // Swipe-to-dismiss direction (decided 2026-12-24). Applies to banners only; an open question cannot be swiped under any setting.
            VStack(alignment: .leading, spacing: 6) {
                Picker("Swipe to dismiss", selection: Binding(
                    get: { effective.swipe.value },
                    set: { store.setSwipe($0) }
                )) {
                    Text("Auto").tag(SwipeDismissal.auto)
                    Text("Right").tag(SwipeDismissal.right)
                    Text("Left").tag(SwipeDismissal.left)
                    Text("Up").tag(SwipeDismissal.up)
                    Text("Off").tag(SwipeDismissal.off)
                }
                .pickerStyle(.menu)
                .disabled(effective.swipe.environmentKey != nil)
                if let key = effective.swipe.environmentKey {
                    lockedNote(key)
                } else if let ignored = ignoredPositionValue(SettingsResolver.swipeEnvironmentKey) {
                    Text("\(SettingsResolver.swipeEnvironmentKey)=\(ignored) is ignored (use auto, right, left, up or off).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Picker("Background", selection: Binding(
                    get: { effective.background.value },
                    set: { store.setBackground($0) }
                )) {
                    Text("Glass").tag(BackgroundStyle.glass)
                    Text("Clear").tag(BackgroundStyle.clear)
                    Text("Blur").tag(BackgroundStyle.blur)
                }
                .pickerStyle(.menu)
                .disabled(effective.background.environmentKey != nil)
                if let key = effective.background.environmentKey {
                    lockedNote(key)
                } else if let raw = SettingsResolver.ignoredBackgroundValue(environment: store.environment) {
                    Text("NUDGE_BACKGROUND=\(raw) is ignored (use glass, clear or blur).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                LabeledContent {
                    Toggle("Use system setting", isOn: Binding(
                        get: { effective.glassTint.value == .system },
                        set: { useSystem in
                            store.setGlassTint(useSystem ? .system : .amount(tintDraft))
                        }
                    ))
                } label: {
                    Text("Glass level")
                    Text("Applies after relaunch")
                }
                HStack(spacing: 8) {
                    Text("Transparent").font(.caption).foregroundStyle(.secondary)
                    Slider(value: $tintDraft, in: 0...1) { editing in
                        sliderEditing = editing
                        if !editing { saveTintDraft() }
                    }
                    .labelsHidden()
                    Text("Tinted").font(.caption).foregroundStyle(.secondary)
                }
                .disabled(effective.glassTint.value == .system)
            }
            .disabled(glassTintLocked || effective.background.value != .glass)

            if let key = effective.glassTint.environmentKey {
                lockedNote(key)
            } else if store.glassTintLaunchArgument != nil {
                Text("Set by -NSGlassTintAmount launch argument")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if effective.background.value != .glass {
                Text("Glass level only applies to the Glass background.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if store.glassTintNeedsRelaunch {
                HStack {
                    Text("Relaunch Nudge to apply the new glass level.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Relaunch Nudge") { model.relaunch() }
                }
            }
        } header: {
            Text("Appearance")
        } footer: {
            Text("Position, offset and card layout change notifications on screen right away. Background applies to notifications shown after the change. Glass level is read once when Nudge starts.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Try it and preview

    /// The buttons that show each case on screen, and under them the preview of the case pressed last.
    private var trySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Try it").font(.headline)
                Spacer()
                Button("Clear") {
                    tryError = nil
                    model.clearTests()
                }
                .help("Takes away everything shown from here")
            }
            VStack(alignment: .leading, spacing: 6) {
                tryRow([.cursorToast, .done, .failed, .group])
                tryRow([.question, .choices, .stackedButtons])
                HStack(spacing: 6) {
                    tryButton(.system).disabled(!model.systemNotification.canTry)
                    if let note = model.systemNotification.tryNote {
                        Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if model.systemNotification.action == .showGuide, let title = model.systemNotification.buttonTitle {
                        Button(title) { model.enableSystemNotifications() }
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                }
            }
            Text(tryError ?? "Shows the notification on screen with the settings below, even during Do Not Disturb. Questions expire after 30 seconds. Nothing is kept in Recent or Missed.")
                .font(.caption)
                .foregroundStyle(tryError == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                .fixedSize(horizontal: false, vertical: true)
            NotificationPreview(panels: previewPanels, sample: previewSample)
                .frame(height: PreviewSamples.stageHeight)
        }
        .controlSize(.small)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private func tryRow(_ tests: [NotificationTest]) -> some View {
        HStack(spacing: 6) {
            ForEach(tests) { tryButton($0) }
        }
    }

    private func tryButton(_ test: NotificationTest) -> some View {
        Button(test.title) {
            tried = test
            tryError = model.sendTest(test)
        }
    }

    /// Glass clarity is drawn with the launch value, but the preview is remade when it changes too.
    private var previewSample: PreviewSample {
        PreviewSample(
            test: tried,
            layout: effective.cardLayout.value,
            look: [effective.iconStyle.value.rawValue, effective.background.value.rawValue, effective.glassTint.value.storageValue,
                   effective.swipeDirection?.rawValue ?? ""]
        )
    }

    /// If an env var or launch argument set the glass clarity, it cannot be changed in the settings window.
    private var glassTintLocked: Bool {
        effective.glassTint.environmentKey != nil || store.glassTintLaunchArgument != nil
    }

    /// Saves the slider value. Does nothing if locked, following the system value, or equal to the saved value
    /// (so that merely filling tintDraft on opening the window does not save).
    private func saveTintDraft() {
        guard !glassTintLocked, effective.background.value == .glass,
              case .amount(let current) = effective.glassTint.value, current != tintDraft else { return }
        store.setGlassTint(.amount(tintDraft))
    }

    /// Saves the "Offset from top" slider value. Does nothing if locked or equal to the saved value (so that merely filling it on opening the window does not save).
    private func saveOffsetDraft() {
        let value = Int(offsetDraft.rounded())
        guard effective.topOffset.environmentKey == nil, value != effective.topOffset.value else { return }
        store.setTopOffset(value)
    }

    private func saveSideDraft() {
        let value = Int(sideDraft.rounded())
        guard effective.sideOffset.environmentKey == nil, value != effective.sideOffset.value else { return }
        store.setSideOffset(value)
    }

    // MARK: Display

    /// The display for banners (decided 2026-12-29). Changing it moves visible cards to the new screen at once.
    /// Position, margin and swipe settings are the same on every screen. The preview is unaffected by this setting.
    private var displayPicker: some View {
        let current = effective.display.value
        let missing = DisplayChooser.isFallingBack(current, screens: screens) ? current.specificID : nil
        let choices = DisplayChooser.specificChoices(in: screens)
        return VStack(alignment: .leading, spacing: 6) {
            Picker("Display", selection: Binding(
                get: { current.storageValue },
                set: { raw in
                    // A menu Picker can call this even when the same item is chosen again. Do not save if unchanged
                    // (so that re-choosing a disconnected screen item does not erase the name saved with it).
                    guard let display = BannerDisplay.parse(raw), display != current else { return }
                    let name = choices.first { $0.displayUUID == display.specificID }?.name
                        ?? (store.saved.display == display ? store.saved.displayName : nil)
                    store.setDisplay(display, name: name)
                }
            )) {
                Text("Follow mouse").tag(BannerDisplay.mouseValue)
                Text("Focused window").tag(BannerDisplay.focusedValue)
                Text("Main display").tag(BannerDisplay.mainValue)
                Text("All displays").tag(BannerDisplay.allValue)
                Divider()
                // List only screens with a UUID, and only one per identical UUID (no items that cannot be saved).
                ForEach(choices, id: \.id) { screen in
                    Text(screen.name).tag(screen.displayUUID ?? screen.id)
                }
                if let missing {
                    Text("\(missingDisplayName(missing)) (not connected)").tag(missing)
                }
            }
            .pickerStyle(.menu)
            .disabled(effective.display.environmentKey != nil)
            if let key = effective.display.environmentKey {
                lockedNote(key)
            } else if let ignored = ignoredPositionValue(SettingsResolver.displayEnvironmentKey) {
                Text("\(SettingsResolver.displayEnvironmentKey)=\(ignored) is ignored (use mouse, focused, main, all or a display UUID).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let missing {
                Text("\(missingDisplayName(missing)) is not connected. Banners show on the main display until it is.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if current == .main {
                Text("The main display is the one with the menu bar in System Settings > Displays.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// The name of a screen that is not connected. The name saved with it when chosen in the settings window, otherwise (env var UUID) the start of the UUID.
    private func missingDisplayName(_ id: String) -> String {
        if store.saved.display?.specificID == id, let name = store.saved.displayName { return name }
        return "Display \(id.prefix(8))"
    }

    private func refreshScreens() {
        screens = ScreenLocator.descriptors().map(\.descriptor)
    }

    /// "+80 pt", "-40 pt", "0 pt".
    static func signedPoints(_ value: Int) -> String {
        value > 0 ? "+\(value) pt" : "\(value) pt"
    }

    /// The value of a banner area env var that was ignored because it could not be read.
    private func ignoredPositionValue(_ key: String) -> String? {
        SettingsResolver.ignoredPositionValues(environment: store.environment).first { $0.key == key }?.value
    }

    private func lockedNote(_ key: String) -> some View {
        Text("Set by \(key) environment variable")
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}

// MARK: - Preview

/// What the preview shows. When this value changes, the preview panel is remade.
struct PreviewSample: Equatable {
    var test: NotificationTest
    var layout: CardLayout
    /// The other settings that are read when the view is made.
    var look: [String]
}

/// A multicoloured background and the spot where a real notification panel is placed over it.
/// The sample is not drawn inside this view. Glass drawn inside the key window looks much clearer than
/// a real notification (a non-key panel), so the preview was false (on screen, 2026-12-23). So the same FloatingPanel as a real notification
/// is placed over this spot as a child window of the settings window (PreviewPanels).
struct NotificationPreview: View {
    let panels: PreviewPanels
    let sample: PreviewSample

    var body: some View {
        ZStack {
            BusyBackground()
            PreviewAnchor(panels: panels, sample: sample)
            if sample.test == .system {
                Text("macOS draws system notifications itself, so there is no preview.")
                    .font(.callout)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// A background with plenty of colours and shapes to show how much the glass lets through. Drawn in code with no external images.
private struct BusyBackground: View {
    var body: some View {
        Canvas { context, size in
            let gradient = Gradient(colors: [.purple, .blue, .teal, .green, .yellow, .orange, .red])
            context.fill(Path(CGRect(origin: .zero, size: size)),
                         with: .linearGradient(gradient, startPoint: .zero, endPoint: CGPoint(x: size.width, y: size.height)))
            // Thick stripes
            let stripe: CGFloat = 14
            var x: CGFloat = -size.height
            var index = 0
            while x < size.width {
                var path = Path()
                path.move(to: CGPoint(x: x, y: size.height))
                path.addLine(to: CGPoint(x: x + stripe, y: size.height))
                path.addLine(to: CGPoint(x: x + stripe + size.height, y: 0))
                path.addLine(to: CGPoint(x: x + size.height, y: 0))
                path.closeSubpath()
                let colour: Color = index % 2 == 0 ? .white.opacity(0.35) : .black.opacity(0.35)
                context.fill(path, with: .color(colour))
                x += stripe * 2
                index += 1
            }
            // Circles
            let circles: [(CGFloat, CGFloat, CGFloat, Color)] = [
                (0.12, 0.25, 46, .pink), (0.35, 0.7, 60, .cyan), (0.6, 0.2, 40, .mint),
                (0.82, 0.65, 70, .indigo), (0.95, 0.15, 34, .yellow), (0.5, 0.95, 30, .red),
            ]
            for (cx, cy, r, colour) in circles {
                let rect = CGRect(x: cx * size.width - r, y: cy * size.height - r, width: r * 2, height: r * 2)
                context.fill(Path(ellipseIn: rect), with: .color(colour))
            }
            // No text is drawn. It showed through the glass and looked overlapped with the sample text (on screen, 2026-12-23).
        }
    }
}

/// Preview samples: the same views, filled with the same content, as when the case is shown on screen.
/// They are made and measured outside SwiftUI updates only. The banner card contains SwiftUI buttons (NSHostingView), so forcing layout
/// during a SwiftUI update stalls AttributeGraph (SIGABRT confirmed with layoutSubtreeIfNeeded inside sizeThatFits).
@MainActor
enum PreviewSamples {
    struct Sample {
        /// The view to put in the panel, and its size.
        let view: NSView
        let size: NSSize
        /// Starts the time left from the beginning. Returns the seconds until it runs out.
        let restart: () -> TimeInterval?
    }

    private static let stagePadding: CGFloat = 14
    /// The height of the preview spot. Room for the tallest case in the taller card layout, so that changing either does not resize the page.
    private(set) static var stageHeight: CGFloat = 240

    /// Call when the window is made. The narrowest card is the tallest, as its text wraps first.
    static func measure() {
        let width = NSScreen.screens.map { BannerAreaLayout.cardWidth(screenWidth: $0.visibleFrame.width) }.min() ?? BannerCardView.width
        let heights = CardLayout.allCases.flatMap { layout in
            NotificationTest.allCases.compactMap { make($0, layout: layout, width: width)?.size.height }
        }
        stageHeight = stagePadding * 2 + (heights.max() ?? 0)
    }

    /// nil for a system notification, which macOS draws.
    static func make(_ test: NotificationTest, layout: CardLayout, width: CGFloat) -> Sample? {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let id = UUID()
        if test == .cursorToast, let request = test.requests.first {
            let toast = CursorToastView()
            toast.apply(NotificationItem(id: id, request: request, style: .cursor, receivedAt: Date()))
            let view = pinned(toast)
            view.layoutSubtreeIfNeeded()
            let size = NSSize(width: ceil(min(max(toast.fittingSize.width, 80), CursorToastView.maxWidth)), height: CursorToastView.height)
            return Sample(view: view, size: size) {
                let duration = request.autoDismissInterval(for: .cursor) ?? 0
                let ring = BoardTimeRing.countdown(cardID: id, startedAt: 0, duration: duration, now: 0)
                toast.syncRing(ring, kind: request.kind, reduceMotion: reduceMotion)
                return ring?.remaining
            }
        }
        guard test.previewCard(now: Date(), id: id) != nil else { return nil }
        let card = BannerCardView(width: width, layout: layout)
        let restart: () -> TimeInterval? = {
            guard let (content, ring) = test.previewCard(now: Date(), id: id) else { return nil }
            card.apply(content.content, timed: ring != nil)
            card.syncTimeRing(ring, kind: content.kind, reduceMotion: reduceMotion)
            return ring?.remaining
        }
        _ = restart()
        let view = pinned(card)
        view.layoutSubtreeIfNeeded()
        return Sample(view: view, size: NSSize(width: width, height: ceil(card.fittingSize.height)), restart: restart)
    }
}

/// Attached to an outer box like the real panel (same layout as the controller).
@MainActor
private func pinned(_ view: NSView) -> NSView {
    let container = NSView()
    container.addSubview(view)
    NSLayoutConstraint.activate([
        view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
        view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        view.topAnchor.constraint(equalTo: container.topAnchor),
        view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
    ])
    return container
}

// MARK: - Preview panels

/// A tab controller that reports before and after a tab change.
final class SettingsTabViewController: NSTabViewController {
    var onWillSelect: ((NSTabViewItem?) -> Void)?
    var onDidSelect: ((NSTabViewItem?) -> Void)?

    override func tabView(_ tabView: NSTabView, willSelect tabViewItem: NSTabViewItem?) {
        onWillSelect?(tabViewItem)
        super.tabView(tabView, willSelect: tabViewItem)
    }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        onDidSelect?(tabViewItem)
    }
}

/// The preview spot. Tells PreviewPanels when its size, position or window changes. Does not take the mouse.
final class PreviewAnchorView: NSView {
    weak var panels: PreviewPanels?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        panels?.scheduleUpdate()
    }

    override func viewDidHide() {
        super.viewDidHide()
        panels?.scheduleUpdate()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        panels?.scheduleUpdate()
    }

    override func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(newOrigin)
        panels?.scheduleUpdate()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        panels?.scheduleUpdate()
    }

    override func layout() {
        super.layout()
        panels?.scheduleUpdate()
    }
}

private struct PreviewAnchor: NSViewRepresentable {
    let panels: PreviewPanels
    let sample: PreviewSample

    func makeNSView(context: Context) -> PreviewAnchorView {
        let view = PreviewAnchorView()
        view.panels = panels
        panels.attach(anchor: view, sample: sample)
        return view
    }

    func updateNSView(_ nsView: PreviewAnchorView, context: Context) {
        panels.setSample(sample)
    }
}

/// Shows the preview's sample in the same FloatingPanel as real notifications.
/// Being a child window (.above) of the settings window, it follows when the window moves, never becomes key (canBecomeKey false),
/// and does not go through the notification path (NotificationCoordinator), so it is not left in the recent list.
/// Visible when: the settings window is up and not minimised, and the preview spot is within that window (Appearance tab).
@MainActor
final class PreviewPanels {
    private weak var anchor: PreviewAnchorView?
    private weak var parent: NSWindow?
    private var parentShown = false
    /// False during a tab switch and after switching to a tab other than Appearance. Starts out true.
    private var tabAllowed = true
    private var wanted: PreviewSample?
    /// What the panel was made for, and the width of its card.
    private var built: (sample: PreviewSample, width: CGFloat)?
    private var panel: FloatingPanel?
    /// Starts the sample's time left again. The timer calls it when the time runs out, so that the preview never ends.
    private var restart: (() -> TimeInterval?)?
    private var restartTimer: Timer?
    private var scheduled = false
    private var observers: [NSObjectProtocol] = []

    func attach(anchor: PreviewAnchorView, sample: PreviewSample) {
        self.anchor = anchor
        wanted = sample
        scheduleUpdate()
    }

    func setSample(_ sample: PreviewSample) {
        guard sample != wanted else { return }
        wanted = sample
        scheduleUpdate()
    }

    func parentDidShow(_ window: NSWindow) {
        if parent !== window {
            parent = window
            observe(window)
        }
        parentShown = true
        scheduleUpdate()
    }

    func setTabAllowed(_ allowed: Bool) {
        tabAllowed = allowed
        if allowed { scheduleUpdate() } else { removeAll() }
    }

    func parentWillHide() {
        parentShown = false
        removeAll()
    }

    /// Deferred to the next turn so that panels are not made during a SwiftUI update or layout.
    /// Forcing layout of the SwiftUI buttons inside a banner card during an update stalls AttributeGraph (see PreviewSamples).
    func scheduleUpdate() {
        guard !scheduled else { return }
        scheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.scheduled = false
            self.update()
        }
    }

    func removeAll() {
        restartTimer?.invalidate()
        restartTimer = nil
        restart = nil
        if let panel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
        panel = nil
        built = nil
    }

    private func update() {
        guard tabAllowed, let parent, parentShown, parent.isVisible, !parent.isMiniaturized, let wanted,
              let anchor, anchor.window === parent, !anchor.isHiddenOrHasHiddenAncestor,
              anchor.bounds.width > 0, anchor.bounds.height > 0
        else {
            removeAll()
            return
        }
        // The width the banner area gives cards on this screen.
        let width = BannerAreaLayout.cardWidth(screenWidth: parent.screen?.visibleFrame.width ?? 1440)
        if built?.sample != wanted || built?.width != width {
            removeAll()
            built = (wanted, width)
            if let sample = PreviewSamples.make(wanted.test, layout: wanted.layout, width: width) {
                panel = makePanel(sample.view, size: sample.size, parent: parent)
                restart = sample.restart
                keepRunning()
            }
        }
        guard let panel else { return }

        let stage = parent.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: (stage.midX - size.width / 2).rounded(), y: (stage.midY - size.height / 2).rounded()))

        if panel.parent !== parent {
            parent.addChildWindow(panel, ordered: .above)
            if !panel.isVisible { panel.orderFront(nil) }
            panel.invalidateShadow()
        }
    }

    private func keepRunning() {
        guard let remaining = restart?() else { return }
        let timer = Timer(timeInterval: remaining, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.keepRunning() }
        }
        RunLoop.main.add(timer, forMode: .common)
        restartTimer = timer
    }

    private func makePanel(_ content: NSView, size: NSSize, parent: NSWindow) -> FloatingPanel {
        let panel = FloatingPanel(size: size)
        panel.contentView = content
        panel.setContentSize(size)
        // Keep the look exactly as a real notification; only fit the position to the settings window.
        // Keep it on the same level as the settings window, so that when another app's window covers the settings window it is covered too.
        panel.level = parent.level
        // To move with the settings window in Spaces and Mission Control, follow the parent's behaviour and only exclude it from window cycling.
        // .transient means "floats between Spaces", so on moving to another Space only the samples might follow, or they might vanish in Mission Control.
        panel.collectionBehavior = parent.collectionBehavior.union(.ignoresCycle)
        // It is a sample, so it does not take the mouse, and pressing it does nothing.
        panel.ignoresMouseEvents = true
        return panel
    }

    private func observe(_ window: NSWindow) {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        // A child window follows when the window moves, but when the size changes (tab switch) the spot moves within the window, so refit.
        let names: [Notification.Name] = [
            NSWindow.didResizeNotification,
            NSWindow.didEndLiveResizeNotification,
            NSWindow.didChangeScreenNotification,
            NSWindow.didChangeBackingPropertiesNotification,
        ]
        for name in names {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleUpdate() }
            })
        }
    }
}
