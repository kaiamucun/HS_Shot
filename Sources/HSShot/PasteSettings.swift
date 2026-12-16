import AppKit
import SwiftUI

struct PasteSettings: View {
    @ObservedObject var store: ClipboardStore
    @ObservedObject var shortcuts: PasteShortcuts
    let privacy: PrivacyAccess
    let showPrivacyGuide: () -> Void
    @State private var clear = false
    @State private var limit = 100
    @State private var days = 30
    @State private var apply = false
    @State private var confirmMode = false
    @AppStorage(PasteLink.preference) private var linkPreviews = false

    var body: some View {
        Form {
            LabeledContent(L("表示言語")) { LanguageMenu() }
            Section {
                Toggle(L("自動貼り付け"), isOn: $shortcuts.autoPaste)
                    .toggleStyle(.switch)
                Text(shortcuts.autoPaste
                     ? L("履歴などから選んだ内容を、パネルを開く前に使っていたアプリに貼り付けます。")
                     : L("選んだ内容をコピーします。貼り付け先で ⌘V を押してください。"))
                    .font(.caption).foregroundStyle(.secondary)
                if shortcuts.autoPaste || shortcuts.doubleCopy {
                    if privacy.granted.contains(.accessibility) {
                        Label(L("「%@」は許可済みです。", PrivacyPane.accessibility.title), systemImage: "checkmark.circle.fill")
                            .foregroundStyle(ShotTheme.accent)
                    } else {
                        HStack {
                            Label(L("他のアプリの操作には許可が必要です。"),
                                  systemImage: "exclamationmark.triangle")
                            Spacer()
                            Button(L("設定手順を見る"), action: showPrivacyGuide)
                            Button(L("システム設定を開く")) {
                                if !privacy.open(.accessibility) { showPrivacyGuide() }
                            }
                            Button(L("再確認")) { privacy.refresh() }
                        }
                        Text(L("「プライバシーとセキュリティ」→「%@」でWacoをオンにします。許可しない場合はコピー後に ⌘V を押してください。", PrivacyPane.accessibility.title))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Section(L("保存とプライバシー")) {
                Toggle(L("一時履歴を使用"), isOn: Binding(get: { store.temporary }, set: { _ in confirmMode = true }))
                    .alert(store.temporary ? L("一時履歴を終了しますか？") : L("一時履歴に切り替えますか？"),
                           isPresented: $confirmMode) {
                        Button(L("キャンセル"), role: .cancel) {}
                        Button(L("切り替える")) { store.temporary.toggle() }
                    } message: {
                        Text(store.temporary ? L("一時履歴と今回のテキスト編集を消去します。システムのクリップボードは残ります。") :
                                L("パネル内のテキスト編集をリセットします。必要な内容は先に保存してください。"))
                    }
                Text(L("通常の履歴、スニペット、最近のファイルを隠し、今回のコピーをメモリ内だけに保持します。切り替えるとテキスト編集がリセットされ、一時履歴は終了時に消えます。"))
                    .font(.caption).foregroundStyle(.secondary)
                Text(L("コピー履歴はこのMacで暗号化し、鍵はキーチェーンに保存します。自動収集をオフにしても保存済みの履歴は残ります。"))
                    .font(.caption).foregroundStyle(.secondary)
                Toggle(L("URLのプレビューを自動取得"), isOn: $linkPreviews)
                Text(L("オンにすると、履歴で選択中のHTTPSサイトに直接アクセスし、タイトル・説明・アイコンを取得します。URLのパスや検索パラメータもサイトに送信されます。限定公開のリンクなどを扱うときはオフにしてください。一時履歴では取得しません。"))
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Stepper(LF("上限 %@件", limit), value: $limit, in: 1...1000)
                    Stepper(LF("保存 %@日", days), value: $days, in: 1...365)
                    Button(L("適用…")) { apply = true }.disabled(limit == store.maxCount && days == store.retentionDays)
                }
                Button(L("ピン留め以外の履歴を消去…"), role: .destructive) { clear = true }
                Text(L("機密・一時データの指定や主なパスワード管理アプリは除外します。コピー元は前面のアプリ等から推定するため、機密情報を扱う間は自動収集をオフにしてください。"))
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Text(L("除外するアプリのバンドルID（1行に1件）"))
                    Spacer()
                    Button(L("アプリを追加…"), action: chooseApplication)
                }
                TextEditor(text: $store.excludedApps).font(.system(.body, design: .monospaced))
                    .frame(height: 62).overlay(RoundedRectangle(cornerRadius: 5).stroke(ShotTheme.border))
            }
            Section(L("ショートカット")) {
                Text(L("Pacoなどと同じキーを使う場合は、どちらか一方を変更してください。操作メニューは履歴内でのみ有効です。"))
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(PasteAction.allCases, id: \.self) { action in
                    Picker(action.title, selection: Binding(
                        get: { shortcuts.choices[action] ?? 0 },
                        set: { shortcuts.choose($0, for: action) }
                    )) {
                        ForEach(Array(action.bindings.enumerated()), id: \.offset) { index, binding in
                            Text(binding.name).tag(index)
                        }
                    }
                    if shortcuts.conflicts.contains(action) {
                        Text(L("このキーは登録できませんでした。別の組み合わせを選んでください。")).foregroundStyle(.orange)
                    }
                    if action == .history {
                        Text(L("履歴キーを1回押すと一覧が開きます。例えば ⌘⇧V なら、⌘⇧ を押したまま V を押すたびに次の項目に移ります。項目を選んでから修飾キーをすべて離すと貼り付けます。Esc で中止できます。"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Toggle(L("⌘を押したまま C を2回押して編集"), isOn: Binding(
                    get: { shortcuts.doubleCopy }, set: shortcuts.setDoubleCopy
                ))
                Text(L("自動貼り付けと2回押しには「%@」の許可が必要です。2回押しをオンにすると、ほかのアプリでのキー操作を検出します。キー入力は保存しません。画像は変更すると原本を含む下書きが撮影ライブラリに残ります。", PrivacyPane.accessibility.title))
                    .font(.caption).foregroundStyle(.secondary)
                if shortcuts.doubleCopy && !shortcuts.listening {
                    Text(L("2回押しの検出は停止中です。アクセスを許可して再確認してください。")).foregroundStyle(.orange)
                    Button(L("再確認")) { privacy.refresh(); shortcuts.retry() }
                }
            }
        }.formStyle(.grouped)
            .frame(minHeight: 0, maxHeight: .infinity)
            .onAppear { days = store.retentionDays; limit = store.maxCount }
            .alert(L("ピン留め以外のコピー履歴を削除しますか？"), isPresented: $clear) {
                Button(L("キャンセル"), role: .cancel) {}
                Button(L("消去"), role: .destructive) { store.clearUnpinned() }
            }
            .alert(L("保存条件を変更しますか？"), isPresented: $apply) {
                Button(L("キャンセル"), role: .cancel) {}
                Button(L("適用")) {
                    // Apply expansions before reductions to avoid transiently
                    // pruning more history than the new combined limits require.
                    if days > store.retentionDays { store.retentionDays = days }
                    store.maxCount = limit
                    store.retentionDays = days
                }
            } message: { Text(L("新しい条件を超えた未固定の履歴は削除されます。")) }
    }

    private func chooseApplication() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier else { return }
        let lines = store.excludedApps.split(whereSeparator: \.isNewline).map(String.init)
        if !lines.contains(id) { store.excludedApps = (lines + [id]).joined(separator: "\n") }
    }
}
