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

/// The demonstration is deliberately separate from the user's selection.
private enum CaptureDemo {
    case idle, shift, modifiers, key, anchor, drawing, preview

    var held: NSEvent.ModifierFlags {
        switch self {
        case .shift: [.shift]
        case .modifiers, .key: [.shift, .command]
        default: []
        }
    }

    static let sequence: [(CaptureDemo, Int)] = [
        (.idle, 700), (.shift, 180), (.modifiers, 250), (.key, 440),
        (.anchor, 330), (.drawing, 1280), (.preview, 1450)
    ]
}

struct TutorialPractice: View {
    @ObservedObject var session: TutorialSession
    @GestureState private var drag: CGRect?
    @State private var missed = false
    @State private var demo = CaptureDemo.idle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var taken: Bool { session.captureSelection != nil }
    private var conflict: Bool { session.captureConflicts.contains("2") }
    private var demonstrating: Bool {
        !reduceMotion && !session.captureArmed && !taken && session.held.isEmpty
    }
    private var stage: CaptureDemo { demonstrating ? demo : .idle }

    var body: some View {
        GuidePage(section: L("スクショを試そう"), icon: "viewfinder", title: L("わんころを囲んで撮ろう")) {
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    GuideWindowBar(title: taken ? L("撮影できました！") : session.captureArmed ? L("範囲を選択") : L("範囲選択の見本"))
                    landscape.frame(height: 198).padding([.horizontal, .bottom], 7)
                }.sampleWindow()
                GuideKeys(key: "2", held: demonstrating ? stage.held : session.held,
                          pressed: stage == .key || (session.captureArmed && !taken)) {
                    missed = false
                    session.pressCapture("2")
                }.padding(.top, 28)
            }
        } instructions: {
            VStack(alignment: .leading, spacing: 20) {
                Text(instruction).guideDescription()
                GuideSteps(labels: [conflict ? L("画面の ⇧ ⌘ 2 をクリック") : L("⇧ ⌘ 2 を押す"),
                                    L("わんころをドラッグで囲む"),
                                    L("左下のプレビューを開く")],
                           current: taken ? 2 : session.captureArmed ? 1 : 0)
                Button(taken ? L("もう一度撮る") : L("見本を選択（スペース）")) {
                    if taken { session.resetCapture(); missed = false }
                    else { chooseExample() }
                }.buttonStyle(.link).keyboardShortcut(.space, modifiers: [])
            }
        }
        .task(id: demonstrating) {
            demo = .idle
            guard demonstrating else { return }
            while !Task.isCancelled {
                for (phase, delay) in CaptureDemo.sequence {
                    demo = phase
                    do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                }
            }
        }
    }

    private var instruction: String {
        if taken { return L("囲んだところだけ撮れました！") }
        if session.captureArmed {
            return missed ? L("耳と足が入るように、もう少し広く！") : L("点線が目安です。Esc で取り消せます。")
        }
        return conflict ? L("キーが競合中です。左のキーをクリックしましょう。") : L("練習用の画像です。左のキーでも試せます。")
    }

    private var landscape: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let region = TutorialRegion(size: size)
            let guide = region.displayed(TutorialRegion.example)
            ZStack {
                scene(region)
                if let rect = drag ?? session.captureSelection.map(region.displayed) {
                    Path { path in
                        path.addRect(CGRect(origin: .zero, size: size))
                        path.addRect(rect)
                    }.fill(ShotTheme.text.opacity(0.44), style: FillStyle(eoFill: true))
                    Rectangle().strokeBorder(.white, lineWidth: 2)
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                } else {
                    CropExample(guide: guide, stage: stage)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 2)
                .updating($drag) { value, state, _ in
                    guard session.captureArmed else { return }
                    state = region.drag(from: value.startLocation, to: value.location)
                }
                .onEnded { value in
                    guard session.captureArmed else { return }
                    let result = region.selection(from: value.startLocation, to: value.location)
                    session.captureSelection = result
                    missed = result == nil
                })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L("草原に座る%@を囲む練習", ShotMascot.name))
            .accessibilityAction(named: L("見本を選択")) { chooseExample() }
            .overlay(alignment: .bottomLeading) {
                ZStack {
                    if !guide.isEmpty {
                        if let selection = session.captureSelection, drag == nil {
                            preview(region, crop: region.displayed(selection), live: true)
                        } else if stage == .preview {
                            preview(region, crop: guide, live: false)
                        }
                    }
                }
                .allowsHitTesting(taken && drag == nil)
                .animation(reduceMotion ? nil : .spring(duration: 0.56, bounce: 0.24),
                           value: (taken && drag == nil) || stage == .preview)
            }
        }
    }

    private func preview(_ region: TutorialRegion, crop: CGRect, live: Bool) -> some View {
        let scale = min(75 / crop.width, 74 / crop.height)
        let width = crop.width * scale, height = crop.height * scale
        let image = scene(region)
            .offset(x: -crop.minX, y: -crop.minY)
            .frame(width: crop.width, height: crop.height, alignment: .topLeading)
            .clipped().scaleEffect(scale)
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.white, lineWidth: 2))
            .shadow(radius: 4).contentShape(Rectangle())
        let travel = AnyTransition.offset(x: crop.midX - width / 2 - 9,
                                          y: crop.midY - region.size.height + height / 2 + 9)
        return Group {
            if live {
                Button(action: session.next) { image }
                    .buttonStyle(.plain).accessibilityLabel(L("撮った画像のプレビューを開く"))
            } else {
                image.allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .padding(9)
        .transition(reduceMotion ? .identity : .asymmetric(
            insertion: .scale(scale: 1 / scale).combined(with: travel), removal: .opacity))
    }

    private func scene(_ region: TutorialRegion) -> some View {
        ZStack {
            PracticeSky()
            ShotMascot(placement: .library).scaleEffect(region.mascotSide / 106)
        }
        .frame(width: region.size.width, height: region.size.height)
        .allowsHitTesting(false)
    }

    private func chooseExample() {
        missed = false
        session.pressCapture("2")
        session.captureSelection = TutorialRegion.example
    }
}

private struct CropExample: View {
    let guide: CGRect
    let stage: CaptureDemo

    var body: some View {
        let atOrigin = stage == .key || stage == .anchor
        let width = atOrigin ? 2 : guide.width
        let height = atOrigin ? 2 : guide.height
        ZStack {
            RoundedRectangle(cornerRadius: 5)
                .strokeBorder(.white, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                .frame(width: guide.width, height: guide.height)
                .position(x: guide.midX, y: guide.midY)
                .opacity(stage == .drawing ? 0.45 : 1)
            Rectangle().strokeBorder(.white, lineWidth: 2)
                .frame(width: width, height: height)
                .position(x: guide.minX + width / 2, y: guide.minY + height / 2)
                .opacity(stage == .drawing || stage == .anchor ? 1 : 0)
            Image(systemName: "cursorarrow")
                .font(.system(size: 22, weight: .bold)).foregroundStyle(.white)
                .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                .scaleEffect(stage == .anchor ? 0.8 : 1)
                .position(x: guide.minX + width + 5, y: guide.minY + height + 5)
        }
        .opacity(stage == .preview ? 0 : 1)
        .animation(stage == .idle ? nil : .easeInOut(duration: stage == .drawing ? 1.1 : 0.3), value: stage)
    }
}

enum TutorialEditTool: String {
    case arrow, redact, text
}

struct TutorialEditPractice: View {
    @ObservedObject var session: TutorialSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var tool: TutorialEditTool? { session.editTool }
    private var meeting: String { L("15:00　ひだまり公園") }

    var body: some View {
        GuidePage(section: L("スクショを試そう"), icon: "pencil.and.outline", title: L("書き込む、隠す、文字にする")) {
            VStack(spacing: 0) {
                ShotMascot(placement: .library).offset(y: 10)
                invitation
                GuideKeys(key: "8", held: session.held, pressed: tool == .text) { session.pressCapture("8") }
                    .padding(.top, 29)
            }
        } instructions: {
            VStack(alignment: .leading, spacing: 15) {
                Text(editHint).guideDescription()
                action(.arrow, L("矢印で集合場所を示す"), EditorTool.arrow.symbol)
                action(.redact, L("予約番号を黒塗りにする"), EditorTool.redact.symbol)
                action(.text, L("文字を読み取る　⇧⌘8"), "text.viewfinder")
                Button(L("元に戻す")) { session.editTool = nil }.buttonStyle(.link).disabled(tool == nil)
            }
        }
    }

    private var editHint: String {
        switch tool {
        case .arrow: L("編集画面では「矢印」を選んでドラッグ。")
        case .redact: L("「塗りつぶし秘匿」で予約番号を隠せました。")
        case .text: L("読み取り例「%@」", meeting)
        case nil: session.captureConflicts.contains("8")
            ? L("⇧⌘8 は競合中です。ボタンで試しましょう。")
            : L("案内状の見本で、好きなツールを試しましょう。")
        }
    }

    private func action(_ choice: TutorialEditTool, _ title: String, _ icon: String) -> some View {
        let selected = choice == tool
        return Button { session.editTool = choice } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).frame(width: 22)
                Text(title).fontWeight(.medium)
                Spacer()
                if selected { Image(systemName: "checkmark.circle.fill").transition(.scale) }
            }
            .font(.system(size: 15)).padding(.horizontal, 14).frame(height: 44)
            .foregroundStyle(selected ? ShotTheme.onAccent : ShotTheme.text)
            .background(selected ? ShotTheme.accent : ShotTheme.background, in: RoundedRectangle(cornerRadius: 11))
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : .spring(duration: 0.32, bounce: 0.18), value: selected)
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var invitation: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(L("わんころ撮影会"), systemImage: "camera.fill").fontWeight(.semibold).foregroundStyle(ShotTheme.accent)
            Text(meeting)
                .font(.system(size: 18, weight: .bold))
                .padding(.vertical, 3)
                .background {
                    if tool == .text {
                        RoundedRectangle(cornerRadius: 4).fill(ShotTheme.accentSoft)
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(ShotTheme.accent))
                            .padding(.horizontal, -5)
                            .transition(.scale(scale: 0.85).combined(with: .opacity))
                    }
                }
                .overlay(alignment: .trailing) {
                    if tool == .arrow {
                        Image(systemName: "arrow.left").font(.system(size: 32, weight: .heavy))
                            .foregroundStyle(.red).shadow(color: .white, radius: 1)
                            .fixedSize().offset(x: 41).accessibilityHidden(true)
                            .transition(.offset(x: 26, y: 0).combined(with: .opacity))
                    }
                }
            Divider()
            HStack {
                Text(L("予約番号")).foregroundStyle(ShotTheme.muted)
                Spacer()
                Text("WACO-0314").monospaced().frame(width: 98, height: 17)
                    .overlay {
                        if tool == .redact {
                            Rectangle().fill(.black).transition(.scale(scale: 0.01, anchor: .leading))
                        }
                    }
                    .accessibilityLabel(tool == .redact ? L("黒塗り済み") : "WACO-0314")
            }
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.44, bounce: 0.15), value: tool)
        .padding(18).frame(width: 280)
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
