import AppKit
import SwiftUI

struct PasteRecentFiles: View {
    @ObservedObject var controller: PastePanelController
    private let catalog: RecentCatalog
    private let fixture: Bool
    @State private var folders: [RecentFolder] = []
    @State private var listing = RecentListing()
    @State private var filter: URL?
    @State private var query = ""
    @State private var selection: Set<URL> = []
    @State private var revision = 0
    @State private var loading = false
    @FocusState private var tableFocused: Bool

    @MainActor init(controller: PastePanelController) {
        self.controller = controller
        catalog = RecentCatalog(library: controller.model.library.root)
        let env = ProcessInfo.processInfo.environment
        fixture = env["HSSHOT_LIBRARY_PATH"] != nil || env["HSSHOT_IMPORT_FIXTURE"] != nil
    }

    private var active: Bool {
        !fixture && controller.historyVisible && controller.tab == .recent && !controller.store.temporary
    }

    var body: some View {
        let rows = listing.results(in: filter, query: query)
        VStack(spacing: 0) {
            toolbar
            Divider()
            if let missing = listing.unavailable.first {
                Label("「\(missing.url.lastPathComponent)」を開けません。アクセス権を確認するか、登録し直してください。",
                      systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange).lineLimit(1).help(missing.url.path)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }
            Group {
                if loading {
                    ProgressView("最近のファイルを確認中…").controlSize(.small)
                } else if folders.isEmpty {
                    ContentUnavailableView("フォルダを追加してください", systemImage: "folder.badge.plus",
                        description: Text("ダウンロードやデスクトップを登録できます。\n各フォルダの新しいファイルを\(RecentCatalog.perFolder)件まで表示します。"))
                } else if rows.isEmpty {
                    ContentUnavailableView("一致するファイルがありません", systemImage: "doc.text.magnifyingglass",
                        description: Text("検索語やフォルダを変更するか、一覧を更新してください。"))
                } else {
                    table(rows)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack(spacing: 12) {
                Text("\(rows.count)件中 \(selection.count)件選択").font(.callout)
                Text("⌘・⇧クリックで複数選択　ダブルクリックで貼り付け")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Group {
                    Button("コピー") { send(selection, paste: false) }
                    Button("貼り付け") { send(selection, paste: true) }
                        .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                }.disabled(selection.isEmpty || loading)
            }.padding(.horizontal, 14).frame(height: 48)
        }
        .disabled(!active)
        .task(id: active ? revision : nil) { await reload() }
        .onChange(of: rows.map(\.id)) { _, ids in
            selection.formIntersection(ids)
            if selection.isEmpty, let first = ids.first { selection = [first] }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            TextField("ファイル名を検索", text: $query).textFieldStyle(.roundedBorder)
            Picker("フォルダ", selection: $filter) {
                Text("すべてのフォルダ").tag(nil as URL?)
                ForEach(folders) { folder in
                    Text(folder.url.lastPathComponent).tag(Optional(folder.url)).help(folder.url.path)
                }
            }.labelsHidden().frame(width: 175)
            Button("フォルダを追加…", systemImage: "folder.badge.plus", action: chooseFolder)
            Menu {
                ForEach(folders) { folder in
                    Button((folder.url.path as NSString).abbreviatingWithTildeInPath) {
                        do {
                            try catalog.unregister(folder)
                            refresh()
                        } catch { controller.message = error.localizedDescription }
                    }
                }
            } label: { Label("登録を解除", systemImage: "folder.badge.minus") }
                .fixedSize().disabled(folders.isEmpty).help("登録だけを解除します。フォルダとファイルは残ります。")
            Button("更新", systemImage: "arrow.clockwise", action: refresh)
                .labelStyle(.iconOnly).help("一覧を更新（⌘R）").keyboardShortcut("r")
        }.padding(.horizontal, 14).frame(height: 52)
    }

    private func table(_ rows: [RecentFile]) -> some View {
        Table(rows, selection: $selection) {
            TableColumn("ファイル名") { row in
                Label(row.url.lastPathComponent, systemImage: "doc")
                    .lineLimit(1).truncationMode(.middle).help(row.url.path)
            }
            TableColumn("フォルダ") { row in
                Text(row.folder.url.lastPathComponent).lineLimit(1).help(row.folder.url.path)
            }.width(min: 90, ideal: 145, max: 250)
            TableColumn("追加・更新日時") { row in
                Text(row.date.formatted(date: .numeric, time: .shortened)).lineLimit(1)
            }.width(155)
            TableColumn("サイズ") { row in
                Text(ByteCountFormatter.string(fromByteCount: Int64(row.bytes), countStyle: .file))
            }.width(90)
        }
        .focused($tableFocused)
        .onAppear { tableFocused = true }
        .contextMenu(forSelectionType: URL.self) { ids in
            if !ids.isEmpty {
                Button("コピー") { send(ids, paste: false) }
                Button("貼り付け") { send(ids, paste: true) }
            }
        } primaryAction: { ids in send(ids, paste: true) }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.message = "直下のファイルを新しい順に\(RecentCatalog.perFolder)件まで表示します。登録先はこのMacに暗号化して保存します。"
        panel.prompt = "登録"
        guard panel.runModal() == .OK, let folder = panel.url, active else { return }
        do {
            try catalog.register(folder)
            query = ""
            filter = nil
            refresh()
        } catch { controller.message = error.localizedDescription }
    }

    private func refresh() {
        controller.message = nil
        revision += 1
    }

    private func reload() async {
        listing = RecentListing()
        selection = []
        guard active else { folders = []; return }
        loading = true
        do {
            folders = try catalog.registered()
            if let filter, !folders.contains(where: { $0.url == filter }) { self.filter = nil }
            let result = try await catalog.scan(folders)
            guard !Task.isCancelled, active else { return }
            listing = result
        } catch {
            guard !Task.isCancelled, active else { return }
            controller.message = error.localizedDescription
        }
        loading = false
    }

    private func send(_ ids: Set<URL>, paste: Bool) {
        guard active, !loading, !ids.isEmpty else { return }
        let files = listing.results(in: filter, query: query).filter { ids.contains($0.id) }
        do {
            guard files.count == ids.count else { throw RecentFileError.stale }
            controller.send([try catalog.prepare(files)], paste: paste)
        } catch { controller.message = error.localizedDescription }
    }
}
