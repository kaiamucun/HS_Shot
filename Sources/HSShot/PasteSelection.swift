import AppKit
import ImageIO

enum PasteTab: String, CaseIterable {
    case history = "コピー履歴", snippets = "スニペット", recent = "最近のファイル"
    case editor = "テキスト編集", tools = "画像と色", settings = "設定"

    var title: String { L(rawValue) }

    var availableInTemporaryMode: Bool { self != .snippets && self != .recent }

    var icon: String {
        switch self {
        case .history: return "clipboard"
        case .recent: return "folder"
        case .snippets: return "text.badge.plus"
        case .editor: return "square.and.pencil"
        case .tools: return "paintpalette"
        case .settings: return "gearshape"
        }
    }
}

enum PasteEntry: Identifiable {
    case clip(ClipItem)
    case capture(CaptureItem)

    var id: UUID {
        switch self {
        case .clip(let clip): return clip.id
        case .capture(let item): return item.id
        }
    }

    var title: String {
        switch self {
        case .clip(let clip): return clip.title
        case .capture(let item): return item.title
        }
    }

    var date: Date {
        switch self {
        case .clip(let clip): return clip.createdAt
        case .capture(let item): return item.createdAt
        }
    }

    var kind: ClipKind {
        switch self {
        case .clip(let clip): return clip.kind
        case .capture: return .image
        }
    }

    var pinned: Bool {
        if case .clip(let clip) = self { return clip.pinned }
        return false
    }

    var label: String {
        if case .capture = self { return L("撮影") }
        return kind.title
    }

    var symbol: String {
        if case .capture = self { return "viewfinder" }
        switch kind {
        case .text: return "text.alignleft"
        case .color: return "paintpalette"
        case .url: return "link"
        case .image: return "photo"
        case .files: return "doc.on.doc"
        }
    }

    @MainActor static func results(clips: [ClipItem], library: LibraryStore, index: LibraryTextIndex,
                                   query: String, kind: ClipKind?, includeCaptures: Bool,
                                   temporary: Bool, length: PasteLengthFilter = PasteLengthFilter()) -> [PasteEntry] {
        var rows = clips.filter {
            (kind == nil || $0.kind == kind) && length.includes($0) && $0.matches(query)
        }.map(PasteEntry.clip)
        if includeCaptures && !temporary && !length.isActive && (kind == nil || kind == .image) {
            rows += library.items.filter {
                $0.availableToPastePanel &&
                (query.isEmpty || $0.title.localizedStandardContains(query) || index.contains(query, in: $0))
            }.map(PasteEntry.capture)
        }
        return rows.sorted { $0.pinned != $1.pinned ? $0.pinned : $0.date > $1.date }
    }

    // Resolve the current catalog generation again at the moment of use. Only
    // a flat PNG may leave the library, never its project or original pixels.
    func resolve(in library: LibraryStore) throws -> ClipItem {
        switch self {
        case .clip(let clip): return clip
        case .capture(let item):
            guard item.availableToPastePanel,
                  let current = library.items.first(where: { $0.id == item.id && $0.filename == item.filename }),
                  current.availableToPastePanel,
                  URL(fileURLWithPath: item.filename).lastPathComponent == item.filename,
                  item.filename.hasSuffix(".png") else { throw LibraryError.missingFile }
            let url = library.url(for: current)
            let metadata = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard metadata.isRegularFile == true, metadata.isSymbolicLink == false,
                  let size = metadata.fileSize, size <= 128 * 1024 * 1024 else { throw LibraryError.invalidImage }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  CGImageSourceGetType(source) as String? == "public.png" else { throw LibraryError.invalidImage }
            return ClipItem(kind: .image, imageData: data)
        }
    }
}

struct PasteSelection: Equatable {
    var cursor: UUID?
    private(set) var order: [UUID] = []
    private var anchor: UUID?
    private var beforeRange: [UUID] = []

    init(cursor: UUID? = nil) { self.cursor = cursor }

    mutating func reconcile(_ ids: [UUID], available: Set<UUID>? = nil) {
        let available = available ?? Set(ids)
        order.removeAll { !available.contains($0) }
        beforeRange.removeAll { !available.contains($0) }
        if cursor.map(ids.contains) != true { focus(ids.first) }
        if let anchor, !ids.contains(anchor) { endRange() }
    }

    private mutating func endRange() {
        anchor = nil
        beforeRange = []
    }

    mutating func focus(_ id: UUID?) {
        endRange()
        cursor = id
    }

    mutating func toggle(_ id: UUID) {
        focus(id)
        if let i = order.firstIndex(of: id) { order.remove(at: i) }
        else { order.append(id) }
    }

    mutating func move(_ id: UUID, by offset: Int) {
        guard let index = order.firstIndex(of: id), order.indices.contains(index + offset) else { return }
        move(id, to: order[index + offset])
    }

    mutating func move(_ id: UUID, to destination: UUID) {
        guard let start = order.firstIndex(of: id), let end = order.firstIndex(of: destination),
              start != end else { return }
        endRange()
        order.remove(at: start)
        order.insert(id, at: end)
    }

    mutating func extend(to id: UUID, ids: [UUID]) {
        guard let end = ids.firstIndex(of: id) else { return }
        if anchor == nil {
            anchor = cursor ?? ids.first
            beforeRange = order
        }
        guard let anchor, let start = ids.firstIndex(of: anchor) else { focus(id); return }
        var existing = Set(beforeRange)
        order = beforeRange
        for i in stride(from: start, through: end, by: start <= end ? 1 : -1) {
            if existing.insert(ids[i]).inserted { order.append(ids[i]) }
        }
        cursor = id
    }

    mutating func step(_ offset: Int, ids: [UUID], extending: Bool) {
        guard !ids.isEmpty else { return }
        let start = cursor.flatMap(ids.firstIndex) ?? 0
        let end = min(ids.count - 1, max(0, start + offset))
        if extending { extend(to: ids[end], ids: ids) }
        else { focus(ids[end]) }
    }

    func entries(in rows: [PasteEntry]) -> [PasteEntry] {
        if order.isEmpty {
            if let cursor { return rows.first { $0.id == cursor }.map { [$0] } ?? [] }
            return Array(rows.prefix(1))
        }
        let byID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let selected = order.compactMap { byID[$0] }
        return selected.count == order.count ? selected : []
    }
}

enum PasteSeparator: String, CaseIterable {
    case line = "改行", space = "スペース", blank = "空行", none = "なし", custom = "指定"

    var title: String { L(rawValue) }

    func value(_ custom: String) -> String {
        switch self {
        case .line: return "\n"
        case .space: return " "
        case .blank: return "\n\n"
        case .none: return ""
        case .custom: return custom
        }
    }
}

enum PasteFailure: LocalizedError {
    case mixed, empty, invalid, failed, tooLarge
    var errorDescription: String? {
        switch self {
        case .mixed: return L("文字と画像とファイルは別々に選んでください。")
        case .empty: return L("コピーする内容がありません。")
        case .invalid: return L("選んだ項目を読み込めません。選択し直してください。")
        case .failed: return L("コピーできませんでした。もう一度お試しください。")
        case .tooLarge: return L("合計128 MB以内、100件以内で選択してください。")
        }
    }
}

enum PasteBatch {
    case text(String), images([Data]), files([URL])

    init(_ items: [ClipItem], separator: String, trim: Bool) throws {
        guard !items.isEmpty else { throw PasteFailure.empty }
        guard items.count <= 100, items.reduce(0, { $0 + $1.storageSize }) <= 128 * 1024 * 1024 else {
            throw PasteFailure.tooLarge
        }
        if items.allSatisfy({ $0.kind == .image }) {
            let data = items.compactMap(\.imageData)
            guard data.count == items.count, data.allSatisfy({ !$0.isEmpty }) else { throw PasteFailure.invalid }
            self = .images(data)
        } else if items.allSatisfy({ $0.kind == .files }) {
            let files = items.flatMap(\.files)
            guard files.count <= 100 else { throw PasteFailure.tooLarge }
            guard !items.contains(where: { $0.files.isEmpty }),
                  files.allSatisfy({ $0.isFileURL && FileManager.default.fileExists(atPath: $0.path) })
            else { throw PasteFailure.invalid }
            self = .files(files)
        } else {
            guard items.allSatisfy({ $0.kind != .files && $0.kind != .image }) else { throw PasteFailure.mixed }
            let budget = 128 * 1024 * 1024 - items.reduce(0) { $0 + $1.text.utf8.count }
            if items.count > 1 && separator.utf8.count > budget / (items.count - 1) { throw PasteFailure.tooLarge }
            let text = items.map {
                trim ? $0.text.trimmingCharacters(in: .whitespacesAndNewlines) : $0.text
            }.joined(separator: separator)
            guard !text.isEmpty else { throw PasteFailure.empty }
            self = .text(text)
        }
    }

    @MainActor func write(to board: NSPasteboard, temporary: Bool = false) throws {
        let objects: [NSPasteboardItem]
        switch self {
        case .text(let string):
            let item = NSPasteboardItem()
            guard item.setString(string, forType: .string) else { throw PasteFailure.failed }
            objects = [item]
        case .files(let urls):
            objects = try urls.map {
                let item = NSPasteboardItem()
                guard item.setString($0.absoluteString, forType: .fileURL) else { throw PasteFailure.failed }
                return item
            }
        case .images(let data):
            objects = try data.map { png -> NSPasteboardItem in
                let item = NSPasteboardItem()
                guard item.setData(png, forType: .png) else { throw PasteFailure.failed }
                return item
            }
        }
        if temporary {
            for object in objects {
                guard object.setData(Data(), forType: .init("org.nspasteboard.TransientType")) else {
                    throw PasteFailure.failed
                }
            }
            board.prepareForNewContents(with: .currentHostOnly)
        } else { board.clearContents() }
        guard board.writeObjects(objects) else { throw PasteFailure.failed }
    }
}
