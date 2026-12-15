import AppKit
import SwiftUI

struct ShotMascot: View {
    static let name = "わんころ"
    enum Placement { case sidebar, library }
    let placement: Placement

    // The signed app carries the PNG directly. SwiftPM supplies a separate resource bundle.
    static let artwork: NSImage? = {
        let bundle = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main : Bundle.module
        return bundle.url(forResource: "ShotMascot", withExtension: "png").flatMap(NSImage.init(contentsOf:))
    }()

    var body: some View {
        Group {
            if let image = Self.artwork {
                let dog = Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                switch placement {
                case .sidebar:
                    dog.frame(width: 58, height: 58)
                        .offset(y: 1)
                        .frame(width: 46, height: 46, alignment: .top)
                        .background(ShotTheme.accent.opacity(0.12))
                        .clipShape(Circle())
                        .overlay(Circle().strokeBorder(ShotTheme.panel, lineWidth: 1.5))
                case .library:
                    dog.frame(height: 106)
                        .shadow(color: ShotTheme.text.opacity(0.10), radius: 3, y: 2)
                }
            } else {
                Image(systemName: "viewfinder").font(.title).foregroundStyle(ShotTheme.accent)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Wacoのマスコット、\(Self.name)")
        .help("Wacoのマスコット「\(Self.name)」")
    }
}

/// At menu-bar size the transparent Finder margin would hide the face.
/// Use the same crop and sky as make-icon.swift, drawn edge to edge.
struct WacoIcon: View {
    let side: CGFloat
    private static let header = image(side: 36)

    var body: some View {
        Image(nsImage: Self.header).resizable().interpolation(.high)
            .frame(width: side, height: side).accessibilityHidden(true)
    }

    static func image(side: CGFloat, hasUpdate: Bool = false) -> NSImage {
        let dog = ShotMascot.artwork
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { bounds in
            NSGraphicsContext.saveGraphicsState()
            let tile = NSBezierPath(roundedRect: bounds, xRadius: side * 0.225, yRadius: side * 0.225)
            tile.addClip()
            let sky = NSGradient(starting: NSColor(srgbRed: 0.42, green: 0.75, blue: 1, alpha: 1),
                                 ending: NSColor(srgbRed: 0.09, green: 0.31, blue: 0.79, alpha: 1))
            sky?.draw(in: bounds, angle: -90)
            if let dog {
                NSGraphicsContext.current?.imageInterpolation = .high
                let height = side * 1160 / 824
                let width = height * dog.size.width / dog.size.height
                dog.draw(in: NSRect(x: (side - width) / 2, y: -side * 360 / 824, width: width, height: height))
            }
            NSGraphicsContext.restoreGraphicsState()
            if hasUpdate {
                let dot = NSBezierPath(ovalIn: NSRect(x: side - 7, y: side - 7, width: 6, height: 6))
                NSColor.systemRed.setFill()
                dot.fill()
                NSColor.white.setStroke()
                dot.lineWidth = 1.25
                dot.stroke()
            }
            return true
        }
    }
}
