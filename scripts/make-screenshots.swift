// Puts real window captures of NotchFPS on a drawn display with a notch. Only the backdrop is drawn:
// macOS screenshots never contain the notch, and a plain backdrop keeps private windows out of the picture.
// swift scripts/make-screenshots.swift out.png pill.png [menu.png dx dy]   still image
// swift scripts/make-screenshots.swift out.gif frame1.png frame2.png …     animation, 0.47 s per frame
// Captures: screencapture -x -o -l <window id> pill.png
import AppKit
import UniformTypeIdentifiers

let args = Array(CommandLine.arguments.dropFirst())
let gif = args[0].hasSuffix(".gif")
let width = 1160, height = gif ? 200 : 400, top = height - 44   // pixels, two per point; "top" is the screen's upper edge

func compose(_ pill: String, menu: (String, Double, Double)? = nil) -> CGImage {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    // A GIF has 256 colours: a flat backdrop stays clean there
    let from = gif ? NSColor(srgbRed: 0.24, green: 0.26, blue: 0.47, alpha: 1) : NSColor(srgbRed: 0.16, green: 0.23, blue: 0.42, alpha: 1)
    let to = gif ? from : NSColor(srgbRed: 0.35, green: 0.29, blue: 0.52, alpha: 1)
    NSGradient(colors: [from, to])!
        .draw(in: NSRect(x: 0, y: 0, width: width, height: top), angle: 0)
    NSColor(white: 0, alpha: 0.18).setFill()
    NSRect(x: 0, y: top - 64, width: width, height: 64).fill(using: .sourceOver)
    NSColor.black.setFill()
    NSRect(x: 0, y: top, width: width, height: height - top).fill()
    // Notch: 185 x 32 pt, as on a 16-inch MacBook Pro
    let notch = NSRect(x: width / 2 - 185, y: top - 64, width: 370, height: 64)
    NSBezierPath(roundedRect: NSRect(x: notch.minX, y: notch.minY, width: notch.width, height: 90), xRadius: 18, yRadius: 18).fill()
    func put(_ file: String, x: Double, top y: Double) {
        let image = NSImage(contentsOfFile: file)!, r = image.representations[0]
        image.draw(in: NSRect(x: x, y: y - Double(r.pixelsHigh), width: Double(r.pixelsWide), height: Double(r.pixelsHigh)))
    }
    let left = notch.minX - 12 - Double(NSImage(contentsOfFile: pill)!.representations[0].pixelsWide)
    if let (file, dx, dy) = menu { put(file, x: left + dx * 2, top: Double(top) - dy * 2) }
    put(pill, x: left, top: Double(top) - 10)
    NSGraphicsContext.restoreGraphicsState()
    return rep.cgImage!
}

let type = gif ? UTType.gif : UTType.png
let images = gif ? args.dropFirst().map { compose($0) }
                 : [compose(args[1], menu: args.count > 4 ? (args[2], Double(args[3])!, Double(args[4])!) : nil)]
let out = CGImageDestinationCreateWithURL(URL(fileURLWithPath: args[0]) as CFURL, type.identifier as CFString, images.count, nil)!
if gif { CGImageDestinationSetProperties(out, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary) }
for i in images { CGImageDestinationAddImage(out, i, (gif ? [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.47]] : [:]) as CFDictionary) }
exit(CGImageDestinationFinalize(out) ? 0 : 1)
