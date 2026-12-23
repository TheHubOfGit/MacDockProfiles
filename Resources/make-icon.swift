// Draws the app icon. Usage: swift make-icon.swift <output.iconset>
import AppKit
let out = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
func rounded(_ r: NSRect, _ radius: CGFloat) -> NSBezierPath { NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius) }
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = size * scale
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current!.cgContext.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
        NSGradient(starting: NSColor(srgbRed: 0.10, green: 0.16, blue: 0.30, alpha: 1),
                   ending: NSColor(srgbRed: 0.22, green: 0.42, blue: 0.68, alpha: 1))!
            .draw(in: rounded(NSRect(x: 100, y: 100, width: 824, height: 824), 185), angle: 90)
        for (y, alpha) in [(CGFloat(560), 0.35), (CGFloat(260), 1.0)] {
            NSColor(white: 1, alpha: 0.22 * alpha + 0.04).setFill()
            rounded(NSRect(x: 190, y: y, width: 644, height: 220), 64).fill()
            let colors: [NSColor] = [.init(srgbRed: 1, green: 0.72, blue: 0.30, alpha: alpha),
                                     .init(srgbRed: 0.98, green: 0.98, blue: 1, alpha: alpha),
                                     .init(srgbRed: 0.40, green: 0.85, blue: 0.70, alpha: alpha)]
            for (i, color) in colors.enumerated() {
                color.setFill()
                rounded(NSRect(x: 235 + CGFloat(i) * 202, y: y + 35, width: 150, height: 150), 38).fill()
            }
        }
        NSGraphicsContext.current!.flushGraphics()
        try rep.representation(using: .png, properties: [:])!
            .write(to: out.appendingPathComponent("icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"))
    }
}
