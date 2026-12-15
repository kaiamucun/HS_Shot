import Foundation

enum ClipKind: String, CaseIterable, Codable {
    case text, url, color, image, files

    var title: String {
        switch self {
        case .text: return L("テキスト")
        case .url: return "URL"
        case .color: return L("色")
        case .image: return L("画像")
        case .files: return L("ファイル")
        }
    }
}

struct ClipItem: Identifiable, Codable, Equatable {
    // Moving either slider rechecks the entire history. Count graphemes once
    // per text change while preserving the archive's plain String field.
    @propertyWrapper struct CountedText: Codable, Equatable {
        var wrappedValue: String {
            didSet { count = wrappedValue.count }
        }
        private(set) var count: Int

        init(wrappedValue: String) {
            self.wrappedValue = wrappedValue
            count = wrappedValue.count
        }

        init(from decoder: Decoder) throws {
            self.init(wrappedValue: try String(from: decoder))
        }

        func encode(to encoder: Encoder) throws {
            try wrappedValue.encode(to: encoder)
        }
    }

    let id: UUID
    var kind: ClipKind
    @CountedText var text: String
    var textCount: Int { _text.count }
    var imageData: Data?
    var files: [URL]
    var createdAt: Date
    var pinned = false
    var temporary = false
    var ocr = ""
    var indexed = false

    init(kind: ClipKind, text: String = "", imageData: Data? = nil, files: [URL] = []) {
        id = UUID()
        self.kind = kind
        self.text = text
        self.imageData = imageData
        self.files = files
        createdAt = Date()
    }

    var title: String {
        if kind == .files, let name = files.first?.lastPathComponent {
            return files.count > 1 ? L("%@ ほか%@件", name, String(files.count - 1)) : name
        }
        let preview = (kind == .image ? ocr : text).prefix(96).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return preview.isEmpty ? kind.title : preview
    }

    static func classify(_ text: String) -> ClipKind {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.utf8.count <= 128, MediaColor(trimmed) != nil { return .color }
        if trimmed.utf8.count <= 8192, trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
           let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
           ["http", "https", "ftp"].contains(scheme), url.host?.isEmpty == false {
            return .url
        }
        return .text
    }

    func matches(_ query: String) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty || text.localizedStandardContains(term) || ocr.localizedStandardContains(term)
            || files.contains { $0.path.localizedStandardContains(term) }
    }

    var storageSize: Int {
        (imageData?.count ?? 0) + text.utf8.count + ocr.utf8.count + files.reduce(0) { $0 + $1.absoluteString.utf8.count }
    }

    func hasSameContent(as other: ClipItem) -> Bool {
        kind == other.kind && text == other.text && files == other.files && imageData == other.imageData
    }
}
