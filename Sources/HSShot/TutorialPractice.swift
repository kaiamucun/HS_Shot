import SwiftUI

/// The sample is drawn entirely in the view. No screen, library or pasteboard
/// is opened during practice, even when the app already has screen access.
struct TutorialPractice: View {
    let interactive: Bool
    @State private var selection: CGRect?
    @State private var dragging = false

    var body: some View {
        VStack(spacing: 9) {
            GeometryReader { geometry in
                let size = geometry.size
                let example = CGRect(x: size.width / 2 - 82, y: 12, width: 164, height: size.height - 24)
                ZStack {
                    landscape
                    ShotMascot(placement: .library).scaleEffect(interactive ? 1.03 : 1.42)
                        .allowsHitTesting(false)
                    if let selection {
                        Path { path in
                            path.addRect(CGRect(origin: .zero, size: size))
                            path.addRect(selection)
                        }.fill(ShotTheme.text.opacity(0.44), style: FillStyle(eoFill: true))
                        Rectangle().strokeBorder(.white, lineWidth: 2)
                            .frame(width: selection.width, height: selection.height)
                            .position(x: selection.midX, y: selection.midY)
                    } else {
                        RoundedRectangle(cornerRadius: 5)
                            .strokeBorder(.white, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                            .frame(width: example.width, height: example.height)
                        Image(systemName: "cursorarrow")
                            .font(.system(size: 29, weight: .bold)).foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                            .position(x: example.maxX + 6, y: example.maxY - 6)
                    }
                }
                .frame(width: size.width, height: size.height)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 2)
                    .onChanged { drag in
                        dragging = true
                        selection = AreaSelectionGeometry.pixelRect(from: drag.startLocation, to: drag.location,
                                                                    pointSize: size, pixelSize: size)
                    }
                    .onEnded { _ in dragging = false }, including: interactive ? .gesture : .none)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(interactive ? "\(ShotMascot.name)を囲む練習用の画像" : "草原に座る\(ShotMascot.name)")
                .accessibilityAction(named: "見本の範囲を選ぶ") { if interactive { selection = example } }
            }
            if interactive {
                HStack {
                    if let selection, !dragging {
                        Label("範囲を選択しました（\(Int(selection.width)) × \(Int(selection.height))）",
                              systemImage: "checkmark.circle.fill")
                        Spacer()
                        Button("もう一度", action: { self.selection = nil })
                            .buttonStyle(.plain).underline()
                    } else {
                        Label("練習用の画像です。画面の撮影や保存は行いません。", systemImage: "hand.draw")
                        Spacer()
                    }
                }.font(.system(size: 12, weight: .medium)).foregroundStyle(ShotTheme.accent)
            }
        }
    }

    private var landscape: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            let sun = CGRect(x: w * 0.77, y: h * 0.15, width: 44, height: 44)
            context.fill(Path(ellipseIn: sun.insetBy(dx: -8, dy: -8)), with: .color(.white.opacity(0.28)))
            context.fill(Path(ellipseIn: sun), with: .color(Color(red: 1, green: 0.9, blue: 0.61)))
            for (x, y) in [(0.15, 0.22), (0.94, 0.46)] {
                let center = CGPoint(x: w * x, y: h * y)
                var cloud = Path()
                for (dx, radius) in [(-18.0, 11.0), (0, 17), (19, 9)] {
                    cloud.addEllipse(in: CGRect(x: center.x + dx - radius, y: center.y - radius * 1.65,
                                               width: radius * 2, height: radius * 2))
                }
                cloud.addRoundedRect(in: CGRect(x: center.x - 29, y: center.y - 10, width: 57, height: 17),
                                     cornerSize: CGSize(width: 9, height: 9))
                context.fill(cloud, with: .color(.white.opacity(0.87)))
            }
            for (x, y, color) in [(0.83, 0.52, Color(red: 0.51, green: 0.78, blue: 0.76)),
                                  (0.13, 0.61, Color(red: 0.68, green: 0.86, blue: 0.66)),
                                  (0.68, 0.79, Color(red: 0.44, green: 0.76, blue: 0.62))] {
                context.fill(Path(ellipseIn: CGRect(x: (x - 0.87) * w, y: h * y, width: w * 1.74, height: h * 1.37)),
                             with: .color(color))
            }
            context.fill(Path(ellipseIn: CGRect(x: w / 2 - 56, y: h / 2 + (interactive ? 44 : 63), width: 112, height: 11)),
                         with: .color(ShotTheme.text.opacity(0.12)))
        }
        .background(LinearGradient(colors: [Color(red: 0.49, green: 0.75, blue: 1),
                                            Color(red: 0.89, green: 0.96, blue: 1)],
                                   startPoint: .top, endPoint: .bottom))
    }
}
