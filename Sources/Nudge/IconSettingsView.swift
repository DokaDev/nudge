import AppKit
import SwiftUI
import UniformTypeIdentifiers
import NotifierCore

/// The "Icons" tab of the settings window. Icons shipped with the app (just nudge, read-only) and user icons (add, change style, delete).
struct IconsSettingsView: View {
    @Bindable var library: IconLibrary
    @State private var addingIcon = false

    /// With more user icons than this, scroll within the list so the window does not grow taller.
    private static let rowHeight: CGFloat = 36

    var body: some View {
        Form {
            builtInSection
            customSection
        }
        .formStyle(.grouped)
        // A Form inside a TabView does not report its intrinsic height, so the window shrinks to the height of the tab bar (checked on screen, 2026-12-23).
        // Give it a height and let the Form scroll by itself if the content is longer.
        .frame(width: 540, height: SettingsLayout.formHeight)
        .sheet(isPresented: $addingIcon) {
            AddIconSheet(library: library, isPresented: $addingIcon)
        }
    }

    // MARK: Built-in

    private var builtInSection: some View {
        Section {
            HStack(spacing: 10) {
                IconTile(icon: .nudge, size: 24)
                Text("nudge")
                Spacer()
                Text("Used when no icon is given or the name is unknown.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(height: Self.rowHeight)
        } header: {
            Text("Built-in")
        }
    }

    // MARK: My Icons

    private var customSection: some View {
        Section {
            if library.names.isEmpty {
                Text("No icons yet. Add one to use its name in the icon field.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                // No separate scrolling inside the list. The whole tab scrolls as one (changed 2026-12-23).
                customRows
            }
            HStack {
                Button("Show in Finder") { library.revealInFinder() }
                Spacer()
                Button("Add Icon…") { addingIcon = true }
            }
        } header: {
            Text("My Icons")
        } footer: {
            Text("Send \"icon\": \"name\" to use an icon. Icons are stored as PNG files in \(displayPath(library.directory)), each with a .json file for its style. An unknown or removed name shows the Nudge icon, and the response includes a warning.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var customRows: some View {
        ForEach(library.names, id: \.self) { name in
            HStack(spacing: 10) {
                IconTile(icon: NotifyIcon(rawValue: name), size: 24)
                    // Replacing an icon under the same name changes only the image, so redraw on every reload.
                    .id("\(name)-\(library.revision)")
                Text(name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                IconStyleMenu(style: Binding(
                    get: { library.style(named: name) },
                    set: { library.setStyle($0, for: name) }
                ))
                Button("Remove") { library.remove(name: name) }
            }
            .frame(height: Self.rowHeight)
        }
    }
}

/// Adding a user icon. Takes a name and an image (open panel or drag and drop).
private struct AddIconSheet: View {
    @Bindable var library: IconLibrary
    @Binding var isPresented: Bool

    @State private var name = ""
    @State private var file: URL?
    /// The chosen image as a PNG shrunk to fit within 256x256. Used for both the preview and saving.
    @State private var prepared: Data?
    @State private var preview: NSImage?
    @State private var preparing = false
    @State private var dropTargeted = false
    @State private var saving = false
    @State private var errorMessage: String?
    @State private var iconStyle = UserIconStyle.default
    /// Until a style is picked by hand, follow the style of the icon with the same name (so that Replace keeps it).
    @State private var styleTouched = false

    private var nameProblem: IconCatalogue.NameProblem? { IconCatalogue.checkCustomName(name) }
    private var replacing: Bool { nameProblem == nil && library.names.contains(name) }
    private var canSave: Bool { nameProblem == nil && prepared != nil && !saving && !preparing }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add Icon")
                .font(.headline)

            VStack(alignment: .leading, spacing: 4) {
                TextField("Name", text: $name, prompt: Text("my-service"))
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                if !name.isEmpty, let problem = nameProblem {
                    Text(problem.message)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                } else if replacing {
                    Text("An icon named \"\(name)\" already exists. It will be replaced.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Lowercase letters, digits and hyphens, up to \(IconCatalogue.maxNameLength) characters.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            dropArea

            HStack {
                Text("Style")
                Spacer()
                IconStyleMenu(style: Binding(
                    get: { iconStyle },
                    set: { iconStyle = $0; styleTouched = true }
                ))
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Button("Choose Image…", action: chooseFile)
                Spacer()
                Button("Cancel") { isPresented = false }
                    .keyboardShortcut(.cancelAction)
                Button(replacing ? "Replace" : "Add", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
        }
        .padding(20)
        .frame(width: 400)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: name) {
            guard !styleTouched else { return }
            iconStyle = library.names.contains(name) ? library.style(named: name) : .default
        }
    }

    private var dropArea: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                .foregroundStyle(dropTargeted ? Color.accentColor : Color.secondary.opacity(0.6))
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(dropTargeted ? Color.accentColor.opacity(0.08) : Color.clear)
                )
            if preparing {
                ProgressView()
                    .controlSize(.small)
            } else if let preview {
                HStack(spacing: 12) {
                    // Preview with the same look as a banner (the chosen Style).
                    PreviewTile(image: preview, iconStyle: iconStyle, size: 56)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(file?.lastPathComponent ?? "")
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text("Drop another image to change it.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
            } else {
                VStack(spacing: 4) {
                    Image(systemName: "photo.badge.plus")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("Drop an image here")
                        .foregroundStyle(.secondary)
                    Text("PNG, JPEG, HEIC, TIFF, GIF or PDF, up to 10 MB")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .frame(height: 104)
        .contentShape(Rectangle())
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in pick(url) }
            }
            return true
        }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .pdf]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose an image for the icon"
        if panel.runModal() == .OK, let url = panel.url {
            pick(url)
        }
    }

    private func pick(_ url: URL) {
        file = url
        prepared = nil
        preview = nil
        errorMessage = nil
        preparing = true
        if name.isEmpty {
            name = Self.suggestedName(from: url)
        }
        // Do not expand the original as it is. Make a size-limited, shrunken PNG off the main thread and preview that.
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                IconImporter.pngData(from: url)
            }.value
            // Discard if another image was chosen in the meantime.
            guard file == url else { return }
            preparing = false
            switch result {
            case .success(let data):
                prepared = data
                preview = NSImage(data: data)
            case .failure(let error):
                errorMessage = error.message
            }
        }
    }

    private func save() {
        guard canSave, let prepared else { return }
        saving = true
        errorMessage = nil
        let target = name
        Task {
            let result = await library.add(name: target, pngData: prepared, style: iconStyle)
            saving = false
            switch result {
            case .success: isPresented = false
            case .failure(let error): errorMessage = error.message
            }
        }
    }

    /// Makes a name that satisfies the rules from a file name. E.g. "My Logo.png" -> "my-logo".
    static func suggestedName(from url: URL) -> String {
        let stem = url.deletingPathExtension().lastPathComponent.lowercased()
        var result = ""
        for scalar in stem.unicodeScalars {
            let allowed = ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar)
            if allowed {
                result.unicodeScalars.append(scalar)
            } else if !result.isEmpty, !result.hasSuffix("-") {
                result += "-"
            }
        }
        while result.hasSuffix("-") { result.removeLast() }
        let trimmed = String(result.prefix(IconCatalogue.maxNameLength))
        return trimmed.hasSuffix("-") ? String(trimmed.dropLast()) : trimmed
    }
}

/// An icon drawn with the same KindIconView as banners (without a status badge). Used in the settings window list.
private struct IconTile: NSViewRepresentable {
    let icon: NotifyIcon
    let size: CGFloat

    func makeNSView(context: Context) -> KindIconView {
        let view = KindIconView(size: size, style: .app, showsBadge: false)
        view.apply(KindAppearance.of(.info), icon: icon)
        return view
    }

    func updateNSView(_ nsView: KindIconView, context: Context) {
        nsView.apply(KindAppearance.of(.info), icon: icon)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: KindIconView, context: Context) -> CGSize? {
        CGSize(width: size, height: size)
    }
}

/// The style menu for one icon. Background (tile colour, or filled with no tile) and image size.
private struct IconStyleMenu: View {
    @Binding var style: UserIconStyle

    private enum Background: Hashable {
        case tile(UserIconStyle.Tile)
        case fill
    }

    private static let sizes: [Double] = [0.64, 0.8, 1.0]

    private var background: Binding<Background> {
        Binding(
            get: { style.layout == .fill ? .fill : .tile(style.tile) },
            set: { choice in
                var next = style
                switch choice {
                case .fill:
                    next.layout = .fill
                case .tile(let tile):
                    next.layout = .tile
                    next.tile = tile
                }
                style = next
            }
        )
    }

    private var scale: Binding<Double> {
        Binding(get: { style.scale }, set: { value in
            var next = style
            next.scale = value
            style = next
        })
    }

    private var backgroundChoices: [Background] {
        var choices = UserIconStyle.Tile.presets.map(Background.tile)
        // If the sidecar specifies #RRGGBB, keep that colour selectable too.
        if case .colour = style.tile { choices.append(.tile(style.tile)) }
        choices.append(.fill)
        return choices
    }

    private var sizeChoices: [Double] {
        Self.sizes.contains(style.scale) ? Self.sizes : (Self.sizes + [style.scale]).sorted()
    }

    var body: some View {
        Menu {
            Picker("Background", selection: background) {
                ForEach(backgroundChoices, id: \.self) { choice in
                    Text(Self.label(choice)).tag(choice)
                }
            }
            .pickerStyle(.inline)
            Picker("Logo Size", selection: scale) {
                ForEach(sizeChoices, id: \.self) { value in
                    Text(Self.percent(value)).tag(value)
                }
            }
            .pickerStyle(.inline)
            .disabled(style.layout == .fill)
        } label: {
            Text(summary)
        }
        .menuStyle(.button)
        .fixedSize()
        .help("Choose how this icon is drawn in banners")
    }

    private var summary: String {
        switch style.layout {
        case .fill: return Self.label(.fill)
        case .tile: return "\(Self.label(.tile(style.tile))), \(Self.percent(style.scale))"
        }
    }

    private static func label(_ choice: Background) -> String {
        switch choice {
        case .fill: return "Full Bleed"
        case .tile(.dark): return "Dark Tile"
        case .tile(.purple): return "Purple Tile"
        case .tile(.orange): return "Orange Tile"
        case .tile(.magenta): return "Magenta Tile"
        case .tile(.colour(let rgb)): return "\(rgb.hex) Tile"
        }
    }

    private static func percent(_ value: Double) -> String {
        "\(Int((value * 100).rounded()))%"
    }
}

/// Preview of a not-yet-saved image drawn in the chosen style (without a status badge).
private struct PreviewTile: NSViewRepresentable {
    let image: NSImage
    let iconStyle: UserIconStyle
    let size: CGFloat

    func makeNSView(context: Context) -> KindIconView {
        let view = KindIconView(size: size, style: .app, showsBadge: false)
        view.apply(KindAppearance.of(.info), mark: image, iconStyle: iconStyle, name: "Preview")
        return view
    }

    func updateNSView(_ nsView: KindIconView, context: Context) {
        nsView.apply(KindAppearance.of(.info), mark: image, iconStyle: iconStyle, name: "Preview")
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: KindIconView, context: Context) -> CGSize? {
        CGSize(width: size, height: size)
    }
}

/// A path with the home folder shortened to ~.
private func displayPath(_ url: URL) -> String {
    let path = url.path
    let home = NSHomeDirectory()
    return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
}
