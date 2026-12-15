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
                    dog.frame(width: 72, height: 84)
                        .offset(x: -1.5, y: -1)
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
        .accessibilityLabel("HS Shotのマスコット、\(Self.name)")
        .help("HS Shotのマスコット「\(Self.name)」")
    }
}
