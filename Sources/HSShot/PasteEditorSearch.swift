import AppKit
import SwiftUI

/// In-memory search. Do not publish terms, even temporarily, to the system find pasteboard.
@MainActor final class PasteEditorSearch: ObservableObject {
    weak var editor: NSTextView?
    @Published var term = ""
    @Published var replacement = ""
    @Published private(set) var result: PastePreviewMatches?
    @Published private(set) var position = 0
    private var marked: NSRange?

    var hasMatch: Bool {
        guard let result, result.query == term, let editor,
              result.text.utf16.elementsEqual(editor.string.utf16) else { return false }
        return result.ranges.indices.contains(position)
    }

    func apply(_ matches: PastePreviewMatches) {
        guard matches.query == term, let editor, matches.text.utf16.elementsEqual(editor.string.utf16) else { return }
        let start = result?.query == term ? editor.selectedRange().location : 0
        result = matches
        position = matches.ranges.firstIndex { $0.location >= start } ?? 0
        showMatch()
    }

    func advance(_ offset: Int) {
        guard hasMatch, let count = result?.ranges.count else { return }
        position = (position + offset + count) % count
        showMatch()
    }

    func clear() {
        clearMark()
        result = nil
        term = ""
        replacement = ""
        position = 0
    }

    private func clearMark() {
        if let editor, marked != nil {
            let end = (editor.string as NSString).length
            if end > 0 {
                // An input before the match may have shifted the marked range.
                editor.layoutManager?.removeTemporaryAttribute(.backgroundColor,
                    forCharacterRange: NSRange(location: 0, length: end))
            }
        }
        marked = nil
    }

    private func showMatch() {
        clearMark()
        guard hasMatch, let editor, let range = result?.ranges[position], !editor.hasMarkedText() else { return }
        editor.setSelectedRange(range)
        editor.scrollRangeToVisible(range)
        editor.layoutManager?.addTemporaryAttribute(.backgroundColor, value: NSColor.systemYellow.withAlphaComponent(0.5),
                                                    forCharacterRange: range)
        marked = range
    }

    func replace(all: Bool) throws {
        guard hasMatch, let result, let editor, editor.isEditable, !editor.hasMarkedText() else { return }
        let ranges = all ? result.ranges : [result.ranges[position]]
        let source = result.text as NSString
        // Limit expansion before constructing any output. Never silently replace
        // the first N hits of a longer document when the user chose "all".
        guard !(all && result.truncated), replacement.utf8.count <= 4_194_304 / ranges.count else {
            throw PasteEditorSearchError.limit
        }
        let range: NSRange
        let replacementText: String
        if all {
            range = NSRange(location: 0, length: source.length)
            var start = 0
            var output = ""
            for hit in ranges {
                output += source.substring(with: NSRange(location: start, length: hit.location - start))
                output += replacement
                start = NSMaxRange(hit)
            }
            output += source.substring(from: start)
            guard output.utf8.count <= 4_194_304 else { throw PasteEditorSearchError.limit }
            replacementText = output
        } else {
            range = ranges[0]
            replacementText = replacement
        }
        clearMark()
        editor.breakUndoCoalescing()
        editor.insertText(replacementText, replacementRange: range)
        editor.breakUndoCoalescing()
        if editor.string.utf16.elementsEqual(result.text.utf16) { advance(1) }
    }
}

enum PasteEditorSearchError: LocalizedError {
    case limit
    var errorDescription: String? { L("一括置換は5,000か所・4 MBまでです。検索語を絞り込んでください。") }
}

struct PasteFindBar: View {
    @ObservedObject var search: PasteEditorSearch
    @ObservedObject var controller: PastePanelController
    @FocusState private var focused: Bool
    private struct Request: Equatable {
        let term: String
        let text: String
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.term == rhs.term && lhs.text.utf16.elementsEqual(rhs.text.utf16)
        }
    }

    var body: some View {
        let request = Request(term: search.term, text: controller.text)
        HStack(spacing: 7) {
            TextField(L("文中を検索"), text: $search.term).focused($focused)
                .onSubmit { search.advance(1) }
            if let result = search.result, result.query == request.term, result.text == request.text, !request.term.isEmpty {
                Text(result.ranges.isEmpty ? L("0件") : "\(search.position + 1)/\(result.ranges.count)\(result.truncated ? "+" : "")")
                    .font(.caption.monospacedDigit()).fixedSize()
            }
            Button { search.advance(-1) } label: { Image(systemName: "chevron.up") }
                .keyboardShortcut("g", modifiers: [.shift, .command]).help(L("前の一致 ⇧⌘G")).disabled(!search.hasMatch)
            Button { search.advance(1) } label: { Image(systemName: "chevron.down") }
                .keyboardShortcut("g").help(L("次の一致 ⌘G")).disabled(!search.hasMatch)
            TextField(L("置換後の文字"), text: $search.replacement)
            Button(L("置換")) { replace(all: false) }.disabled(!search.hasMatch)
            Button(L("すべて置換")) { replace(all: true) }.disabled(!search.hasMatch)
            Button { controller.findInEditor = false } label: { Image(systemName: "xmark.circle.fill") }
                .help(L("検索を閉じる")).buttonStyle(.plain)
        }
        .onAppear { focused = true }
        .onDisappear { search.clear() }
        .task(id: request) {
            if !request.term.isEmpty {
                do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
            }
            let matches = await Task.detached(priority: .userInitiated) {
                PastePreviewMatches(text: request.text, query: request.term, limit: 5_000)
            }.value
            if !Task.isCancelled { search.apply(matches) }
        }
    }

    private func replace(all: Bool) {
        do { try search.replace(all: all) }
        catch { controller.notice = { error.localizedDescription } }
    }
}
