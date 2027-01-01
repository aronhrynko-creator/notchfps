// Draws the app icon and writes Resources/AppIcon.icns.
// Run from the project folder: swift scripts/make-icon.swift
import AppKit

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let c = NSGraphicsContext.current!.cgContext
    c.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)

    // Standard macOS icon body: 824 pt square with 100 pt margins
    let body = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGradient(colors: [NSColor(srgbRed: 0.17, green: 0.20, blue: 0.27, alpha: 1),
                        NSColor(srgbRed: 0.05, green: 0.06, blue: 0.09, alpha: 1)])!.draw(in: body, angle: -90)
    body.addClip()

    // The notch
    NSColor.black.setFill()
    NSBezierPath(roundedRect: NSRect(x: 352, y: 812, width: 320, height: 160), xRadius: 44, yRadius: 44).fill()

    // Speed gauge: dim track, green arc, needle
    let centre = NSPoint(x: 512, y: 410), radius: CGFloat = 250
    func arc(_ from: CGFloat, _ to: CGFloat, _ color: NSColor) {
        let p = NSBezierPath()
        p.appendArc(withCenter: centre, radius: radius, startAngle: from, endAngle: to, clockwise: true)
        p.lineWidth = 64; p.lineCapStyle = .round
        color.setStroke(); p.stroke()
    }
    let green = NSColor(srgbRed: 0.20, green: 0.84, blue: 0.36, alpha: 1)
    arc(205, -25, NSColor(white: 1, alpha: 0.13))
    arc(205, 38, green)
    let needle = NSBezierPath()
    needle.move(to: centre)
    needle.line(to: NSPoint(x: centre.x + 165 * cos(38 * .pi / 180), y: centre.y + 165 * sin(38 * .pi / 180)))
    needle.lineWidth = 40; needle.lineCapStyle = .round
    NSColor.white.setStroke(); needle.stroke()
    NSColor.white.setFill()
    NSBezierPath(ovalIn: NSRect(x: centre.x - 46, y: centre.y - 46, width: 92, height: 92)).fill()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let set = FileManager.default.temporaryDirectory.appendingPathComponent("NotchFPS-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: set.appendingPathComponent("icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: set.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", set.path, "-o", "Resources/AppIcon.icns"]
try tool.run(); tool.waitUntilExit()
try draw(256).write(to: URL(fileURLWithPath: "docs/icon.png"))
try FileManager.default.removeItem(at: set)
exit(tool.terminationStatus)
