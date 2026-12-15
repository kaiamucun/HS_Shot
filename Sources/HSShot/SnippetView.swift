import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SnippetView: View {
    @ObservedObject var store: SnippetStore
    let previous: () -> ClipItem?
    let onCopy: (ClipItem) -> Void
    let onPaste: (ClipItem) -> Void
    var clipboardRevision: (() -> Int)? = nil

    @State private var folder: String?
    @State private var query = ""
    @State private var selectedID: UUID?
    @State private var invocation: SnippetInvocation?
    @State private var editingFolder = false
    @State private var originalFolder: String?
    @State private var folderName = ""
    @State private var removing: Snippet?
    @State private var removingFolder = false
    @State private var transferNotice: (() -> String)?

    var body: some View {
        let items = store.book.filtered(query: query, folder: folder)
        VStack(spacing: 0) {
            if let error = store.errorMessage ?? store.syncErrorMessage {
                HStack {
                    Text(error).foregroundStyle(.red).lineLimit(2).help(error)
                    Spacer()
                    if store.syncErrorMessage != nil {
                        Button(L("再同期")) { store.sync() }.disabled(store.syncing)
                        Button(L("同期先を選び直す…")) { chooseFolder() }
                    }
                    if !store.ready { Button(L("再試行")) { store.start() } }
                    else {
                        Button(L("閉じる")) {
                            if store.errorMessage != nil { store.errorDetails = nil }
                            else { store.syncErrorDetails = nil }
                        }
                    }
                }.font(.caption).padding(8)
            } else if let transferNotice {
                HStack {
                    Text(transferNotice())
                    Spacer()
                    Button(L("閉じる")) { self.transferNotice = nil }
                }.font(.caption).padding(8)
            }
            HStack(spacing: 0) {
                sidebar(items).frame(width: 250).background(ShotTheme.sidebar)
                Divider()
                Group {
                    if let selected = items.first(where: { $0.id == selectedID }) ?? items.first {
                        detail(selected)
                    } else {
                        ContentUnavailableView(query.isEmpty ? L("スニペットがありません") : L("一致する項目がありません"),
                                               systemImage: query.isEmpty ? "square.on.square" : "magnifyingglass",
                                               description: Text(query.isEmpty ? L("「新規」で定型文・プロンプト・画像を登録できます。") : L("検索語やフォルダを変更してください。")))
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).background(ShotTheme.panel)
            }.disabled(!store.ready)
        }
        .onChange(of: store.book.folders) { _, names in
            if let folder, !names.contains(folder) { self.folder = nil }
        }
        .onChange(of: items.map(\.id), initial: true) { _, ids in
            if selectedID.map(ids.contains) != true { selectedID = ids.first }
        }
        .sheet(item: $store.draft) { draft in
            SnippetEditor(store: store, item: draft) { saved in
                query = ""
                folder = saved.folder.isEmpty ? nil : saved.folder
                selectedID = store.book.entries.first?.id
            }
        }
        .sheet(item: $invocation) { action in
            SnippetFill(store: store, action: action, previous: previous, clipboardRevision: clipboardRevision) { item in
                invocation = nil
                (action.paste ? onPaste : onCopy)(item)
            }
        }
        .alert(originalFolder == nil ? L("新しいフォルダ") : L("フォルダ名を変更"), isPresented: $editingFolder) {
            TextField(L("フォルダ名"), text: $folderName)
            Button(L("キャンセル"), role: .cancel) {}
            Button(L("保存")) {
                let name = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
                attempt {
                    try store.changeFolder(originalFolder, to: name)
                    folder = name
                }
            }.disabled(folderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .alert(L("フォルダを削除しますか？"), isPresented: $removingFolder) {
            Button(L("キャンセル"), role: .cancel) {}
            Button(L("削除"), role: .destructive) {
                attempt {
                    try store.changeFolder(folder, to: "")
                    folder = nil
                }
            }
        } message: { Text(L("中のスニペットは残ります。")) }
        .alert(L("スニペットを削除しますか？"), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { item in
            Button(L("キャンセル"), role: .cancel) {}
            Button(L("削除"), role: .destructive) { attempt { try store.remove(item.id) } }
        } message: { Text($0.title) }
    }

    private func sidebar(_ items: [Snippet]) -> some View {
        VStack(spacing: 8) {
            HStack {
                Picker(L("フォルダ"), selection: $folder) {
                    Text(L("すべてのフォルダ")).tag(nil as String?)
                    ForEach(store.book.folders, id: \.self) { Text($0).tag(Optional($0)) }
                }.labelsHidden().frame(maxWidth: .infinity)
                Menu {
                    Button(L("フォルダを作成…")) { editFolder(nil) }
                    if let folder {
                        Button(L("名前を変更…")) { editFolder(folder) }
                        Button(L("フォルダを削除…"), role: .destructive) { removingFolder = true }
                    }
                } label: { Image(systemName: "folder.badge.gearshape") }
                    .menuStyle(.borderlessButton).fixedSize().help(L("フォルダを管理"))
            }
            TextField(L("名前・本文・種類で検索"), text: $query).textFieldStyle(.roundedBorder)
            List(items, selection: $selectedID) { snippet in
                HStack {
                    Image(systemName: snippet.kind.icon).frame(width: 20)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(snippet.title).lineLimit(1)
                        Text(snippet.folder.isEmpty ? snippet.kind.label : snippet.folder)
                            .lineLimit(1).font(.caption).foregroundStyle(.secondary)
                    }
                }.tag(snippet.id)
            }.listStyle(.plain).scrollContentBackground(.hidden)
            HStack {
                Menu(L("新規")) {
                    Button(L("定型文")) { create(.text) }.keyboardShortcut("n")
                    Button(L("プロンプト")) { create(.prompt) }
                    Button(L("画像")) { create(.image) }
                }.fixedSize()
                Spacer()
                Menu(L("管理")) {
                    Button(L("読み込む…")) { importBook() }
                    Button(L("書き出す…")) { exportBook() }
                    Divider()
                    if store.syncFolder != nil {
                        Button(L("今すぐ同期")) { store.sync() }.disabled(store.syncing)
                        Button(L("同期先を選び直す…")) { chooseFolder() }
                        Button(L("同期をオフにする")) { attempt { try store.setSyncFolder(nil) } }
                    } else {
                        Button(L("iCloud Driveと同期…")) { chooseFolder() }
                    }
                }.fixedSize()
            }
            if let url = store.syncFolder {
                HStack {
                    Image(systemName: "icloud")
                    Text(store.syncing ? L("同期中…") : L("同期先　") + url.lastPathComponent).lineLimit(1)
                    Spacer()
                    if let date = store.lastSync { Text(date, style: .time) }
                }.font(.caption).foregroundStyle(ShotTheme.muted).help(url.path)
            }
        }.padding(12)
    }

    private func detail(_ item: Snippet) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(item.kind.label, systemImage: item.kind.icon).foregroundStyle(ShotTheme.muted)
                Spacer()
                Button(L("編集")) { store.draft = item }
                Button(role: .destructive) { removing = item } label: { Image(systemName: "trash") }.help(L("削除"))
            }
            Text(item.title).font(.title3.bold()).lineLimit(2)
            if let data = item.imageData, let image = NSImage(data: data) {
                Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    Text(verbatim: item.body).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: .infinity)
            }
            HStack {
                Spacer()
                Button(L("コピー")) { use(item, paste: false) }
                Button(L("貼り付け")) { use(item, paste: true) }.buttonStyle(.borderedProminent)
            }
        }.padding(18)
    }

    private func use(_ item: Snippet, paste: Bool) {
        do { try store.refresh() }
        catch { store.errorDetails = { error.localizedDescription }; return }
        guard store.book.entries.contains(where: { $0.id == item.id }) else {
            store.errorDetails = { SnippetError.staleTemplate.localizedDescription }
            return
        }
        let send = paste ? onPaste : onCopy
        if let image = item.imageData {
            send(ClipItem(kind: .image, imageData: image))
            return
        }
        let template = SnippetTemplate(item.body)
        if template.usesClipboard || !template.fields.isEmpty {
            invocation = SnippetInvocation(id: item.id, template: template, paste: paste)
        } else {
            attempt { send(ClipItem(kind: .text, text: try template.render())) }
        }
    }

    private func create(_ kind: Snippet.Kind) {
        let sample = kind == .prompt ? L("次の内容を3行で要約してください。\n\n{{clipboard}}") : ""
        store.draft = Snippet(kind: kind, title: "", body: sample, folder: folder ?? "")
    }

    private func editFolder(_ name: String?) {
        originalFolder = name
        folderName = name ?? ""
        editingFolder = true
    }

    private func attempt(_ action: () throws -> Void) {
        transferNotice = nil
        store.errorDetails = nil
        do { try action() } catch { store.errorDetails = { error.localizedDescription } }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.message = L("各Macで同じiCloud Drive内の専用フォルダを選んでください。全スニペットを暗号化なしのJSONで保存します。削除も同期され、同期をオフにしてもファイルは残ります。")
        panel.prompt = L("同期を開始")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        attempt { try store.setSyncFolder(url) }
    }

    private func importBook() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.message = L("Wacoから書き出したスニペットを追加します。すでにある項目は上書きしません。")
        if panel.runModal() == .OK, let url = panel.url {
            attempt {
                let count = store.book.entries.count
                try store.importBook(from: url)
                let added = store.book.entries.count - count
                transferNotice = { added > 0 ? LF("フォルダを含めて%@件を追加しました。", added) : L("新しく追加する項目はありませんでした。") }
                if added > 0 {
                    query = ""
                    folder = nil
                    selectedID = store.book.entries.first { $0.kind != .folder }?.id
                }
            }
        }
    }

    private func exportBook() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = L("Waco スニペット.json")
        panel.message = L("全フォルダのスニペットを暗号化なしで書き出します。保存先にご注意ください。")
        if panel.runModal() == .OK, let url = panel.url {
            attempt {
                try store.exportBook(to: url)
                transferNotice = { L("「%@」に書き出しました。", url.lastPathComponent) }
            }
        }
    }
}

private struct SnippetEditor: View {
    @ObservedObject var store: SnippetStore
    @State var item: Snippet
    let saved: (Snippet) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var errorMessage: Error?

    var body: some View {
        let changed = store.book.retired.contains(item.id)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(item.kind.label, systemImage: item.kind.icon).font(.headline)
                Spacer()
                Picker(L("フォルダ"), selection: $item.folder) {
                    Text(L("未分類")).tag("")
                    ForEach(store.book.folders, id: \.self) { Text($0).tag($0) }
                }.frame(width: 220)
            }
            TextField(L("表示名（120文字まで）"), text: $item.title).textFieldStyle(.roundedBorder)
            if changed {
                Text(L("編集中に元の項目が変更または削除されました。変更内容は別の項目として保存できます。"))
                    .foregroundStyle(.orange).font(.caption)
            }
            if item.kind == .image {
                if let data = item.imageData, let image = NSImage(data: data) {
                    Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 180)
                }
                Button(L("画像を選ぶ…")) { chooseImage() }
            } else {
                TextEditor(text: $item.body).font(.body).padding(5).frame(height: 175)
                    .background(.background, in: RoundedRectangle(cornerRadius: 6))
                HStack {
                    Menu(L("末尾に追加")) {
                        Button(L("日付")) { item.body += "{{date}}" }
                        Button(L("時刻")) { item.body += "{{time}}" }
                        Button(L("直前のコピー")) { item.body += "{{clipboard}}" }
                        Button(L("入力欄")) { item.body += L("{{input name=\"宛名\" default=\"ご担当者\"}}") }
                    }.fixedSize()
                    Text(L("欄名や初期値は本文で変更できます。")).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Text("\(item.body.count) / 20,000").font(.caption)
                }
            }
            if let errorMessage { Text(errorMessage.localizedDescription).foregroundStyle(.red).font(.caption) }
            HStack {
                Text(store.syncFolder == nil ? L("このMacに暗号化して保存") : L("同期先にも暗号化なしで保存"))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(L("キャンセル")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(changed ? L("別の項目として保存") : L("保存")) {
                    do {
                        try store.save(item)
                        saved(item)
                        dismiss()
                    } catch { errorMessage = error }
                }.keyboardShortcut("s").buttonStyle(.borderedProminent)
            }
        }.padding(20).frame(width: 530).interactiveDismissDisabled()
            .onChange(of: store.book.folders) { _, names in
                if !item.folder.isEmpty && !names.contains(item.folder) { item.folder = "" }
            }
    }

    private func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .webP]
        if panel.runModal() == .OK, let url = panel.url {
            do {
                item.imageData = try Snippet.png(from: url)
                if item.title.isEmpty { item.title = url.deletingPathExtension().lastPathComponent }
                errorMessage = nil
            } catch { errorMessage = error }
        }
    }
}

private struct SnippetInvocation: Identifiable {
    let id: UUID
    let template: SnippetTemplate
    let paste: Bool
}

private struct SnippetFill: View {
    @ObservedObject var store: SnippetStore
    let action: SnippetInvocation
    let previous: () -> ClipItem?
    let clipboardRevision: (() -> Int)?
    let send: (ClipItem) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var values = [String: String]()
    @State private var preview: SnippetPreview?
    @State private var errorMessage: Error?

    var body: some View {
        let stale = store.book.retired.contains(action.id)
        VStack(alignment: .leading, spacing: 12) {
            Text(preview != nil ? L("内容を確認・調整") : L("差し込み内容")).font(.headline)
            if let binding = Binding($preview) {
                TextEditor(text: binding.text).frame(height: 200)
            } else {
                if action.template.usesClipboard {
                    Text(L("「確認」で直前にコピーしたテキストを読み込みます。"))
                }
                if !action.template.fields.isEmpty {
                    ScrollView {
                        ForEach(action.template.fields) { field in
                            VStack(alignment: .leading) {
                                Text(field.name).lineLimit(1)
                                TextField(field.name, text: Binding(get: { values[field.name] ?? field.initial },
                                                                   set: { values[field.name] = $0 }), axis: .vertical)
                                    .textFieldStyle(.roundedBorder).lineLimit(1...5)
                            }
                        }
                    }.frame(maxHeight: 200)
                }
            }
            if stale { Text(SnippetError.staleTemplate.localizedDescription).foregroundStyle(.red).font(.caption) }
            else if let errorMessage { Text(errorMessage.localizedDescription).foregroundStyle(.red).font(.caption) }
            HStack {
                Button(L("キャンセル")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if let preview {
                    Button(L("戻る")) { self.preview = nil; errorMessage = nil }
                    Button(action.paste ? L("貼り付け") : L("コピー")) {
                        do {
                            try store.refresh()
                            guard let preview = self.preview else { return }
                            try send(preview.confirmedItem(in: store.book, previous: previous, clipboardRevision: clipboardRevision))
                        } catch { errorMessage = error }
                    }
                    .keyboardShortcut(.return, modifiers: .command).buttonStyle(.borderedProminent)
                    .disabled(preview.text.isEmpty || stale || errorMessage != nil)
                } else {
                    Button(L("確認")) { prepare() }.buttonStyle(.borderedProminent).disabled(stale)
                }
            }
        }.padding(20).frame(width: 500)
    }

    private func prepare() {
        do {
            try store.refresh()
            guard !store.book.retired.contains(action.id) else { throw SnippetError.staleTemplate }
            preview = try SnippetPreview(snippetID: action.id, template: action.template, values: values,
                                         previous: previous, clipboardRevision: clipboardRevision)
            errorMessage = nil
        } catch { errorMessage = error }
    }
}
