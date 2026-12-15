import SwiftUI

/// Use Waco's real selection and text joining logic on three in-memory examples.
/// No NSPasteboard or PastePanelController is involved in delivering the reply.
struct TutorialHistory {
    let items = [
        ClipItem(kind: .text, text: "お疲れさまです！"),
        ClipItem(kind: .text, text: "明日は15時に集合です。"),
        ClipItem(kind: .text, text: "場所はひだまり公園です。")
    ]
    private(set) var selection: PasteSelection
    private(set) var reply: String?

    init() {
        selection = PasteSelection(cursor: items.first?.id)
    }

    mutating func move(_ offset: Int) {
        selection = PasteSelection(cursor: selection.cursor)
        selection.step(offset, ids: items.map(\.id), extending: false)
        reply = nil
    }

    mutating func select(_ id: UUID, multiple: Bool) {
        if multiple { selection.toggle(id) }
        else { selection = PasteSelection(cursor: id) }
        reply = nil
    }

    mutating func paste() {
        let entries = selection.entries(in: items.map(PasteEntry.clip))
        let clips = entries.compactMap { entry -> ClipItem? in
            guard case .clip(let item) = entry else { return nil }
            return item
        }
        if case .text(let text) = try? PasteBatch(clips, separator: "\n", trim: false) {
            reply = text
        }
    }
}

/// Timed example only. Any input immediately replaces it with live practice.
private enum HistoryDemo: CaseIterable {
    case idle, hold, open, lift, advance, ready, paste

    var holding: Bool { self != .idle && self != .paste }
    var pressed: Bool { self == .open || self == .advance }
    var row: Int { self == .advance || self == .ready || self == .paste ? 1 : 0 }
    var duration: Duration {
        switch self {
        case .idle: .milliseconds(900)
        case .hold, .lift: .milliseconds(550)
        case .open, .advance: .milliseconds(280)
        case .ready: .milliseconds(800)
        case .paste: .milliseconds(1700)
        }
    }
}

struct TutorialClipboard: View {
    @ObservedObject var session: TutorialSession
    @ObservedObject var shortcuts: PasteShortcuts
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase = HistoryDemo.idle
    @Namespace private var selection

    private var history: TutorialHistory { session.history }
    private var modifiers: NSEvent.ModifierFlags { session.historyBinding.eventModifiers }
    private var symbols: String { modifiers == [.shift, .command] ? "⇧⌘" : String(session.historyBinding.name.dropLast()) }
    private var done: Bool { history.reply != nil }
    private var demonstrating: Bool {
        !session.historyOpen && !done && session.held.isEmpty && !reduceMotion
    }
    private var demo: HistoryDemo { demonstrating ? phase : .idle }
    private var progress: Int {
        if done { return 3 }
        if session.taps >= 2 { return 2 }
        if session.taps == 1 || session.held == modifiers { return 1 }
        return 0
    }

    var body: some View {
        GuidePage(section: "コピペ", icon: "doc.on.clipboard", title: "前のコピーを貼ってみよう") {
            VStack(spacing: 0) {
                panel
                GuideKeys(modifiers: modifiers, key: "V", held: demo.holding ? modifiers : session.held,
                          pressed: demo.pressed || session.taps > 0, taps: session.taps, action: clickKeys).padding(.top, 30)
                Button(mouseLabel, action: clickKeys).buttonStyle(.plain).fontWeight(.medium).padding(.top, 9)
            }
        } instructions: {
            VStack(alignment: .leading, spacing: 23) {
                Text(instruction).guideDescription().contentTransition(.opacity)
                GuideSteps(labels: ["\(symbols) を押したまま", session.taps == 1 ? "もう一度 V を押す" : "V を2回押して選ぶ",
                                    "指を離して貼る"], current: progress)
                alternative
                if !session.isFixture { keyMenu }
            }
        }
        .task(id: demonstrating) {
            guard demonstrating else { return }
            while !Task.isCancelled {
                for step in HistoryDemo.allCases {
                    phase = step
                    do { try await Task.sleep(for: step.duration) } catch { return }
                }
            }
        }
    }

    private var instruction: String {
        if done { return "貼れました！　別の文章でも試せます。" }
        if session.taps >= 2 { return "V を押すたびに次の候補へ。" }
        if session.taps == 1 { return "履歴が開きました。\(symbols) はそのまま。" }
        if shortcuts.conflicts.contains(.history) { return "キーが競合中です。左のキーをクリック。" }
        if !history.selection.order.isEmpty { return "Return で選んだ順にまとめて貼れます。" }
        if session.historyOpen { return "1回で履歴が開き、2回目で次の候補へ。" }
        return "「明日は15時に集合です。」を返信欄へ。"
    }

    private func clickKeys() {
        if session.taps >= 2 { session.changeModifiers([]) }
        else { session.pressHistory() }
    }

    private var mouseLabel: String {
        if done { return "もう一度試す" }
        if session.taps >= 2 { return "指を離して貼る" }
        if session.taps == 1 { return "もう一度 V を押す" }
        return "キーのクリックでも練習できます"
    }

    private var keyMenu: some View {
        HStack(spacing: 10) {
            Menu {
                Text("ほかのアプリから履歴を開くキー")
                ForEach(PasteAction.history.bindings.indices, id: \.self) { index in
                    Button {
                        session.resetHistory()
                        shortcuts.choose(index, for: .history)
                    } label: {
                        let title = PasteAction.history.bindings[index].name
                        if index == shortcuts.choices[.history, default: 0] { Label(title, systemImage: "checkmark") }
                        else { Text(title) }
                    }
                }
            } label: {
                let choice = shortcuts.choices[.history, default: 0]
                Text("履歴キー　" + PasteAction.history.bindings[choice].name)
            }.fixedSize().help("ほかのアプリから履歴を開くキーを設定")
            if shortcuts.conflicts.contains(.history) {
                Text("競合中").foregroundStyle(ShotTheme.muted)
            } else if shortcuts.choices[.history, default: 0] == 0 {
                Text("他のアプリと重なるときはクリックで。").foregroundStyle(ShotTheme.muted)
            }
        }.font(.system(size: 12))
    }

    private var alternative: some View {
        HStack(spacing: 6) {
            arrow(.upArrow, symbol: "arrow.up", label: "上の履歴", offset: -1)
            arrow(.downArrow, symbol: "arrow.down", label: "下の履歴", offset: 1)
            Text("で選んで Return でも貼れます。").foregroundStyle(ShotTheme.muted)
        }
    }

    private var reply: String? { demo == .paste ? history.items[1].text : history.reply }

    private var panel: some View {
        VStack(spacing: 0) {
            GuideWindowBar(title: demonstrating ? "コピー履歴の見本" : "コピー履歴")
            VStack(spacing: 2) {
                ForEach(history.items.indices, id: \.self) { i in row(history.items[i], index: i) }
            }
            .padding(.horizontal, 8)
            .animation(reduceMotion ? nil : .spring(duration: 0.32, bounce: 0.16), value: demo.row)
            .animation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.14), value: history.selection.cursor)
            HStack {
                Text("練習用の返信欄")
                Spacer()
                Text("○ で複数選択")
            }.font(.system(size: 11, weight: .medium)).foregroundStyle(ShotTheme.muted)
                .padding(.horizontal, 16).padding(.top, 11).padding(.bottom, 5)
            ZStack(alignment: .leading) {
                if let reply {
                    let index = history.items.firstIndex { $0.id == history.selection.cursor } ?? 0
                    let distance = 76 + 36 * (2 - (demonstrating ? demo.row : index))
                    Text(reply).foregroundStyle(ShotTheme.text)
                        .transition(reduceMotion ? .identity : .asymmetric(
                            insertion: .offset(x: 25, y: -CGFloat(distance)).combined(with: .opacity),
                            removal: .opacity))
                } else {
                    Text("ここに貼り付けます").foregroundStyle(ShotTheme.muted)
                }
            }
            .lineSpacing(1).font(.system(size: 12, weight: .medium))
            .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
            .padding(.horizontal, 10)
            .background(reply != nil ? ShotTheme.accentSoft : ShotTheme.background, in: RoundedRectangle(cornerRadius: 8))
            .overlay(alignment: .trailing) {
                if reply != nil {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.teal)
                        .font(.title3).padding(.trailing, 10).transition(.scale)
                }
            }
            .animation(reduceMotion ? nil : .spring(duration: 0.45, bounce: 0.18), value: reply)
            .padding(.horizontal, 10).padding(.bottom, 11)
        }.sampleWindow()
    }

    private func arrow(_ key: KeyEquivalent, symbol: String, label: String, offset: Int) -> some View {
        Button { session.moveHistory(offset) } label: {
            Image(systemName: symbol).frame(width: 15)
        }.keyboardShortcut(key, modifiers: []).accessibilityLabel(label)
    }

    private func row(_ item: ClipItem, index: Int) -> some View {
        let order = history.selection.order.firstIndex(of: item.id)
        let selected = history.selection.order.isEmpty ? history.selection.cursor == item.id : order != nil
        let active = demonstrating ? index == demo.row : selected
        return HStack(spacing: 8) {
            Button { session.chooseHistory(item.id, multiple: true) } label: {
                if let order {
                    Text("\(order + 1)").font(.caption.bold()).frame(width: 19, height: 19)
                        .overlay(Circle().strokeBorder(.white))
                } else {
                    Image(systemName: "circle").font(.system(size: 17)).frame(width: 19, height: 19)
                }
            }.accessibilityLabel(item.text + (order == nil ? "をまとめ貼りに追加" : "の選択を解除"))
            Button { session.chooseHistory(item.id, multiple: false) } label: {
                Text(item.text).fontWeight(active ? .semibold : .regular)
                    .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading).contentShape(Rectangle())
            }.accessibilityAddTraits(selected && !demonstrating ? .isSelected : [])
        }.buttonStyle(.plain).padding(.horizontal, 10)
            .foregroundStyle(active ? Color.white : ShotTheme.text)
            .background {
                if active {
                    RoundedRectangle(cornerRadius: 8).fill(ShotTheme.accent)
                        .matchedGeometryEffect(id: order == nil ? "cursor" : item.text, in: selection)
                }
            }
    }
}

struct TutorialSnippet: View {
    @Binding var recipient: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let template = SnippetTemplate(#"{{input name="宛名"}}さん、{{date format="M月d日"}}の撮影会のご案内です。"#)

    var body: some View {
        GuidePage(section: "コピペ", icon: "text.badge.plus", title: "定型文に宛名を入れよう") {
            VStack(spacing: 0) {
                ShotMascot(placement: .library).offset(y: 10)
                VStack(alignment: .leading, spacing: 0) {
                    GuideWindowBar(title: "撮影会のお誘い")
                    Divider()
                    Group {
                        if let recipient, let reply = try? template.render(values: ["宛名": recipient]) {
                            Text(reply)
                        } else {
                            Text("［宛名］さん、［今日の日付］の撮影会のご案内です。")
                        }
                    }.id(recipient).transition(.push(from: .bottom))
                        .font(.system(size: 16, weight: .medium)).lineSpacing(6)
                        .foregroundStyle(recipient == nil ? ShotTheme.muted : ShotTheme.text)
                        .frame(minHeight: 80).padding(.horizontal, 20).padding(.vertical, 10)
                }.sampleWindow()
                    .animation(reduceMotion ? nil : .spring(duration: 0.38, bounce: 0.14), value: recipient)
            }
        } instructions: {
            VStack(alignment: .leading, spacing: 22) {
                Text("相手を選ぶと、今日の日付も入ります。").guideDescription()
                HStack(spacing: 8) {
                    ForEach(["田中", "佐藤", "山本"], id: \.self) { name in
                        Button {
                            recipient = name
                        } label: {
                            Text(name + "さん").fontWeight(.semibold).frame(width: 104, height: 39)
                                .foregroundStyle(name == recipient ? Color.white : ShotTheme.text)
                                .background(name == recipient ? ShotTheme.accent : ShotTheme.sidebar, in: Capsule())
                        }.buttonStyle(.plain).accessibilityAddTraits(recipient == name ? .isSelected : [])
                    }
                }
                if recipient != nil {
                    Label("宛名と今日の日付が入りました！", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(ShotTheme.accent)
                }
                Label("登録は「スニペット」→「新規」から。", systemImage: "lightbulb")
                    .foregroundStyle(ShotTheme.muted)
            }
        }
    }
}
