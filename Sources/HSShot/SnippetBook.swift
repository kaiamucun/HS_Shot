import AppKit
import ImageIO

enum SnippetError: LocalizedError {
    case invalid, invalidImage, unavailable, noText, tooLarge, conflict, downloading, duplicateFolder
    case staleClipboard, staleTemplate, missingFolder, invalidFile(String), syncSettingsChanged
    var errorDescription: String? {
        switch self {
        case .invalid: return L("名前・本文・画像、またはスニペットの形式を確認してください。")
        case .invalidImage: return L("画像を読み込めません。静止画は16 MB・2,500万画素までです。")
        case .unavailable: return L("スニペットを開けませんでした。既存のデータは変更していません。")
        case .noText: return L("直前のコピーから利用できるテキストがありません。")
        case .tooLarge: return L("容量の上限を超えました。本文・画像・項目数を減らしてください。")
        case .conflict: return L("同期データに競合があります。ファイルを確認してください。")
        case .downloading: return L("iCloudからのダウンロード後にもう一度同期します。")
        case .duplicateFolder: return L("同じ名前のフォルダがあります。別の名前を指定してください。")
        case .staleClipboard: return L("確認中にコピー内容が変わりました。「戻る」からもう一度確認してください。")
        case .staleTemplate: return L("スニペットが変更または削除されました。一度閉じて選び直してください。")
        case .missingFolder: return L("同期先が見つからないか、別のフォルダに変わっています。「管理」から同期先を選び直してください。")
        case let .invalidFile(name): return L("「%@」を開けません。WacoのJSONファイルか確認してください。", name)
        case .syncSettingsChanged: return L("別の画面で同期設定が変わりました。保存先を確認してからやり直してください。")
        }
    }
}

struct Snippet: Identifiable, Codable, Equatable {
    enum Kind: String, Codable {
        case text, prompt, image, folder

        var label: String {
            switch self {
            case .text: return L("定型文")
            case .prompt: return L("プロンプト")
            case .image: return L("画像")
            case .folder: return L("フォルダ")
            }
        }

        var icon: String {
            switch self {
            case .text: return "text.alignleft"
            case .prompt: return "text.bubble"
            case .image: return "photo"
            case .folder: return "folder"
            }
        }
    }

    var id = UUID()
    var kind: Kind
    var title: String
    var body = ""
    var folder = ""
    var imageData: Data?

    func validated() throws {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              title.count <= 120, folder.count <= 120, body.count <= 20_000 else { throw SnippetError.invalid }
        switch kind {
        case .text, .prompt:
            guard imageData == nil, !body.isEmpty else { throw SnippetError.invalid }
        case .folder:
            guard imageData == nil, body.isEmpty, folder.isEmpty else { throw SnippetError.invalid }
        case .image:
            guard body.isEmpty, let imageData else { throw SnippetError.invalid }
            _ = try Self.image(imageData, requirePNG: true)
        }
    }

    private static func image(_ data: Data, requirePNG: Bool) throws -> CGImage {
        guard data.count <= 16 * 1_024 * 1_024,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) == 1,
              !requirePNG || CGImageSourceGetType(source) as String? == "public.png",
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, (1...32_768).contains(width),
              let height = properties[kCGImagePropertyPixelHeight] as? Int, (1...32_768).contains(height),
              width * height <= 25_000_000 else { throw SnippetError.invalidImage }
        if requirePNG {
            // Avoid rasterizing every existing image on each background sync.
            guard let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary),
                  CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { throw SnippetError.invalidImage }
            return image
        }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: max(width, height)] as CFDictionary
        guard let pixels = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { throw SnippetError.invalidImage }
        return pixels
    }

    static func png(from url: URL) throws -> Data {
        let pixels = try image(SnippetBook.readFile(url, limit: 16 * 1_024 * 1_024), requirePNG: false)
        guard let data = NSBitmapImageRep(cgImage: pixels).representation(using: .png, properties: [:]) else {
            throw SnippetError.invalidImage
        }
        return data
    }
}

/// Revisions are immutable. Editing retires the previous UUID and inserts a
/// new one. Two concurrent edits survive as two entries, and older replicas
/// cannot restore a deleted revision. Tombstones contain only UUIDs.
struct SnippetBook: Codable, Equatable {
    var version = 1
    private(set) var entries: [Snippet] = []
    private(set) var retired = Set<UUID>()
    static let sizeLimit = 64 * 1_024 * 1_024

    var folders: [String] {
        Set(entries.map { $0.kind == .folder ? $0.title : $0.folder }).filter { !$0.isEmpty }.sorted()
    }

    func filtered(query: String, folder: String?) -> [Snippet] {
        entries.filter { item in
            item.kind != .folder && (folder == nil || item.folder == folder)
                && (query.isEmpty || [item.title, item.body, item.folder, item.kind.label].contains {
                    $0.localizedStandardContains(query)
                })
        }
    }

    mutating func remove(_ id: UUID) {
        if let index = entries.firstIndex(where: { $0.id == id }) {
            entries.remove(at: index)
            retired.insert(id)
        }
    }

    @discardableResult
    mutating func save(_ snippet: Snippet) throws -> UUID {
        try snippet.validated()
        var revised = snippet
        remove(snippet.id)
        if retired.contains(snippet.id) { revised.id = UUID() }
        entries.insert(revised, at: 0)
        return revised.id
    }

    /// Removing the folder only unfiles the snippets inside.
    mutating func changeFolder(_ old: String?, to name: String) throws {
        guard old != name else { return }
        guard !folders.contains(name) else { throw SnippetError.duplicateFolder }
        if let old {
            guard folders.contains(old) else { throw SnippetError.staleTemplate }
            for item in entries {
                if item.kind == .folder, item.title == old { remove(item.id) }
                if item.folder == old, item.kind != .folder {
                    var revised = item
                    revised.folder = name
                    try save(revised)
                }
            }
        }
        if !name.isEmpty, !entries.contains(where: { $0.kind == .folder && $0.title == name }) {
            try save(Snippet(kind: .folder, title: name))
        }
    }

    mutating func merge(_ other: Self, importing: Bool = false) throws {
        let removed = importing ? retired : retired.union(other.retired)
        let retained = entries.filter { !removed.contains($0.id) }
        var seen = Dictionary(uniqueKeysWithValues: retained.map { ($0.id, $0) })
        var additions = [Snippet]()
        for var incoming in other.entries {
            if seen[incoming.id] == incoming { continue }
            if seen[incoming.id] != nil || removed.contains(incoming.id) {
                if !importing {
                    if removed.contains(incoming.id) { continue }
                    throw SnippetError.conflict
                }
                // Repeated imports of an old backup must not duplicate an
                // already restored entry just because it has a fresh UUID.
                if seen.values.contains(where: { existing in
                    var copy = existing
                    copy.id = incoming.id
                    return copy == incoming
                }) { continue }
                incoming.id = UUID()
            }
            seen[incoming.id] = incoming
            additions.append(incoming)
        }
        guard seen.count <= 5_000, seen.values.reduce(0, { $0 + ($1.imageData?.count ?? 0) + $1.body.utf8.count }) <= Self.sizeLimit
        else { throw SnippetError.tooLarge }
        retired = removed
        entries = additions + retained
    }

    func encoded(exporting: Bool = false) throws -> Data {
        var book = self
        if exporting { book.retired.removeAll() }
        let data = try JSONEncoder().encode(book)
        guard data.count <= Self.sizeLimit, entries.count <= 5_000 else { throw SnippetError.tooLarge }
        return data
    }

    func validate() throws {
        guard version == 1, entries.count <= 5_000, Set(entries.map(\.id)).count == entries.count,
              entries.allSatisfy({ !retired.contains($0.id) }) else { throw SnippetError.invalid }
        try entries.forEach { try $0.validated() }
    }

    static func readFile(_ url: URL, limit: Int = sizeLimit) throws -> Data {
        // Resource values cached on a previously opened URL may still
        // describe the file before an atomic replacement.
        guard url.isFileURL else { throw SnippetError.invalidFile(url.lastPathComponent) }
        let info = try FileManager.default.attributesOfItem(atPath: url.path)
        guard info[.type] as? FileAttributeType == .typeRegular else { throw SnippetError.invalidFile(url.lastPathComponent) }
        guard let bytes = info[.size] as? Int, bytes <= limit else { throw SnippetError.tooLarge }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: bytes + 1) ?? Data()
        guard data.count == bytes else { throw SnippetError.conflict }
        return data
    }

    static func read(_ url: URL) throws -> Self {
        do {
            let content = try JSONDecoder().decode(Self.self, from: readFile(url))
            try content.validate()
            return content
        } catch is DecodingError {
            throw SnippetError.invalidFile(url.lastPathComponent)
        } catch SnippetError.invalid {
            throw SnippetError.invalidFile(url.lastPathComponent)
        }
    }
}
