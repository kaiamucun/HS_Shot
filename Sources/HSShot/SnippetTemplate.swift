import Foundation

/// Only tokens present in the saved template are expanded. Pasted text and
/// field values are always literal, even when they contain another token.
struct SnippetTemplate {
    struct Field: Identifiable, Equatable {
        let name: String
        let initial: String
        var id: String { name }
    }

    private enum Part {
        case literal(String), clipboard, field(Field)
        case date(String, Calendar.Component, Int)
    }

    private static let token = try! NSRegularExpression(pattern: #"(\\)?\{\{([^{}\r\n]{1,300})\}\}"#)
    private static let attribute = try! NSRegularExpression(pattern: #"\s+(\w+)="([^"]*)""#)
    private var parts: [Part] = []
    private(set) var fields: [Field] = []
    private(set) var usesClipboard = false

    init(_ text: String) {
        let source = text as NSString
        var cursor = 0
        var names = Set<String>()
        for match in Self.token.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            if cursor < match.range.location {
                parts.append(.literal(source.substring(with: NSRange(location: cursor, length: match.range.location - cursor))))
            }
            cursor = NSMaxRange(match.range)
            let token = source.substring(with: match.range)
            if match.range(at: 1).location != NSNotFound {
                parts.append(.literal(String(token.dropFirst())))
                continue
            }
            let part = Self.parse(source.substring(with: match.range(at: 2))) ?? .literal(token)
            switch part {
            case .clipboard: usesClipboard = true
            case let .field(field) where names.insert(field.name).inserted: fields.append(field)
            default: break
            }
            parts.append(part)
        }
        if cursor < source.length { parts.append(.literal(source.substring(from: cursor))) }
    }

    private static func parse(_ value: String) -> Part? {
        let token = value.trimmingCharacters(in: .whitespaces)
        let key = token.prefix { !$0.isWhitespace }
        let suffix = String(token.dropFirst(key.count)) as NSString
        var options = [String: String]()
        var cursor = 0
        for match in attribute.matches(in: suffix as String, range: NSRange(location: 0, length: suffix.length)) {
            guard match.range.location == cursor else { return nil }
            options[suffix.substring(with: match.range(at: 1))] = suffix.substring(with: match.range(at: 2))
            cursor = NSMaxRange(match.range)
        }
        guard cursor == suffix.length else { return nil }
        switch key {
        case "clipboard": return .clipboard
        case "input":
            guard let name = options["name"], !name.isEmpty else { return nil }
            return .field(Field(name: name, initial: options["default"] ?? ""))
        case "date", "time", "datetime":
            let format = options["format"] ?? (key == "date" ? "yyyy-MM-dd" : key == "time" ? "HH:mm" : "yyyy-MM-dd HH:mm")
            guard !format.isEmpty, format.count <= 80 else { return nil }
            let offset = options["offset"] ?? "0d"
            let units: [Character: Calendar.Component] = ["d": .day, "w": .weekOfYear, "M": .month, "y": .year]
            guard let unit = offset.last.flatMap({ units[$0] }),
                  let amount = Int(offset.dropLast()), (-1_000...1_000).contains(amount) else { return nil }
            return .date(format, unit, amount)
        default: return nil
        }
    }

    func render(at now: Date = Date(), calendar: Calendar = .current, clipboard: String? = nil,
                values: [String: String] = [:]) throws -> String {
        let defaults = Dictionary(uniqueKeysWithValues: fields.map { ($0.name, $0.initial) })
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        var output = ""
        for part in parts {
            let value: String
            switch part {
            case let .literal(text): value = text
            case .clipboard:
                guard let clipboard, !clipboard.isEmpty else { throw SnippetError.noText }
                value = clipboard
            case let .field(field): value = values[field.name] ?? defaults[field.name] ?? ""
            case let .date(format, unit, amount):
                formatter.dateFormat = format
                value = formatter.string(from: calendar.date(byAdding: unit, value: amount, to: now) ?? now)
            }
            guard output.utf8.count + value.utf8.count <= 4_194_304 else { throw SnippetError.tooLarge }
            output += value
        }
        return output
    }
}

/// A confirmation is valid only for the template and clipboard the user saw.
/// No pasteboard access at all for input-only snippets.
struct SnippetPreview {
    let snippetID: UUID
    var text: String
    private let source: String?
    private let revision: Int?

    init(snippetID: UUID, template: SnippetTemplate, values: [String: String], previous: () -> ClipItem?,
         clipboardRevision: (() -> Int)?) throws {
        self.snippetID = snippetID
        revision = template.usesClipboard ? clipboardRevision?() : nil
        source = template.usesClipboard ? Self.textSource(previous()) : nil
        if template.usesClipboard, revision != clipboardRevision?() { throw SnippetError.staleClipboard }
        text = try template.render(clipboard: source, values: values)
    }

    func confirmedItem(in book: SnippetBook, previous: () -> ClipItem?, clipboardRevision: (() -> Int)?) throws -> ClipItem {
        guard book.entries.contains(where: { $0.id == snippetID }) else { throw SnippetError.staleTemplate }
        guard !text.isEmpty, text.utf8.count <= 4_194_304 else { throw SnippetError.tooLarge }
        if let source {
            guard revision == clipboardRevision?(), let current = Self.textSource(previous()),
                  current.utf8.elementsEqual(source.utf8), revision == clipboardRevision?() else {
                throw SnippetError.staleClipboard
            }
        }
        return ClipItem(kind: .text, text: text)
    }

    private static func textSource(_ item: ClipItem?) -> String? {
        guard let item, [.text, .color, .url].contains(item.kind) else { return nil }
        return item.text
    }
}
