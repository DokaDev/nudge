// Draws the Nudge app icon (AppIcon.icns). Same shape as the built-in default icon nudge (purple tile + white bell).
// Usage: swift scripts/make-icon.swift Support/AppIcon.icns
import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Support/AppIcon.icns"
let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("NudgeIcon.iconset")
try? FileManager.default.removeItem(at: tmp)
try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    // macOS icon grid: an 824 body within a 1024 canvas, corner radius about 185.
    let inset = s * 100 / 1024
    let body = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = body.width * 0.2237
    let path = NSBezierPath(roundedRect: body, xRadius: radius, yRadius: radius)
    // Body shadow
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
    shadow.shadowBlurRadius = s * 0.02
    shadow.shadowOffset = NSSize(width: 0, height: -s * 0.008)
    shadow.set()
    NSColor(srgbRed: 0.31, green: 0.25, blue: 0.86, alpha: 1).setFill()
    path.fill()
    NSGraphicsContext.restoreGraphicsState()
    // Purple gradient (lighter at the top)
    let gradient = NSGradient(starting: NSColor(srgbRed: 0.49, green: 0.47, blue: 1.0, alpha: 1),
                              ending: NSColor(srgbRed: 0.29, green: 0.22, blue: 0.84, alpha: 1))!
    gradient.draw(in: path, angle: -90)
    // Soft light at the top
    NSGraphicsContext.saveGraphicsState()
    path.addClip()
    let gloss = NSGradient(starting: NSColor.white.withAlphaComponent(0.18), ending: NSColor.white.withAlphaComponent(0))!
    gloss.draw(in: NSRect(x: body.minX, y: body.midY, width: body.width, height: body.height / 2), angle: -90)
    NSGraphicsContext.restoreGraphicsState()
    // White bell (SF Symbol bell.fill)
    let config = NSImage.SymbolConfiguration(pointSize: body.width * 0.5, weight: .semibold)
        .applying(.init(paletteColors: [.white]))
    if let bell = NSImage(systemSymbolName: "bell.fill", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
        let size = bell.size
        let scale = (body.width * 0.52) / max(size.width, size.height)
        let w = size.width * scale, h = size.height * scale
        let rect = NSRect(x: body.midX - w / 2, y: body.midY - h / 2 - body.height * 0.01, width: w, height: h)
        NSGraphicsContext.saveGraphicsState()
        let bs = NSShadow()
        bs.shadowColor = NSColor.black.withAlphaComponent(0.18)
        bs.shadowBlurRadius = s * 0.015
        bs.shadowOffset = NSSize(width: 0, height: -s * 0.006)
        bs.set()
        bell.draw(in: rect)
        NSGraphicsContext.restoreGraphicsState()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    try render(base).write(to: tmp.appendingPathComponent("icon_\(base)x\(base).png"))
    try render(base * 2).write(to: tmp.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", tmp.path, "-o", out]
try p.run(); p.waitUntilExit()
try render(1024).write(to: URL(fileURLWithPath: (out as NSString).deletingPathExtension + "-1024.png"))
print("Created: \(out)")
