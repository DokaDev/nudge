import AppKit
import ImageIO
import Observation
import Synchronization
import UniformTypeIdentifiers
import NotifierCore

/// User icons. ~/Library/Application Support/Nudge/icons/<name>.png is the source, and the <name>.json beside it (sidecar) is how to draw it.
/// With no sidecar or a wrong one, draw with the default style (64% on a dark tile) (UserIconStyle).
/// The folder is authoritative, so it is reread at launch, on add and delete, and when the folder or a PNG in it changes (including files added by hand).
/// The folder can be changed with the env var NUDGE_ICONS_DIR (when running a separate test copy).
@MainActor
@Observable
final class IconLibrary {
    static let shared = IconLibrary()
    static let directoryEnvironmentKey = "NUDGE_ICONS_DIR"
    /// Reread once it has been this quiet after a change. Avoids reading repeatedly while copying goes on.
    private static let reloadDelay: Duration = .milliseconds(300)
    /// How long to wait before recreating the folder after it is deleted or moved. It may be in the middle of being swapped as a whole.
    private static let rearmDelay: Duration = .milliseconds(500)

    /// User icons in name order.
    private(set) var names: [String] = []
    /// Bumped on every reread. Makes the settings window redraw even when an image is replaced under the same name.
    private(set) var revision = 0
    @ObservationIgnored private var images: [String: NSImage] = [:]
    @ObservationIgnored private var styles: [String: UserIconStyle] = [:]
    @ObservationIgnored let directory: URL
    /// The name list read on the HTTP queue. The parser does not read files, so the app passes this value.
    nonisolated let snapshot = IconNameSnapshot()
    @ObservationIgnored private var directoryWatcher: DispatchSourceFileSystemObject?
    /// The (device, inode) of the watched folder. Used to tell whether a new folder has appeared at the same path.
    @ObservationIgnored private var watchedDirectoryID: FileID?
    /// One per PNG file. A change to file contents only (overwrite, still being written) sends no event to the folder.
    @ObservationIgnored private var fileWatchers: [DispatchSourceFileSystemObject] = []
    @ObservationIgnored private var pendingReload: Task<Void, Never>?
    @ObservationIgnored private var pendingRearm: Task<Void, Never>?
    /// The last read started. Stops an older read that finishes late from overwriting newer results.
    @ObservationIgnored private var reloadGeneration = 0

    init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        if let custom = environment[Self.directoryEnvironmentKey]?.trimmingCharacters(in: .whitespaces), !custom.isEmpty {
            directory = URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appending(path: "Library/Application Support")
            directory = support.appending(path: "Nudge/icons", directoryHint: .isDirectory)
        }
    }

    /// Once at app launch. Creates the folder, then watches and reads.
    /// The returned Task finishes when the first read (name list and images) does. The server opens after waiting for it.
    @discardableResult
    func start() -> Task<Void, Never> {
        ensureDirectory()
        watchDirectory()
        return reload()
    }

    func image(named name: String) -> NSImage? {
        images[name]
    }

    func contains(_ name: String) -> Bool {
        images[name] != nil
    }

    /// How to draw it. The default style if the sidecar is missing or wrong.
    func style(named name: String) -> UserIconStyle {
        styles[name] ?? .default
    }

    /// Rereads the folder. Counts only .png files whose names follow the rules, do not clash with app icons and can be read as images.
    /// Images are read off the main thread, and files added by hand also go through the same size limit as adding, shrunk to fit within 256x256.
    @discardableResult
    func reload() -> Task<Void, Never> {
        pendingReload?.cancel()
        pendingReload = nil
        reloadGeneration += 1
        let generation = reloadGeneration
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )) ?? []
        let pngs = files.filter { $0.pathExtension.lowercased() == "png" }
        let byStem = Dictionary(pngs.map { ($0.deletingPathExtension().lastPathComponent, $0) }, uniquingKeysWith: { a, _ in a })
        let targets = IconCatalogue.customNames(fromFileStems: byStem.keys).reduce(into: [String: URL]()) { result, name in
            result[name] = byStem[name]
        }
        let sidecars = targets.mapValues { $0.deletingPathExtension().appendingPathExtension("json") }
        // Watch the files before reading. A file still being written that cannot be read this time is reread when the write finishes.
        // Watch sidecars too (so that a style edited by hand shows at once).
        watchFiles(Array(targets.values) + sidecars.values.filter { FileManager.default.fileExists(atPath: $0.path) })
        return Task {
            let (decoded, readStyles) = await Task.detached(priority: .utility) {
                (targets.mapValues { IconImporter.pngData(from: $0) }, sidecars.mapValues { Self.readStyle(at: $0) })
            }.value
            guard generation == reloadGeneration else { return }
            apply(decoded, styles: readStyles)
        }
    }

    /// Reads the sidecar. Default style if absent; if wrong, log it and use the default style.
    nonisolated private static func readStyle(at url: URL) -> UserIconStyle {
        guard FileManager.default.fileExists(atPath: url.path) else { return .default }
        if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > UserIconStyle.maxSidecarBytes {
            Log.error("Icon sidecar too large, using the default style: \(url.lastPathComponent)")
            return .default
        }
        guard let data = try? Data(contentsOf: url), let style = UserIconStyle.parse(data) else {
            Log.error("Could not read icon sidecar, using the default style: \(url.lastPathComponent)")
            return .default
        }
        return style
    }

    private func apply(_ decoded: [String: Result<Data, IconImportError>], styles readStyles: [String: UserIconStyle]) {
        var loaded: [String: NSImage] = [:]
        for (name, result) in decoded {
            switch result {
            case .success(let data):
                if let image = NSImage(data: data), image.isValid {
                    loaded[name] = image
                } else {
                    Log.error("Could not read user icon: \(name).png")
                }
            case .failure(let error):
                Log.error("Could not read user icon: \(name).png: \(error.message)")
            }
        }
        images = loaded
        styles = readStyles.filter { loaded[$0.key] != nil }
        revision += 1
        let sorted = loaded.keys.sorted()
        if sorted != names {
            names = sorted
            Log.info("User icons: \(sorted.isEmpty ? "none" : sorted.joined(separator: ", "))")
        }
        snapshot.set(Set(sorted))
    }

    /// Saves a PNG fitted within 256x256 (the result of IconImporter.pngData) as <name>.png and the drawing style as <name>.json.
    /// Replaces one of the same name (confirmed on screen with Replace).
    func add(name: String, pngData data: Data, style: UserIconStyle) async -> Result<Void, IconImportError> {
        if let problem = IconCatalogue.checkCustomName(name) {
            return .failure(.name(problem))
        }
        // If the folder was deleted or moved, recreate it and watch it again.
        rearmIfNeeded()
        let target = fileURL(for: name)
        do {
            // Write the sidecar first, so the style shows the moment the PNG does.
            // atomic: write to a temporary file then swap it in, so half-written files are never read.
            try style.sidecarData().write(to: sidecarURL(for: name), options: .atomic)
            try data.write(to: target, options: .atomic)
        } catch {
            return .failure(.writeFailed(error.localizedDescription))
        }
        Log.info("User icon saved: \(target.path)")
        await reload().value
        return .success(())
    }

    /// Changes only the drawing style (rewrites the sidecar).
    func setStyle(_ style: UserIconStyle, for name: String) {
        guard names.contains(name), style != self.style(named: name) else { return }
        do {
            try style.sidecarData().write(to: sidecarURL(for: name), options: .atomic)
            Log.info("User icon style: \(name) \(String(decoding: style.sidecarData(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))")
        } catch {
            Log.error("Could not save user icon style: \(name): \(error)")
        }
        reload()
    }

    func remove(name: String) {
        guard names.contains(name) else { return }
        do {
            try FileManager.default.removeItem(at: fileURL(for: name))
            Log.info("User icon deleted: \(name)")
        } catch {
            Log.error("Could not delete user icon: \(name): \(error)")
        }
        let sidecar = sidecarURL(for: name)
        if FileManager.default.fileExists(atPath: sidecar.path) {
            do {
                try FileManager.default.removeItem(at: sidecar)
            } catch {
                Log.error("Could not delete icon sidecar: \(name).json: \(error)")
            }
        }
        reload()
    }

    func revealInFinder() {
        rearmIfNeeded()
        NSWorkspace.shared.activateFileViewerSelecting([directory])
    }

    private func fileURL(for name: String) -> URL {
        directory.appending(path: "\(name).png", directoryHint: .notDirectory)
    }

    private func sidecarURL(for name: String) -> URL {
        directory.appending(path: "\(name).json", directoryHint: .notDirectory)
    }

    private func ensureDirectory() {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            Log.error("Could not create the icon folder: \(directory.path): \(error)")
        }
    }

    private func scheduleReload() {
        pendingReload?.cancel()
        pendingReload = Task {
            try? await Task.sleep(for: Self.reloadDelay)
            guard !Task.isCancelled else { return }
            reload()
        }
    }

    /// Rereads when files appear in or vanish from the folder. Files added by hand are counted without a relaunch.
    /// If the folder itself is deleted or moved (including to the Bin), recreate it at the same path and watch it again.
    private func watchDirectory() {
        directoryWatcher?.cancel()
        directoryWatcher = nil
        watchedDirectoryID = nil
        let fd = open(directory.path, O_EVTONLY)
        guard fd >= 0 else {
            Log.error("Cannot watch the icon folder: \(directory.path)")
            return
        }
        var info = stat()
        if fstat(fd, &info) == 0 {
            watchedDirectoryID = FileID(device: info.st_dev, inode: info.st_ino)
        }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let event = self.directoryWatcher?.data else { return }
                if event.contains(.delete) || event.contains(.rename) {
                    self.directoryMoved()
                } else {
                    self.scheduleReload()
                }
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        directoryWatcher = source
    }

    private func directoryMoved() {
        Log.info("Icon folder deleted or moved: \(directory.path)")
        directoryWatcher?.cancel()
        directoryWatcher = nil
        watchedDirectoryID = nil
        pendingRearm?.cancel()
        pendingRearm = Task {
            try? await Task.sleep(for: Self.rearmDelay)
            guard !Task.isCancelled else { return }
            rearmIfNeeded()
        }
    }

    /// If the watched folder differs from the folder now at the path (deleted and recreated, or swapped), watch and read again.
    private func rearmIfNeeded() {
        ensureDirectory()
        guard directoryWatcher == nil || Self.fileID(of: directory) != watchedDirectoryID else { return }
        pendingRearm?.cancel()
        pendingRearm = nil
        watchDirectory()
        reload()
    }

    /// Watches each PNG (and sidecar) for content changes (write, extend), deletion and renaming. Reopened on every read
    /// (a swapped-in file has a different inode, so the old watch cannot see it).
    private func watchFiles(_ urls: [URL]) {
        for source in fileWatchers { source.cancel() }
        fileWatchers = []
        for url in urls {
            let fd = open(url.path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename], queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.scheduleReload() }
            }
            source.setCancelHandler { close(fd) }
            source.resume()
            fileWatchers.append(source)
        }
    }

    private static func fileID(of url: URL) -> FileID? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        return FileID(device: info.st_dev, inode: info.st_ino)
    }
}

private struct FileID: Equatable {
    var device: dev_t
    var inode: ino_t
}

/// The user icon names read on the HTTP queue. Changed on the main actor and read from anywhere.
final class IconNameSnapshot: Sendable {
    private let names = Mutex<Set<String>>([])

    func get() -> Set<String> {
        names.withLock { $0 }
    }

    func set(_ value: Set<String>) {
        names.withLock { $0 = value }
    }
}

/// Why an icon could not be added. message is shown as it is in the settings window.
enum IconImportError: Error, Equatable {
    case name(IconCatalogue.NameProblem)
    case notAFile
    case tooLarge(Int)
    case tooManyPixels(width: Int, height: Int)
    case unreadable
    case writeFailed(String)

    var message: String {
        switch self {
        case .name(let problem): return problem.message
        case .notAFile: return "Choose an image file."
        case .tooLarge(let bytes):
            let size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
            return "This file is \(size). Use an image of 10 MB or less."
        case .tooManyPixels(let width, let height):
            return "This image is \(width) x \(height) pixels. Use one up to \(IconImporter.maxSourceSide) pixels per side and \(IconImporter.maxSourcePixels / 1_000_000) megapixels."
        case .unreadable: return "Couldn't read this image. Use PNG, JPEG, HEIC, TIFF, GIF or PDF."
        case .writeFailed(let reason): return "Couldn't save the icon: \(reason)"
        }
    }
}

/// Turns a chosen image (or a PNG added to the folder by hand) into an icon PNG. Call it off the main thread.
enum IconImporter {
    static let maxFileBytes = 10 * 1024 * 1024
    static let maxPixelSize = 256
    /// Even a small file uses a lot of memory when expanded if it has many pixels (PNG cannot be read downscaled, so the whole thing is expanded).
    /// Filter by the width and height in the header before expanding.
    static let maxSourceSide = 16_384
    static let maxSourcePixels = 50_000_000

    static func pngData(from url: URL) -> Result<Data, IconImportError> {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true else {
            return .failure(.notAFile)
        }
        if let size = values.fileSize, size > maxFileBytes {
            return .failure(.tooLarge(size))
        }
        let image: CGImage
        if let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
           CGImageSourceGetCount(source) > 0,
           let type = CGImageSourceGetType(source) as String?,
           // PDF is drawn as vectors on the NSImage path below.
           UTType(type)?.conforms(to: .pdf) != true {
            switch rasterImage(from: source) {
            case .success(let value): image = value
            case .failure(let error): return .failure(error)
            }
        } else if let vector = vectorImage(from: url) {
            image = vector
        } else {
            return .failure(.unreadable)
        }
        guard let data = pngData(image) else { return .failure(.unreadable) }
        return .success(data)
    }

    /// Images ImageIO can read, such as PNG, JPEG, HEIC, TIFF and GIF (first frame). Shrunk if larger than 256, otherwise left as is.
    /// Applies rotation information (EXIF). If there are too many pixels, rejects without expanding.
    private static func rasterImage(from source: CGImageSource) -> Result<CGImage, IconImportError> {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0
        else { return .failure(.unreadable) }
        if width > maxSourceSide || height > maxSourceSide || width * height > maxSourcePixels {
            return .failure(.tooManyPixels(width: width, height: height))
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(maxPixelSize, max(width, height)),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return .failure(.unreadable)
        }
        return .success(image)
    }

    /// PDF (first page), and SVG if NSImage can read it. Being vectors, drawn to fill 256.
    private static func vectorImage(from url: URL) -> CGImage? {
        guard let image = NSImage(contentsOf: url), image.isValid,
              image.size.width > 0, image.size.height > 0 else { return nil }
        let limit = CGFloat(maxPixelSize)
        let scale = min(limit / image.size.width, limit / image.size.height)
        let width = max(1, Int((image.size.width * scale).rounded()))
        let height = max(1, Int((image.size.height * scale).rounded()))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: NSRect(x: 0, y: 0, width: width, height: height), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }

    private static func pngData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
