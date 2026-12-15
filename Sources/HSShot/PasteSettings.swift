import AppKit
import SwiftUI

struct PasteSettings: View {
    @ObservedObject var store: ClipboardStore
    @ObservedObject var shortcuts: PasteShortcuts
    @State private var clear = false
    @State private var limit = 100
    @State private var days = 30
    @State private var apply = false
    @State private var confirmMode = false
    @AppStorage(PasteLink.preference) private var linkPreviews = false

    var body: some View {
        Form {
            Section("保存とプライバシー") {
                Toggle("一時履歴を使用", isOn: Binding(get: { store.temporary }, set: { _ in confirmMode = true }))
                    .alert(store.temporary ? "一時履歴を終了しますか？" : "一時履歴に切り替えますか？",
                           isPresented: $confirmMode) {
                        Button("キャンセル", role: .cancel) {}
                        Button("切り替える") { store.temporary.toggle() }
                    } message: {
                        Text(store.temporary ? "一時履歴と今回のテキスト編集を消去します。システムのクリップボードは残ります。" :
                                "パネル内のテキスト編集をリセットします。必要な内容は先に保存してください。")
                    }
                Text("通常の履歴、スニペット、最近のファイルを隠し、今回のコピーをメモリ内だけに保持します。切り替えるとテキスト編集がリセットされ、一時履歴は終了時に消えます。")
                    .font(.caption).foregroundStyle(.secondary)
                Text("コピー履歴はこのMacで暗号化し、鍵はキーチェーンに保存します。自動収集をオフにしても保存済みの履歴は残ります。")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("URLのプレビューを自動取得", isOn: $linkPreviews)
                Text("オンにすると、履歴で選択中のHTTPSサイトに直接アクセスし、タイトル・説明・アイコンを取得します。URLのパスや検索パラメータもサイトに送信されます。限定公開のリンクなどを扱うときはオフにしてください。一時履歴では取得しません。")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Stepper("上限 \(limit)件", value: $limit, in: 1...1000)
                    Stepper("保存 \(days)日", value: $days, in: 1...365)
                    Button("適用…") { apply = true }.disabled(limit == store.maxCount && days == store.retentionDays)
                }
                Button("ピン留め以外の履歴を消去…", role: .destructive) { clear = true }
                Text("機密・一時データの指定や主なパスワード管理アプリは除外します。コピー元は前面のアプリ等から推定するため、機密情報を扱う間は自動収集をオフにしてください。")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Text("除外するアプリのバンドルID（1行に1件）")
                    Spacer()
                    Button("アプリを追加…", action: chooseApplication)
                }
                TextEditor(text: $store.excludedApps).font(.system(.body, design: .monospaced))
                    .frame(height: 62).overlay(RoundedRectangle(cornerRadius: 5).stroke(ShotTheme.border))
            }
            Section("ショートカット") {
                Text("Pacoなどと同じキーを使う場合は、どちらか一方を変更してください。操作メニューは履歴内でのみ有効です。")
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
                        Text("このキーは登録できませんでした。別の組み合わせを選んでください。").foregroundStyle(.orange)
                    }
                    if action == .history {
                        Text("履歴キーを1回押すと一覧が開きます。例えば ⌘⇧V なら、⌘⇧ を押したまま V を押すたびに次の項目に移ります。項目を選んでから修飾キーをすべて離すと貼り付けます。Esc で中止できます。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Toggle("⌘を押したまま C を2回押して編集", isOn: Binding(
                    get: { shortcuts.doubleCopy }, set: shortcuts.setDoubleCopy
                ))
                Text("自動貼り付けと2回押しにはアクセシビリティの許可が必要です。2回押しをオンにすると、ほかのアプリでのキー操作を検出します。キー入力は保存しません。画像は変更すると原本を含む下書きが撮影ライブラリに残ります。")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Text(AXIsProcessTrusted() ? "アクセシビリティ許可済み" : "手動でコピー・貼り付けが使えます")
                    Spacer()
                    Button("システム設定を開く") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    Button("再確認", action: shortcuts.retry)
                }
                if shortcuts.doubleCopy && !shortcuts.listening {
                    Text("2回押しの検出は停止中です。アクセスを許可して再確認してください。").foregroundStyle(.orange)
                }
            }
        }.formStyle(.grouped)
            .frame(minHeight: 0, maxHeight: .infinity)
            .onAppear { days = store.retentionDays; limit = store.maxCount }
            .alert("ピン留め以外のコピー履歴を削除しますか？", isPresented: $clear) {
                Button("キャンセル", role: .cancel) {}
                Button("消去", role: .destructive) { store.clearUnpinned() }
            }
            .alert("保存条件を変更しますか？", isPresented: $apply) {
                Button("キャンセル", role: .cancel) {}
                Button("適用") {
                    // Apply expansions before reductions to avoid transiently
                    // pruning more history than the new combined limits require.
                    if days > store.retentionDays { store.retentionDays = days }
                    store.maxCount = limit
                    store.retentionDays = days
                }
            } message: { Text("新しい条件を超えた未固定の履歴は削除されます。") }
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
