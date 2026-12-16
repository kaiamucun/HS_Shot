import AppKit
import SwiftUI

/// Take keyboard focus without bringing the workspace in front of the document.
final class QuickHistoryPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 448, height: 440),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        becomesKeyOnlyIfNeeded = false
    }
}

struct QuickHistoryView: View {
    @ObservedObject var controller: PastePanelController
    @ObservedObject var store: ClipboardStore
    @FocusState private var searching: Bool

    var body: some View {
        let rows = controller.rows
        let ids = rows.map(\.id)
        let current = controller.selection.cursor ?? ids.first
        let canPaste = controller.canPasteDirectly
        VStack(spacing: 0) {
            searchBar
            Divider()
            if rows.isEmpty {
                empty.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                                Button {
                                    controller.chooseQuickHistory(row.id, modifiers: NSApp.currentEvent?.modifierFlags ?? [])
                                } label: {
                                    QuickHistoryRow(row: row, index: index, active: current == row.id,
                                                    query: controller.query)
                                }
                                .buttonStyle(.plain)
                                .accessibilityHint(canPaste ? L("貼り付け") : L("コピー"))
                                .id(row.id)
                            }
                        }.padding(8)
                    }
                    .onChange(of: current) { _, id in if let id { proxy.scrollTo(id) } }
                    .onChange(of: controller.searchRequest) { _, _ in
                        if let current { proxy.scrollTo(current, anchor: .top) }
                    }
                }
            }
            Divider()
            footer(canPaste: canPaste)
        }
        .foregroundStyle(ShotTheme.text)
        .background(ShotTheme.panel)
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(ShotTheme.border))
        .tint(ShotTheme.accent).preferredColorScheme(.light)
        .environment(\.locale, AppLanguage.shared.locale)
        .onAppear { searching = true }
        .onChange(of: controller.searchRequest) { _, _ in searching = true }
        .onChange(of: ids) { _, updated in controller.selection.reconcile(updated) }
        .onChange(of: store.temporary) { _, _ in controller.resetPrivateState() }
        .onChange(of: AppLanguage.shared.isEnglish) { _, _ in controller.refreshWindowTitle() }
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: store.temporary ? "eye.slash" : "magnifyingglass")
                .foregroundStyle(store.temporary ? Color.orange : ShotTheme.accent)
            TextField(store.temporary ? L("一時履歴を検索") : L("コピー履歴を検索"), text: $controller.query)
                .textFieldStyle(.plain).font(.system(size: 15)).focused($searching)
                .foregroundStyle(ShotTheme.text)
            if !controller.query.isEmpty {
                Button { controller.query = ""; searching = true } label: { Image(systemName: "xmark.circle.fill") }
                    .accessibilityLabel(L("検索をクリア"))
            }
            Button {
                controller.quickPinnedOnly.toggle()
                searching = true
            } label: {
                Image(systemName: controller.quickPinnedOnly ? "pin.fill" : "pin")
                    .frame(width: 28, height: 28)
                    .foregroundStyle(controller.quickPinnedOnly ? ShotTheme.accent : ShotTheme.muted)
                    .background(controller.quickPinnedOnly ? ShotTheme.accentSoft : .clear,
                                in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
            }
            .help(controller.quickPinnedOnly ? L("すべての履歴を表示") : L("ピン留めだけ表示"))
            .accessibilityLabel(controller.quickPinnedOnly ? L("すべての履歴を表示") : L("ピン留めだけ表示"))
            Divider().frame(height: 18)
            Button(action: controller.hide) {
                Image(systemName: "xmark").frame(width: 22, height: 28).contentShape(Rectangle())
            }.accessibilityLabel(L("閉じる"))
        }.buttonStyle(.plain).foregroundStyle(ShotTheme.muted)
            .padding(.leading, 16).padding(.trailing, 11).frame(height: 51)
    }

    private var empty: some View {
        VStack(spacing: 12) {
            if store.items.isEmpty {
                Image(systemName: "doc.on.clipboard").font(.system(size: 28)).foregroundStyle(ShotTheme.muted)
                Text(L("コピー履歴は空です")).font(.headline)
                Text(store.enabled ? L("別のアプリでコピーすると、ここに表示されます。") :
                     L("自動収集をオンにすると、次のコピーから記録します。\n機密指定された項目やパスワード管理アプリは除外します。"))
                    .foregroundStyle(ShotTheme.muted).multilineTextAlignment(.center)
                HStack {
                    Button(L("今のコピーを追加"), action: controller.importCurrent)
                    if !store.enabled { Button(L("保存と除外の設定")) { controller.show(.settings) } }
                }
                if !store.enabled {
                    Button(L("自動収集をオンにする")) { store.enabled = true }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                Text(L("一致する項目がありません")).font(.headline)
                Button(L("すべての履歴を表示")) {
                    controller.query = ""
                    controller.quickPinnedOnly = false
                    searching = true
                }
            }
        }.padding(20)
    }

    private func footer(canPaste: Bool) -> some View {
        HStack(spacing: 8) {
            if let message = store.errorMessage ?? controller.message {
                Text(message).foregroundStyle(.red).help(message)
            } else if controller.holdingHistoryKey {
                Text(controller.pastingOnRelease ? L("V で次へ　キーを離して確定　esc で中止") : L("もう一度 V を押すと前のコピーへ"))
                    .foregroundStyle(ShotTheme.accent)
            } else {
                Text(canPaste ? L("↑↓ 選択　↩ 貼り付け") : L("↑↓ 選択　↩ コピー後に ⌘V"))
                    .fixedSize()
                if canPaste, let name = controller.targetName {
                    Label(name, systemImage: "arrow.up.forward.app").truncationMode(.tail)
                } else if controller.shortcuts.autoPaste && controller.targetName != nil && !AXIsProcessTrusted() {
                    Button(L("自動貼り付けを設定…")) {
                        controller.model.showPrivacyGuide()
                    }.buttonStyle(.link).help(L("自動貼り付けには「%@」の許可が必要です。", PrivacyPane.accessibility.title))
                }
            }
            Spacer(minLength: 0)
            Button { controller.show(.history) } label: {
                Label(L("詳細"), systemImage: "sidebar.right")
            }.buttonStyle(.plain).foregroundStyle(ShotTheme.accent).fixedSize()
                .help(L("プレビュー・編集・まとめ貼りを開く"))
        }
        .lineLimit(1).font(.system(size: 11, weight: .medium)).foregroundStyle(ShotTheme.muted)
        .padding(.horizontal, 14).frame(height: 37).background(ShotTheme.background)
    }
}
