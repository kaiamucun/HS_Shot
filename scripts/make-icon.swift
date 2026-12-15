import AppKit

// Use the exact same bundled artwork as the workspace. Keep its face large
// enough for Finder's 16 pt representation and preserve the original aspect ratio.
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let artwork = root.appendingPathComponent("Sources/HSShot/Resources/ShotMascot.png")
guard CommandLine.arguments.count == 2, let dog = NSImage(contentsOf: artwork),
      let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024,
                                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
      let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
    fatalError("Expected a readable ShotMascot.png and an output path")
}
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = context
context.imageInterpolation = .high
let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824),
                        xRadius: 185, yRadius: 185)
NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowColor = NSColor.black.withAlphaComponent(0.23)
shadow.shadowOffset = NSSize(width: 0, height: -10)
shadow.shadowBlurRadius = 19
shadow.set()
NSColor.white.setFill()
tile.fill()
NSGraphicsContext.restoreGraphicsState()
tile.addClip()
let sky = NSGradient(starting: NSColor(srgbRed: 0.42, green: 0.75, blue: 1, alpha: 1),
                     ending: NSColor(srgbRed: 0.09, green: 0.31, blue: 0.79, alpha: 1))!
sky.draw(in: tile, angle: -90)
let height = 1160.0
let width = height * dog.size.width / dog.size.height
dog.draw(in: NSRect(x: 512 - width * 0.50, y: 900 - height, width: width, height: height),
         from: .zero, operation: .sourceOver, fraction: 1)
NSColor.white.withAlphaComponent(0.22).setStroke()
tile.lineWidth = 7
tile.stroke()
NSGraphicsContext.restoreGraphicsState()
guard let png = bitmap.representation(using: .png, properties: [:]) else { fatalError("Cannot encode AppIcon") }
try png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]), options: .atomic)
