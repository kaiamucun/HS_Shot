import AppKit
import SwiftUI

struct PasteTextEditor: View {
    @ObservedObject var controller: PastePanelController
    @ObservedObject var store: ClipboardStore
    @StateObject private var search = PasteEditorSearch()

    private var item: ClipItem { ClipItem(kind: ClipItem.classify(controller.text), text: controller.text) }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Label(controller.draftTitle, systemImage: "square.and.pencil").fontWeight(.semibold)
                Spacer()
                Text(L("アプリ終了まで保持")).font(.caption).foregroundStyle(.secondary)
                Button { controller.findInEditor.toggle() } label: {
                    Label(L("検索と置換"), systemImage: "magnifyingglass")
                }.keyboardShortcut("f").help(L("文中を検索 ⌘F"))
                Button(L("前後の空白を除く")) {
                    controller.text = controller.text.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                Button(L("元の文に戻す")) { controller.text = controller.original }.disabled(controller.text == controller.original)
            }
            if controller.findInEditor { PasteFindBar(search: search, controller: controller) }
            SelectableEditor(controller: controller, search: search)
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(ShotTheme.border))
            HStack {
                Text(LF("%@文字", controller.text.count)).font(.caption).foregroundStyle(ShotTheme.muted)
                Spacer()
                Button(L("履歴に追加")) { store.insert(item); controller.tab = .history }
                if !store.temporary { Button(L("スニペットに登録…")) { controller.registerSnippet(item) } }
                if let part = controller.selectedText {
                    Button(L("選択をコピー")) { controller.send([ClipItem(kind: .text, text: part)], paste: false) }
                    Button(L("選択を貼り付け")) { controller.send([ClipItem(kind: .text, text: part)], paste: true) }
                }
                Button(L("全文コピー")) { controller.send([item], paste: false) }
                Button(L("全文を貼り付け")) { controller.send([item], paste: true) }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command)
            }.disabled(controller.text.isEmpty)
        }.padding(16).onChange(of: controller.text) { _, _ in controller.markTextActive() }
    }
}

private final class PasteEditorField: NSTextView {
    var onCopy: ((String) -> Bool)?
    override func copy(_ sender: Any?) {
        guard let range = Range(selectedRange(), in: string), !range.isEmpty else { return }
        _ = onCopy?(String(string[range]))
    }

    override func cut(_ sender: Any?) {
        let selected = selectedRange()
        guard isEditable, !hasMarkedText(), let range = Range(selected, in: string),
              !range.isEmpty, onCopy?(String(string[range])) == true else { return }
        insertText("", replacementRange: selected)
    }
}

private struct SelectableEditor: NSViewRepresentable {
    @ObservedObject var controller: PastePanelController
    let search: PasteEditorSearch

    func makeCoordinator() -> Coordinator { Coordinator(controller) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 150))
        scroll.hasVerticalScroller = true
        let view = PasteEditorField(frame: scroll.contentView.bounds)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        scroll.documentView = view
        view.onCopy = { [weak controller] value in
            controller?.copy([ClipItem(kind: .text, text: value)]) == true
        }
        search.editor = view
        view.isRichText = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.allowsUndo = true
        view.font = .systemFont(ofSize: 15)
        view.textContainerInset = NSSize(width: 10, height: 10)
        view.string = controller.text
        let range = controller.selectionRange
        if Range(range, in: controller.text) != nil { view.setSelectedRange(range) }
        context.coordinator.view = view
        view.delegate = context.coordinator
        return scroll
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 300, height: 150))
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let view = scroll.documentView as! NSTextView
        guard !view.string.utf16.elementsEqual(controller.text.utf16) && !view.hasMarkedText() else { return }
        view.delegate = nil
        view.string = controller.text
        if Range(controller.selectionRange, in: view.string) != nil { view.setSelectedRange(controller.selectionRange) }
        view.delegate = context.coordinator
        view.undoManager?.removeAllActions()
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        weak var view: NSTextView?
        private weak var controller: PastePanelController?
        private let session: UUID
        private let undo = UndoManager()
        func undoManager(for view: NSTextView) -> UndoManager? { undo }
        init(_ controller: PastePanelController) {
            self.controller = controller
            session = controller.editorSession
            super.init()
            // NSTextView can restore its backing text without emitting the
            // usual delegate callback when undoing outside the first responder.
            for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
                NotificationCenter.default.addObserver(self, selector: #selector(synchronize), name: name, object: undo)
            }
        }
        @objc private func synchronize(_ notification: Notification) {
            guard let view, let controller, controller.editorSession == session else { return }
            if !controller.text.utf16.elementsEqual(view.string.utf16) { controller.text = view.string }
            controller.selectionRange = view.selectedRange()
        }
        func textDidChange(_ notification: Notification) { synchronize(notification) }
        func textViewDidChangeSelection(_ notification: Notification) {
            if let view, controller?.editorSession == session { controller?.selectionRange = view.selectedRange() }
        }
    }
}
