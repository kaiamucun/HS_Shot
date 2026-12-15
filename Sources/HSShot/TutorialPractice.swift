import SwiftUI

/// Only successful selections leave the practice view, in unit coordinates.
struct TutorialRegion {
    static let example = CGRect(x: 0.34, y: 0.15, width: 0.32, height: 0.70)
    let size: CGSize
    var mascotSide: CGFloat { min(size.width * 0.26, size.height * 0.56) }

    func displayed(_ selection: CGRect) -> CGRect {
        selection.applying(CGAffineTransform(scaleX: size.width, y: size.height))
    }

    func drag(from start: CGPoint, to end: CGPoint) -> CGRect? {
        AreaSelectionGeometry.pixelRect(from: start, to: end, pointSize: size, pixelSize: size)
    }

    func selection(from start: CGPoint, to end: CGPoint) -> CGRect? {
        guard let rect = drag(from: start, to: end) else { return nil }
        // Allow a little overlap at the tips of the ears and paws.
        let side = mascotSide * 0.86
        let target = CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)
        guard rect.contains(target) else { return nil }
        return rect.applying(CGAffineTransform(scaleX: 1 / size.width, y: 1 / size.height))
    }
}

/// The landscape and invitation are local samples. Neither practice uses the
/// screen, pasteboard, recognition service or the user's library.
struct TutorialPractice: View {
    @Binding var selection: CGRect?
    @GestureState private var drag: CGRect? = nil
    @State private var missed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("点線を目安に、\(ShotMascot.name)を囲むようにドラッグしてみましょう。")
            GeometryReader { geometry in
                let size = geometry.size
                let region = TutorialRegion(size: size)
                let guide = region.displayed(TutorialRegion.example)
                ZStack {
                    PracticeSky()
                    ShotMascot(placement: .library)
                        .scaleEffect(region.mascotSide / 106)
                        .allowsHitTesting(false)
                    if let rect = drag ?? selection.map(region.displayed) {
                        Path { path in
                            path.addRect(CGRect(origin: .zero, size: size))
                            path.addRect(rect)
                        }.fill(ShotTheme.text.opacity(0.44), style: FillStyle(eoFill: true))
                        Rectangle().strokeBorder(.white, lineWidth: 2)
                            .frame(width: rect.width, height: rect.height)
                            .position(x: rect.midX, y: rect.midY)
                    } else {
                        RoundedRectangle(cornerRadius: 5)
                            .strokeBorder(.white, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                            .frame(width: guide.width, height: guide.height)
                        Image(systemName: "cursorarrow")
                            .font(.system(size: 26, weight: .bold)).foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                            .position(x: guide.maxX + 6, y: guide.maxY + 6)
                    }
                }
                .frame(width: size.width, height: size.height)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 2)
                    .updating($drag) { value, state, _ in
                        state = region.drag(from: value.startLocation, to: value.location)
                    }
                    .onEnded { value in
                        let result = region.selection(from: value.startLocation, to: value.location)
                        selection = result
                        missed = result == nil
                    })
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("草原に座る\(ShotMascot.name)を囲む練習")
                .accessibilityAction(named: "見本を選択") { chooseExample() }
            }
            HStack {
                if selection != nil {
                    Label("耳から足まできれいに囲めました！", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(ShotTheme.accent)
                } else if missed {
                    Label("耳と足が入るように、少し広めに囲んでみましょう。", systemImage: "arrow.up.left.and.arrow.down.right")
                } else {
                    Label("練習用の画像です。撮影や保存はしません。", systemImage: "hand.draw")
                }
                Spacer()
                Button(selection == nil ? "見本を選択" : "もう一度") {
                    if selection == nil { chooseExample() } else { selection = nil }
                }.keyboardShortcut(.space, modifiers: [])
                    .help("スペースキーでも操作できます")
            }.font(.system(size: 12, weight: .medium))
            Text("実際の撮影は「範囲を選択」（⌘⇧2）から。Esc で取り消せます。")
                .font(.system(size: 12)).foregroundStyle(ShotTheme.muted)
        }
    }

    private func chooseExample() {
        missed = false
        selection = TutorialRegion.example
    }
}

enum TutorialEditTool: String {
    case arrow, redact, text
}

struct TutorialEditPractice: View {
    @Binding var tool: TutorialEditTool?
    private let meeting = "15:00　ひだまり公園"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("下のツールを選んで、見本の案内状がどう変わるか試してみましょう。")
            HStack {
                action(.arrow, EditorTool.arrow.title, EditorTool.arrow.symbol)
                action(.redact, "黒塗り", EditorTool.redact.symbol)
                action(.text, "文字認識", "text.viewfinder")
                Spacer()
                Button("元に戻す") { tool = nil }.disabled(tool == nil)
            }
            HStack {
                invitation
                Spacer()
                ShotMascot(placement: .library).scaleEffect(1.15)
            }
            .padding(.horizontal, 40)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(PracticeSky()).clipShape(RoundedRectangle(cornerRadius: 14))
            Group {
                switch tool {
                case .arrow:
                    Label("集合場所に矢印を付けました。実際は「矢印」を選んでドラッグします。", systemImage: "checkmark.circle.fill")
                case .redact:
                    Label("「共有用に撮影」なら、元画像の自動コピーを止めて「塗りつぶし秘匿」で隠せます。", systemImage: "checkmark.circle.fill")
                case .text:
                    Label("読み取り例「\(meeting)」。画面上の文字は ⌘⇧8 で囲んで認識できます。", systemImage: "text.viewfinder")
                case nil:
                    Label("撮影後は、画面左下のプレビューをクリックすると編集できます。", systemImage: "cursorarrow")
                }
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(tool == nil ? ShotTheme.muted : ShotTheme.accent)
        }
    }

    private func action(_ choice: TutorialEditTool, _ title: String, _ icon: String) -> some View {
        let selected = choice == tool
        return Button { tool = choice } label: {
            Label(title, systemImage: icon)
                .fontWeight(.medium).padding(.horizontal, 13).frame(height: 32)
                .foregroundStyle(selected ? ShotTheme.onAccent : ShotTheme.text)
                .background(selected ? ShotTheme.accent : ShotTheme.background, in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var invitation: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("わんころ撮影会", systemImage: "camera.fill").fontWeight(.semibold).foregroundStyle(ShotTheme.accent)
            Text(meeting)
                .font(.system(size: 18, weight: .bold))
                .padding(.vertical, 3)
                .background {
                    if tool == .text {
                        RoundedRectangle(cornerRadius: 4).fill(ShotTheme.accentSoft)
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(ShotTheme.accent))
                            .padding(.horizontal, -5)
                    }
                }
                .overlay(alignment: .trailing) {
                    if tool == .arrow {
                        Image(systemName: "arrow.left").font(.system(size: 52, weight: .heavy))
                            .foregroundStyle(.red).shadow(color: .white, radius: 1)
                            .fixedSize().offset(x: 75).accessibilityHidden(true)
                    }
                }
            Divider()
            HStack {
                Text("予約番号").foregroundStyle(ShotTheme.muted)
                Spacer()
                if tool == .redact {
                    Rectangle().fill(.black).frame(width: 98, height: 17).accessibilityLabel("黒塗り済み")
                } else {
                    Text("WACO-0314").monospaced()
                }
            }
        }
        .padding(18).frame(width: 244)
        .background(ShotTheme.panel, in: RoundedRectangle(cornerRadius: 12))
        .shadow(color: ShotTheme.text.opacity(0.12), radius: 8, y: 3)
    }
}

struct PracticeSky: View {
    var body: some View {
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
        }
        .background(LinearGradient(colors: [Color(red: 0.49, green: 0.75, blue: 1),
                                            Color(red: 0.89, green: 0.96, blue: 1)],
                                   startPoint: .top, endPoint: .bottom))
    }
}
