import AppKit
import SwiftUI

/// NSTextView and NSString agree on UTF-16 offsets. Keep the actual source ranges
/// because width- and accent-insensitive matches can differ in length from the query.
struct PastePreviewMatches: Sendable {
    let text: String
    let query: String
    let ranges: [NSRange]
    let truncated: Bool

    init(text: String, query: String, limit: Int = 500) {
        self.text = text
        self.query = query
        let source = text as NSString
        var matches: [NSRange] = []
        var start = 0
        var more = false
        while !query.isEmpty, start < source.length {
            let next = source.range(of: query, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                                    range: NSRange(location: start, length: source.length - start), locale: .current)
            guard next.location != NSNotFound, next.length > 0 else { break }
            guard matches.count < limit else { more = true; break }
            matches.append(next)
            start = NSMaxRange(next)
        }
        ranges = matches
        truncated = more
    }

    /// Keep text layout bounded even if the only hit is near the end of a long copy.
    func page(at index: Int, maximum: Int = 16_384) -> Page {
        let source = text as NSString
        let length = min(source.length, max(1, maximum))
        let location = ranges.indices.contains(index) ? ranges[index].location : 0
        var start = min(source.length - length, max(0, location - length / 4))
        var end = start + length
        if start > 0 {
            let first = source.rangeOfComposedCharacterSequence(at: start)
            if first.location < start { start = NSMaxRange(first) }
        }
        if end < source.length { end = source.rangeOfComposedCharacterSequence(at: end).location }
        let window = NSRange(location: start, length: max(0, end - start))
        var highlights: [NSRange] = []
        var current: NSRange?
        for (offset, range) in ranges.enumerated() {
            let visible = NSIntersectionRange(range, window)
            guard visible.length > 0 else { continue }
            let local = NSRange(location: visible.location - start, length: visible.length)
            highlights.append(local)
            if offset == index { current = local }
        }
        return Page(text: source.substring(with: window), ranges: highlights, current: current,
                    partial: source.length > window.length)
    }

    struct Page: Equatable {
        let text: String
        let ranges: [NSRange]
        let current: NSRange?
        let partial: Bool
    }
}

extension PasteEntry {
    func previewText(query: String, renderedText: (CaptureItem) -> String?) -> String {
        switch self {
        case .clip(let item):
            switch item.kind {
            case .files: return item.files.map(\.path).joined(separator: "\n")
            case .image: return item.ocr
            default: return item.text
            }
        case .capture(let item):
            guard item.availableToPastePanel else { return "" }
            let ocr = renderedText(item) ?? ""
            if !query.isEmpty, item.title.localizedStandardContains(query) {
                return ocr.isEmpty ? item.title : item.title + "\n\n" + ocr
            }
            return ocr
        }
    }
}

struct PastePreview: View {
    let row: PasteEntry
    @ObservedObject var library: LibraryStore
    @ObservedObject var controller: PastePanelController
    @ObservedObject private var index: LibraryTextIndex
    @State private var matches: PastePreviewMatches?
    @State private var position = 0
    @State private var layout: Layout = .both

    private enum Layout { case image, both, text }
    private struct Request: Equatable {
        let source: String
        let term: String
    }

    @MainActor init(row: PasteEntry, library: LibraryStore, controller: PastePanelController) {
        self.row = row
        self.library = library
        self.controller = controller
        self.index = controller.model.textIndex
    }

    private var request: Request {
        let term = controller.query.trimmingCharacters(in: .whitespacesAndNewlines)
        return Request(source: row.previewText(query: term, renderedText: index.renderedText(for:)), term: term)
    }

    var body: some View {
        let target = request
        let ready = target.term.isEmpty ? PastePreviewMatches(text: target.source, query: "") :
            matches.flatMap { $0.query == target.term && $0.text == target.source ? $0 : nil }
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Label(row.label, systemImage: row.symbol).font(.caption.bold()).foregroundStyle(ShotTheme.accent)
                if case .clip(let item) = row, item.kind == .color, let color = MediaColor(item.text) {
                    Circle().fill(Color(nsColor: color.nsColor)).frame(width: 16, height: 16)
                        .overlay(Circle().stroke(ShotTheme.border))
                }
                if row.kind == .image, !target.source.isEmpty {
                    Picker(L("プレビュー"), selection: $layout) {
                        Text(L("画像")).tag(Layout.image)
                        Text(L("両方")).tag(Layout.both)
                        Text(L("文字")).tag(Layout.text)
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 145).controlSize(.small)
                }
                Spacer(minLength: 0)
                if let ready, !ready.ranges.isEmpty { navigation(ready) }
            }
            if case .clip(let item) = row, item.kind == .url, let link = PasteLink(item.text) {
                PasteLinkPreview(link: link, item: item, controller: controller, store: controller.store)
            }
            HStack(spacing: 12) {
                if row.kind == .image && (layout != .text || target.source.isEmpty) {
                    PasteThumbnail(row: row, library: library)
                        .id(row.previewGeneration)
                }
                if !target.source.isEmpty && (row.kind != .image || layout != .image) {
                    if let ready {
                        PreviewExcerpt(page: ready.page(at: position)) { selection, action in
                            let visible = controller.rows
                            guard request == target, controller.tab == .history,
                                  (controller.selection.cursor ?? visible.first?.id) == row.id,
                                  controller.selection.order.isEmpty,
                                  let live = visible.first(where: { $0.id == row.id }),
                                  live.previewGeneration == row.previewGeneration,
                                  live.previewText(query: target.term, renderedText: index.renderedText(for:)) == target.source
                            else { return }
                            if action == .edit { controller.beginText(selection, title: L("選択したテキスト")) }
                            else { controller.send([ClipItem(kind: .text, text: selection)], paste: action == .paste) }
                        }
                        .id(position)
                    } else {
                        ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(14)
        .task(id: target) {
            guard !Task.isCancelled else { return }
            if target.term.isEmpty {
                matches = nil
                position = 0
                return
            }
            let result = await Task.detached(priority: .userInitiated) {
                PastePreviewMatches(text: target.source, query: target.term)
            }.value
            guard !Task.isCancelled else { return }
            if !result.ranges.isEmpty && layout == .image { layout = .both }
            position = 0
            matches = result
        }
    }

    private func navigation(_ result: PastePreviewMatches) -> some View {
        HStack(spacing: 6) {
            Text("\(position + 1) / \(result.ranges.count)\(result.truncated ? "+" : "")")
                .font(.caption.monospacedDigit()).foregroundStyle(ShotTheme.muted)
                .help(result.truncated ? L("先頭の500件まで移動できます") : L("検索結果の位置"))
            Button { move(-1, count: result.ranges.count) } label: {
                Image(systemName: "chevron.up").accessibilityLabel(L("前の一致"))
            }.keyboardShortcut(.upArrow, modifiers: .option).help(L("前の一致 ⌥↑"))
            Button { move(1, count: result.ranges.count) } label: {
                Image(systemName: "chevron.down").accessibilityLabel(L("次の一致"))
            }.keyboardShortcut(.downArrow, modifiers: .option).help(L("次の一致 ⌥↓"))
        }
        .controlSize(.small)
    }

    private func move(_ delta: Int, count: Int) {
        if layout == .image { layout = .both }
        position = (position + delta + count) % count
    }
}

private extension PasteEntry {
    var previewGeneration: String {
        if case .capture(let capture) = self { return capture.filename }
        return id.uuidString
    }
}

private struct PasteThumbnail: View {
    let row: PasteEntry
    let library: LibraryStore
    @State private var preview: CGImage?
    @State private var failure: Error?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(ShotTheme.background)
            if let preview {
                Image(decorative: preview, scale: 1).resizable().scaledToFit().padding(5)
                    .accessibilityLabel(L("画像のプレビュー"))
            } else if let failure {
                Text(failure.localizedDescription).font(.caption).padding(8)
            } else { ProgressView().controlSize(.small) }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            do {
                guard let bytes = try row.resolve(in: library).imageData else { throw LibraryError.invalidImage }
                let bitmap = try await Task.detached(priority: .userInitiated) {
                    try MediaImage(bytes).thumbnail(maximum: 1536)
                }.value
                guard !Task.isCancelled else { return }
                if case .capture(let capture) = row {
                    guard library.items.contains(where: {
                        $0.id == capture.id && $0.filename == capture.filename && $0.availableToPastePanel
                    }) else { throw LibraryError.missingFile }
                }
                preview = bitmap
            } catch { if !Task.isCancelled { failure = error } }
        }
    }
}

private enum ExcerptAction { case copy, paste, edit }

private struct PreviewExcerpt: View {
    let page: PastePreviewMatches.Page
    let use: (String, ExcerptAction) -> Void
    @State private var selection = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ExcerptTextView(page: page, selection: $selection, use: use)
            if !selection.isEmpty {
                HStack(spacing: 6) {
                    Button(L("コピー")) { use(selection, .copy) }
                    Button(L("貼り付け")) { use(selection, .paste) }
                    Button(L("編集")) { use(selection, .edit) }
                }.controlSize(.small)
            } else {
                Text(page.partial ? L("一部を表示中 ・ 文字を選択してコピー") : L("文字を選択してコピー・貼り付け・編集"))
                    .lineLimit(1).font(.caption).foregroundStyle(ShotTheme.muted)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: page) { _, _ in selection = "" }
    }
}

private final class ExcerptText: NSTextView {
    var use: ((String, ExcerptAction) -> Void)?

    var selection: String {
        guard let range = Range(selectedRange(), in: string) else { return "" }
        return String(string[range])
    }

    override func copy(_ sender: Any?) {
        if !selection.isEmpty { use?(selection, .copy) }
    }

    override func keyDown(with event: NSEvent) {
        if (event.keyCode == 36 || event.keyCode == 76), !event.isARepeat, !selection.isEmpty,
           event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty {
            use?(selection, .paste)
        } else { super.keyDown(with: event) }
    }
}

private struct ExcerptTextView: NSViewRepresentable {
    let page: PastePreviewMatches.Page
    @Binding var selection: String
    let use: (String, ExcerptAction) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 120))
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let view = ExcerptText(frame: scroll.contentView.bounds)
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.drawsBackground = false
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = true
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.heightTracksTextView = false
        view.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        view.textContainerInset = NSSize(width: 2, height: 5)
        scroll.documentView = view
        view.delegate = context.coordinator
        return scroll
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 210, height: 150))
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? ExcerptText else { return }
        view.use = use
        context.coordinator.onSelect = { selection = $0 }
        guard context.coordinator.rendered != page else { return }
        context.coordinator.rendered = page
        view.delegate = nil
        let content = NSMutableAttributedString(string: page.text, attributes: [
            .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor
        ])
        for range in page.ranges {
            let color = range == page.current ? NSColor.systemOrange.withAlphaComponent(0.58) : NSColor.systemYellow.withAlphaComponent(0.38)
            content.addAttribute(.backgroundColor, value: color, range: range)
        }
        view.textStorage?.setAttributedString(content)
        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.delegate = context.coordinator
        DispatchQueue.main.async { [weak view] in
            view?.scrollRangeToVisible(page.current ?? NSRange(location: 0, length: 0))
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var rendered: PastePreviewMatches.Page?
        var onSelect: ((String) -> Void)?
        func textViewDidChangeSelection(_ notification: Notification) {
            if let view = notification.object as? ExcerptText { onSelect?(view.selection) }
        }
    }
}
