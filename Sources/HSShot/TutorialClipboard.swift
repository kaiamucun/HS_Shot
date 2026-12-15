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

struct TutorialClipboard: View {
    @Binding var history: TutorialHistory

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 6) {
                Text("クリックか")
                arrow(.upArrow, symbol: "arrow.up", label: "上の履歴", offset: -1)
                arrow(.downArrow, symbol: "arrow.down", label: "下の履歴", offset: 1)
                Text(history.reply == nil
                     ? "で履歴を選んで、Return で返信欄に貼り付けよう。"
                     : "で別の文章も試せます。Return で次の練習へ。")
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Label("コピー履歴", systemImage: "clipboard").fontWeight(.semibold)
                    Spacer()
                    Text(history.selection.order.isEmpty ? "左の○で複数選択" : "番号順に貼り付けます")
                        .font(.caption).foregroundStyle(ShotTheme.muted)
                }.padding(.horizontal, 10).padding(.vertical, 6)
                ForEach(history.items) { item in row(item) }
            }
            .padding(8)
            .background(ShotTheme.background, in: RoundedRectangle(cornerRadius: 13))

            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("練習用の返信欄").fontWeight(.medium)
                    Spacer()
                    if history.reply != nil {
                        Button("もう一度") { history = TutorialHistory() }.buttonStyle(.link)
                    }
                }
                Text(history.reply ?? "選んだ文章がここに入ります")
                    .lineSpacing(2)
                    .foregroundStyle(history.reply == nil ? ShotTheme.muted : ShotTheme.text)
                    .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
                    .padding(.horizontal, 13).padding(.vertical, 5)
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(
                        history.reply == nil ? ShotTheme.border : ShotTheme.accent, lineWidth: 1.5))
            }
            if history.reply != nil {
                Label(history.selection.order.count > 1 ? "選んだ順にまとめて貼れました！" : "貼れました！ 左の○を2つ選ぶと、まとめて貼れます。",
                      systemImage: "checkmark.circle.fill").foregroundStyle(ShotTheme.accent)
            } else {
                Label("サンプルだけで練習します。Macのコピー内容は変わりません。", systemImage: "lock")
                    .foregroundStyle(ShotTheme.muted)
            }
        }
    }

    private func arrow(_ key: KeyEquivalent, symbol: String, label: String, offset: Int) -> some View {
        Button { history.move(offset) } label: {
            Image(systemName: symbol).frame(width: 15)
        }.keyboardShortcut(key, modifiers: []).accessibilityLabel(label)
    }

    private func row(_ item: ClipItem) -> some View {
        let index = history.selection.order.firstIndex(of: item.id)
        let active = history.selection.order.isEmpty ? history.selection.cursor == item.id : index != nil
        return HStack(spacing: 8) {
            Button { history.select(item.id, multiple: true) } label: {
                if let index {
                    Text("\(index + 1)").font(.caption.bold()).foregroundStyle(.white)
                        .frame(width: 21, height: 21).background(ShotTheme.accent, in: Circle())
                } else {
                    Image(systemName: "circle").font(.system(size: 19)).foregroundStyle(ShotTheme.muted)
                        .frame(width: 21, height: 21)
                }
            }.accessibilityLabel(item.text + (index == nil ? "をまとめ貼りに追加" : "の選択を解除"))
            Button { history.select(item.id, multiple: false) } label: {
                HStack {
                    Text(item.text).fontWeight(active ? .semibold : .regular)
                    Spacer()
                    if active && history.reply == nil {
                        Image(systemName: "return").accessibilityHidden(true)
                    }
                }.foregroundStyle(active ? ShotTheme.accent : ShotTheme.text)
                    .frame(height: 35).contentShape(Rectangle())
            }.accessibilityAddTraits(active ? .isSelected : [])
        }
        .buttonStyle(.plain).padding(.horizontal, 10)
        .background(active ? ShotTheme.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 7))
    }
}

struct TutorialSnippet: View {
    @Binding var recipient: String?
    private let template = SnippetTemplate(#"{{input name="宛名"}}さん、{{date format="M月d日"}}の撮影会のご案内です。"#)

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            Text("よく使う文章を「スニペット」に登録すると、必要な部分だけ変えられます。")
            VStack(alignment: .leading, spacing: 14) {
                Label("定型文の見本", systemImage: "text.badge.plus").fontWeight(.semibold)
                HStack(spacing: 3) {
                    field("宛名")
                    Text("さん、")
                    field("今日の日付")
                    Text("の撮影会のご案内です。")
                }.font(.system(size: 15))
                Divider()
                HStack(spacing: 10) {
                    Text("宛名を選んでみよう")
                    ForEach(["田中", "佐藤", "山本"], id: \.self) { name in
                        Button {
                            recipient = name
                        } label: {
                            HStack(spacing: 4) {
                                if name == recipient { Image(systemName: "checkmark") }
                                Text(name + "さん")
                            }.frame(minWidth: 64)
                        }.accessibilityAddTraits(recipient == name ? .isSelected : [])
                    }
                }
            }
            .padding(18).background(ShotTheme.background, in: RoundedRectangle(cornerRadius: 13))
            VStack(alignment: .leading, spacing: 10) {
                Label(recipient == nil ? "できあがり" : "宛名と今日の日付が入りました！",
                      systemImage: recipient == nil ? "text.alignleft" : "checkmark.circle.fill")
                    .fontWeight(.medium).foregroundStyle(ShotTheme.accent)
                if let recipient, let reply = try? template.render(values: ["宛名": recipient]) {
                    Text(reply).font(.system(size: 16, weight: .medium))
                } else {
                    Text("宛名を選ぶと、ここで文章を確認できます。").foregroundStyle(ShotTheme.muted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(17).background(ShotTheme.accentSoft, in: RoundedRectangle(cornerRadius: 12))
            Label("自分の定型文は「スニペット」→「新規」から作れます。", systemImage: "lightbulb")
                .foregroundStyle(ShotTheme.muted)
        }
    }

    private func field(_ label: String) -> some View {
        Text(label).fontWeight(.semibold).foregroundStyle(ShotTheme.accent)
            .padding(.horizontal, 7).padding(.vertical, 4)
            .background(ShotTheme.accentSoft, in: RoundedRectangle(cornerRadius: 6))
    }
}
