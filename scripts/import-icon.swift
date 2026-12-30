// Cleanly crops a picture file (1024 square PNG with a rounded-rectangle body) to the macOS app icon grid and makes AppIcon.icns.
// Debris outside the body (traces of transparency processing in the source image) is cut away with a rounded-rectangle mask.
// Usage: swift scripts/import-icon.swift <source.png> Support/AppIcon.icns [corner ratio, default 0.2237]
import AppKit

let args = CommandLine.arguments
guard args.count >= 3, let src = NSImage(contentsOfFile: args[1]),
      let cg = src.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    print("Usage: swift scripts/import-icon.swift <source.png> <output.icns>"); exit(1)
}
let out = args[2]

// Find the body: the range of rows and columns in which opaque (alpha > 200) pixels make up more than half the line.
let w = cg.width, h = cg.height
var data = [UInt8](repeating: 0, count: w * h * 4)
let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
func alpha(_ x: Int, _ y: Int) -> UInt8 { data[(y * w + x) * 4 + 3] }
var rows: [Int] = [], cols: [Int] = []
for y in 0..<h { var c = 0; for x in 0..<w where alpha(x, y) > 200 { c += 1 }; if c > w / 3 { rows.append(y) } }
for x in 0..<w { var c = 0; for y in 0..<h where alpha(x, y) > 200 { c += 1 }; if c > h / 3 { cols.append(x) } }
guard let top = rows.first, let bottom = rows.last, let left = cols.first, let right = cols.last else { print("Could not find the body"); exit(1) }
// In CGContext coordinates 0 is at the bottom. Body rectangle (source pixel coordinates, bottom origin).
let body = CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
print("Body: \(body)")

let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("NudgeImport.iconset")
try? FileManager.default.removeItem(at: tmp)
try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    let inset = s * 100 / 1024
    let target = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    // The source picture's body corners are rounder than the macOS standard (0.2237), so cropping with a smaller ratio lets the backing plate show at the corners.
    let radius = target.width * (args.count > 3 ? CGFloat(Double(args[3]) ?? 0.2237) : 0.2237)
    let clip = NSBezierPath(roundedRect: target, xRadius: radius, yRadius: radius)
    // Shadow
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
    shadow.shadowBlurRadius = s * 0.02
    shadow.shadowOffset = NSSize(width: 0, height: -s * 0.008)
    shadow.set()
    NSColor(srgbRed: 0.33, green: 0.16, blue: 0.85, alpha: 1).setFill()
    clip.fill()
    NSGraphicsContext.restoreGraphicsState()
    // Crop just the body and draw it to fit the target (the outer debris falls outside the mask and disappears).
    NSGraphicsContext.saveGraphicsState()
    clip.addClip()
    if let cropped = cg.cropping(to: CGRect(x: body.minX, y: CGFloat(h) - body.maxY, width: body.width, height: body.height)) {
        // Draw the body slightly larger so that the semi-transparent rim at the edge falls outside the mask.
        NSGraphicsContext.current?.cgContext.draw(cropped, in: target.insetBy(dx: -target.width * 0.02, dy: -target.height * 0.02))
    }
    NSGraphicsContext.restoreGraphicsState()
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
