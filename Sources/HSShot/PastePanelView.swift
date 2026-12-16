import AppKit
import SwiftUI

struct PastePanelView: View {
    @ObservedObject var controller: PastePanelController
    @ObservedObject private var store: ClipboardStore
    @ObservedObject private var shortcuts: PasteShortcuts

    @MainActor init(controller: PastePanelController) {
        self.controller = controller
        self.store = controller.store
        self.shortcuts = controller.shortcuts
    }

    private var tabs: some View {
        HStack(spacing: 4) {
            ForEach(PasteTab.allCases, id: \.self) { tab in
                if tab.availableInTemporaryMode || !store.temporary {
                    Button {
                        controller.tab = tab
                        if tab == .editor { controller.markTextActive() }
                    } label: {
                        Label(tab.title, systemImage: tab.icon)
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 7).frame(height: 28)
                            .foregroundStyle(tab == controller.tab ? ShotTheme.accent : ShotTheme.muted)
                            .background(tab == controller.tab ? ShotTheme.accentSoft : .clear,
                                        in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }
        .fixedSize()
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                WacoIcon(side: 23).padding(.trailing, 5)
                ViewThatFits(in: .horizontal) {
                    tabs
                    tabs.labelStyle(.titleOnly)
                }
                Spacer()
                if store.temporary { Label(L("一時履歴"), systemImage: "eye.slash").foregroundStyle(.orange).fixedSize() }
                Toggle(L("自動収集"), isOn: $store.enabled).toggleStyle(.switch).controlSize(.small).fixedSize()
                    .help(L("オンにした後のコピーを記録します。除外アプリは設定で指定できます。"))
            }.padding(.horizontal, 14).frame(height: 48)
            Divider()
            Group {
                switch controller.tab {
                case .history:
                    PasteHistory(controller: controller, store: store, library: controller.model.library,
                                 index: controller.model.textIndex)
                case .snippets:
                    if !store.temporary {
                        SnippetView(store: controller.snippets, previous: controller.previousForSnippet,
                                    onCopy: { controller.send([$0], paste: false) },
                                    onPaste: { controller.send([$0], paste: true) },
                                    clipboardRevision: { controller.clipboardRevision })
                    }
                case .recent:
                    if !store.temporary { PasteRecentFiles(controller: controller) }
                case .editor: PasteTextEditor(controller: controller, store: store).id(controller.editorSession)
                case .tools:
                    MediaToolsView(imageData: controller.media?.imageData, colorText: controller.media?.text ?? "",
                                   onCopy: { controller.send([$0], paste: false) }, onEditImage: controller.editImage)
                        .id(controller.media?.id)
                case .settings:
                    PasteSettings(store: store, shortcuts: shortcuts, privacy: controller.model.privacy,
                                  showPrivacyGuide: controller.model.showPrivacyGuide)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack(spacing: 8) {
                if let error = store.errorMessage {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red).help(error)
                    Button(L("閉じる")) { store.errorDetails = nil }.buttonStyle(.link)
                } else if controller.pastingOnRelease {
                    Label(L("V で次へ　キーを離して確定　esc で中止"), systemImage: "keyboard")
                        .foregroundStyle(ShotTheme.accent)
                } else if let message = controller.message {
                    Text(message).foregroundStyle(ShotTheme.accent).help(message)
                    Button { controller.notice = nil } label: { Image(systemName: "xmark.circle") }.buttonStyle(.plain)
                } else if controller.tab == .history {
                    Text(L("↑↓ 移動　⇧↩ 選択　⌘C コピー　↩ 貼り付け　Space 拡大・縮小　esc 戻る"))
                } else {
                    Text(store.temporary ? L("一時履歴を終了すると、今回の履歴は消えます。") : L("コピー履歴はこのMacに保存します。"))
                }
                Spacer()
                if let target = controller.targetName, controller.canPasteDirectly {
                    Label(target, systemImage: "arrow.up.forward.app")
                } else {
                    Label(L("コピー後に ⌘V"), systemImage: "doc.on.clipboard")
                }
            }.font(.caption).lineLimit(1).foregroundStyle(ShotTheme.muted).padding(.horizontal, 14)
                .frame(height: 31).background(ShotTheme.background)
        }
        .environment(\.locale, AppLanguage.shared.locale)
        .onChange(of: AppLanguage.shared.isEnglish) { _, _ in controller.refreshWindowTitle() }
        .onChange(of: store.temporary) { _, _ in controller.resetPrivateState() }
        .onChange(of: controller.tab) { _, tab in
            controller.commands = false
            controller.notice = nil
            if tab != .editor { controller.findInEditor = false }
        }
        .background(ShotTheme.panel)
        .preferredColorScheme(.light).tint(ShotTheme.accent)
    }
}

private struct PasteHistory: View {
    @ObservedObject var controller: PastePanelController
    @ObservedObject var store: ClipboardStore
    @ObservedObject var library: LibraryStore
    @ObservedObject var index: LibraryTextIndex
    @FocusState private var searching: Bool

    var body: some View {
        let rows = controller.rows
        let ids = rows.map(\.id)
        let available = controller.selection.order.isEmpty ? Set(ids) : Set(controller.availableEntries.map(\.id))
        let selected = controller.selectedEntries(in: rows)
        let current = rows.first { $0.id == controller.selection.cursor } ?? rows.first ?? selected.first
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(ShotTheme.muted)
                    TextField(L("本文・画像内の文字・ファイル名"), text: $controller.query)
                        .textFieldStyle(.plain).focused($searching)
                    if !controller.query.isEmpty {
                        Button { controller.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .foregroundStyle(.secondary).buttonStyle(.plain)
                    }
                }.padding(8).background(ShotTheme.background, in: RoundedRectangle(cornerRadius: 7))
                Picker(L("種類"), selection: $controller.kind) {
                    Text(L("すべての種類")).tag(nil as ClipKind?)
                    ForEach(ClipKind.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                }.labelsHidden().frame(width: 118)
                PasteLengthButton(filter: $controller.lengthFilter)
                if !store.temporary {
                    Toggle(L("撮影も検索"), isOn: $controller.includeCaptures)
                        .disabled(controller.lengthFilter.isActive)
                        .help(L("通常の撮影と編集完了した画像を含めます。共有用原本、下書きと旧版の未判別画像は含みません。"))
                }
                Button(L("今のコピーを追加"), action: controller.importCurrent)
                    .help(L("自動収集がオフでも、コピー元を確認できた項目を1件保存します。"))
                Button(action: controller.toggleExpanded) {
                    Image(systemName: controller.expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                }
                .accessibilityLabel(controller.expanded ? L("一覧を元に戻す") : L("一覧を拡大"))
                .help(L("一覧を拡大・縮小（検索欄が空のときは Space）"))
            }.padding(.horizontal, 14).frame(height: 52)
            Divider()
            if let current {
                GeometryReader { geometry in
                  HStack(spacing: 0) {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 3) {
                                if rows.isEmpty {
                                    Text(L("検索結果はありません。右の選択は保持しています。"))
                                        .font(.callout).foregroundStyle(ShotTheme.muted).padding()
                                }
                                ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
                                    historyRow(row, active: row.id == current.id, ids: ids, index: i).id(row.id)
                                }
                            }.padding(8)
                        }.onChange(of: current.id, initial: true) { _, id in proxy.scrollTo(id) }
                        .onChange(of: controller.expanded) { _, _ in proxy.scrollTo(current.id, anchor: .center) }
                    }.frame(width: controller.expanded ? max(304, geometry.size.width * 0.46) : 304)
                        .background(ShotTheme.sidebar)
                    Divider()
                    if !controller.selection.order.isEmpty {
                        PasteOrder(controller: controller, selected: selected)
                    } else {
                        PastePreview(row: current, library: library, controller: controller).id(current.id)
                    }
                  }
                }
                Divider()
                actions(current, selected: selected)
            } else {
                ContentUnavailableView {
                    Label(isFiltered ? L("一致する項目がありません") : L("コピー履歴は空です"),
                          systemImage: "doc.on.clipboard")
                } description: {
                    Text(emptyHelp).multilineTextAlignment(.center)
                } actions: {
                    if controller.lengthFilter.isActive {
                        Button(L("文字数の指定を解除")) { controller.lengthFilter = PasteLengthFilter() }
                    } else if !store.enabled && store.items.isEmpty {
                        Button(L("自動収集をオンにする")) { store.enabled = true }.buttonStyle(.borderedProminent)
                        Button(L("保存と除外の設定")) { controller.tab = .settings }
                    }
                }
            }
        }
        .onAppear { searching = true; controller.selection.reconcile(ids, available: available) }
        .onChange(of: ids) { _, updated in controller.selection.reconcile(updated, available: available) }
        .onChange(of: available) { _, updated in controller.selection.reconcile(ids, available: updated) }
        .onChange(of: controller.searchRequest) { _, _ in searching = true }
        .alert(L("選択したコピー履歴を削除しますか？"), isPresented: Binding(
            get: { controller.deletion != nil }, set: { if !$0 { controller.deletion = nil } }
        ), presenting: controller.deletion) { pending in
            Button(L("キャンセル"), role: .cancel) {}
            Button(L("削除"), role: .destructive) {
                store.remove(pending)
                controller.selection = PasteSelection()
            }
        } message: { pending in
            Text(LF("選択した%@件を削除します。選択に含まれるピン留めも削除します。元のファイルは残ります。", pending.count))
        }
    }

    private var isFiltered: Bool {
        !controller.query.isEmpty || controller.kind != nil || controller.lengthFilter.isActive
    }

    private var emptyHelp: String {
        if controller.lengthFilter.isActive { return L("キーワード・種類・文字数の指定を確認してください。") }
        if controller.includeCaptures && index.isIndexing { return L("撮影した画像の文字を読み取り中です。") }
        if isFiltered { return L("キーワードや種類を変更してください。") }
        if store.enabled { return L("別のアプリでコピーすると、ここに表示されます。") }
        return L("自動収集をオンにすると、次のコピーから記録します。\n機密指定された項目やパスワード管理アプリは除外します。")
    }

    private func historyRow(_ row: PasteEntry, active: Bool, ids: [UUID], index: Int) -> some View {
        let number = controller.selection.order.firstIndex(of: row.id)
        return HStack(spacing: 9) {
            Button { controller.selection.toggle(row.id) } label: {
                if let number {
                    Text("\(number + 1)").font(.caption.bold()).foregroundStyle(.white)
                        .frame(width: 22, height: 22).background(ShotTheme.accent, in: Circle())
                } else {
                    Image(systemName: "circle").foregroundStyle(ShotTheme.muted).frame(width: 22, height: 22)
                }
            }.buttonStyle(.plain).accessibilityLabel(number == nil ? L("まとめ貼りに追加") : L("選択を解除"))
            Button {
                let flags = NSApp.currentEvent?.modifierFlags ?? []
                if flags.contains(.shift) { controller.selection.extend(to: row.id, ids: ids) }
                else if flags.contains(.command) { controller.selection.toggle(row.id) }
                else { controller.selection.focus(row.id) }
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 5) {
                        Label(row.label, systemImage: row.symbol)
                        if row.pinned { Image(systemName: "pin.fill").foregroundStyle(ShotTheme.accent) }
                        if (controller.expanded || controller.lengthFilter.isActive),
                           case .clip(let item) = row, !item.text.isEmpty {
                            Text(LF("%@字", item.textCount)).monospacedDigit().lineLimit(1)
                        }
                        Spacer()
                        if index < 9 && controller.selection.order.isEmpty {
                            Text("⌘\(index + 1)").monospacedDigit().foregroundStyle(ShotTheme.accent)
                                .help(L("この項目を直接貼り付け"))
                        }
                        Text(row.date, format: .dateTime.month().day().hour().minute())
                    }.font(.caption).foregroundStyle(ShotTheme.muted)
                    Text(verbatim: controller.expanded ? row.expandedTitle : row.title)
                        .font(.system(size: 13, weight: active ? .semibold : .regular))
                        .multilineTextAlignment(.leading).lineLimit(controller.expanded ? 4 : 1)
                        .truncationMode(.tail)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }.padding(.horizontal, 9).padding(.vertical, 8)
            .background(active ? ShotTheme.panel : .clear, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(active ? ShotTheme.accent.opacity(0.6) : .clear))
    }

    private func actions(_ row: PasteEntry, selected: [PasteEntry]) -> some View {
        let multiple = !controller.selection.order.isEmpty
        return HStack(spacing: 10) {
            if multiple {
                Button(L("選択解除")) { controller.selection = PasteSelection(cursor: row.id) }
                if selected.count > 1 && selected.allSatisfy({ $0.kind != .image && $0.kind != .files }) {
                    Button(L("テキストを結合して編集"), action: controller.editCombined)
                }
            } else {
                if case .clip(let clip) = row {
                    Button { store.togglePin(clip.id) } label: {
                        Image(systemName: clip.pinned ? "pin.slash" : "pin")
                    }.help(clip.pinned ? L("ピン留めを解除") : L("ピン留め")).keyboardShortcut("p")
                }
                Button(L("編集")) { edit(row) }.keyboardShortcut("e")
                    .help(L("画像に変更を加えると再編集用の原本と下書きが撮影ライブラリに保存されます。"))
                if row.kind == .image {
                    Button(L("文字を認識")) { controller.withEntry(row, perform: controller.recognize) }
                    Button(L("サイズ・形式")) { controller.withEntry(row, perform: controller.openTools) }
                }
            }
            Button { controller.commands.toggle() } label: { Label(L("操作"), systemImage: "ellipsis.circle") }
                .popover(isPresented: $controller.commands) { commandList(row, selected: selected) }
            Spacer()
            Button(L("コピー")) { controller.sendSelected(paste: false) }
            Button(multiple ? LF("%@件をまとめ貼り", selected.count) : L("貼り付け")) { controller.sendSelected(paste: true) }
                .buttonStyle(.borderedProminent)
        }.padding(.horizontal, 14).frame(height: 48)
    }

    private func edit(_ row: PasteEntry) {
        if case .capture(let item) = row { controller.hide(); controller.model.edit(item) }
        else { controller.withEntry(row, perform: controller.edit) }
    }

    private func commandList(_ row: PasteEntry, selected: [PasteEntry]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if controller.selection.order.isEmpty {
                command(L("編集"), "square.and.pencil") { edit(row) }
                if !store.temporary && row.kind != .files {
                    command(L("スニペットに登録…"), "text.badge.plus") {
                        controller.withEntry(row, perform: controller.registerSnippet)
                    }
                }
                if row.kind == .color || row.kind == .image {
                    command(L("画像と色のツール"), "paintpalette") { controller.withEntry(row, perform: controller.openTools) }
                }
            }
            command(L("まとめ貼りの選択を切り替え"), "checkmark.circle") { controller.selection.toggle(row.id) }
            if selected.allSatisfy({ if case .clip = $0 { return true }; return false }) {
                command(L("選択した履歴を削除…"), "trash", action: controller.requestDeletion)
            }
        }.padding(16).frame(minWidth: 210)
    }

    private func command(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button { controller.commands = false; action() } label: {
            Label(title, systemImage: icon).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

private extension PasteEntry {
    var expandedTitle: String {
        guard case .clip(let item) = self else { return title }
        let source = item.kind == .image ? item.ocr : item.text
        if item.kind == .files { return item.files.prefix(4).map(\.lastPathComponent).joined(separator: "\n") }
        let excerpt = source.prefix(450).trimmingCharacters(in: .whitespacesAndNewlines)
        return excerpt.isEmpty ? title : excerpt
    }
}

private struct PasteOrderToken: Codable, Transferable {
    let id: UUID
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .json).visibility(.ownProcess)
    }
}

private struct PasteOrder: View {
    @ObservedObject var controller: PastePanelController
    let selected: [PasteEntry]
    @FocusState private var customFocused: Bool
    @State private var dropTarget: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(L("貼り付け順"), systemImage: "list.number").font(.headline)
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(Array(selected.enumerated()), id: \.element.id) { i, row in
                        HStack {
                            Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
                                .help(L("ドラッグして順番を変更"))
                            Text("\(i + 1)").foregroundStyle(ShotTheme.accent)
                            Text(row.title).lineLimit(1)
                            Spacer()
                            Button { controller.selection.move(row.id, by: -1) } label: { Image(systemName: "arrow.up") }
                                .help(L("前へ移動")).disabled(i == 0)
                            Button { controller.selection.move(row.id, by: 1) } label: { Image(systemName: "arrow.down") }
                                .help(L("後ろへ移動")).disabled(i == selected.count - 1)
                            Button { controller.selection.toggle(row.id) } label: { Image(systemName: "minus.circle") }
                                .help(L("選択から外す"))
                        }.padding(8).background(ShotTheme.background, in: RoundedRectangle(cornerRadius: 7))
                            .overlay(RoundedRectangle(cornerRadius: 7)
                                .stroke(dropTarget == row.id ? ShotTheme.accent : .clear))
                            .draggable(PasteOrderToken(id: row.id))
                            .dropDestination(for: PasteOrderToken.self) { dragged, _ in
                                guard let id = dragged.first?.id, controller.selection.order.contains(id) else { return false }
                                controller.selection.move(id, to: row.id)
                                return true
                            } isTargeted: { active in
                                if active { dropTarget = row.id }
                                else if dropTarget == row.id { dropTarget = nil }
                            }
                    }
                }
            }
            if selected.allSatisfy({ $0.kind != .image && $0.kind != .files }) {
                HStack {
                    Picker(L("区切り"), selection: $controller.separator) {
                        ForEach(PasteSeparator.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.frame(width: 150)
                    if controller.separator == .custom {
                        TextField(L("例  / "), text: $controller.custom).focused($customFocused)
                            .onChange(of: customFocused) { _, active in controller.editingSeparator = active }
                            .onDisappear { controller.editingSeparator = false }
                    }
                    Toggle(L("前後の空白を除く"), isOn: $controller.trim)
                }
            } else {
                if selected.allSatisfy({ $0.kind == selected.first?.kind }) {
                    Text(L("複数の貼り付けは受け取り側の対応が必要です。")).foregroundStyle(.secondary).font(.caption)
                } else {
                    Label(L("文字、画像、ファイルは種類ごとに分けてください。"), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).font(.caption)
                }
            }
        }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
