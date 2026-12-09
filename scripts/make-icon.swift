// Draws Murmur's app icon and writes Murmur.icns: a deep violet-to-coral squircle with a white waveform.
// Run: swift scripts/make-icon.swift  (from the repo root)

import AppKit

func render(size: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = size / 1024 // everything below is laid out on Apple's 1024 grid

    // Squircle body (824 pt on the 1024 canvas, like every macOS app icon), with a soft drop shadow.
    let body = NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
    let path = NSBezierPath(roundedRect: body, xRadius: 185 * s, yRadius: 185 * s)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowBlurRadius = 28 * s
    shadow.shadowOffset = NSSize(width: 0, height: -12 * s)
    shadow.set()
    NSColor.black.setFill()
    path.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGradient(colors: [
        NSColor(srgbRed: 0.20, green: 0.13, blue: 0.55, alpha: 1), // deep violet
        NSColor(srgbRed: 0.55, green: 0.24, blue: 0.85, alpha: 1), // purple
        NSColor(srgbRed: 1.00, green: 0.47, blue: 0.42, alpha: 1), // coral
    ])!.draw(in: path, angle: 60)

    // A gentle glow from the top, so it doesn't read flat.
    NSGraphicsContext.saveGraphicsState()
    path.addClip()
    NSGradient(colors: [NSColor.white.withAlphaComponent(0.22), NSColor.white.withAlphaComponent(0)])!
        .draw(in: NSRect(x: body.minX, y: body.midY, width: body.width, height: body.height / 2), angle: -90)
    NSGraphicsContext.restoreGraphicsState()

    // The waveform, white, centred.
    let config = NSImage.SymbolConfiguration(pointSize: 500 * s, weight: .bold)
        .applying(.init(paletteColors: [.white]))
    if let glyph = NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
        let g = glyph.size
        NSGraphicsContext.saveGraphicsState()
        let glow = NSShadow()
        glow.shadowColor = NSColor(srgbRed: 0.15, green: 0.05, blue: 0.35, alpha: 0.45)
        glow.shadowBlurRadius = 24 * s
        glow.shadowOffset = NSSize(width: 0, height: -8 * s)
        glow.set()
        glyph.draw(in: NSRect(x: (size - g.width) / 2, y: (size - g.height) / 2, width: g.width, height: g.height))
        NSGraphicsContext.restoreGraphicsState()
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("Murmur.iconset")
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
        let png = render(size: CGFloat(points * scale)).representation(using: .png, properties: [:])!
        try! png.write(to: iconset.appendingPathComponent(name))
    }
}
let run = Process()
run.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
run.arguments = ["-c", "icns", iconset.path, "-o", "Murmur.icns"]
try! run.run()
run.waitUntilExit()
print(run.terminationStatus == 0 ? "Wrote Murmur.icns" : "iconutil failed")
