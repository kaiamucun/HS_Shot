import AppKit
import Carbon
import SwiftUI

/// Only remember the foreground app and change counter between activations.
/// An app receiving a paste cannot be assumed to also be the source of a copy.
struct ManualCopyOrigin {
    var foreground: String?
    var count: Int
    private(set) var source: String?

    mutating func observe(_ app: String?, count newCount: Int) {
        if newCount != count {
            source = foreground
            count = newCount
        }
        foreground = app
    }
}

@MainActor final class PastePanelController: NSObject, ObservableObject, NSWindowDelegate {
    let model: AppModel
    let store: ClipboardStore
    let snippets: SnippetStore
    let shortcuts: PasteShortcuts
    @Published private(set) var historyVisible = false
    @Published var tab: PasteTab = .history {
        didSet { if tab != .history { endHistoryInteraction() } }
    }
    @Published private(set) var expanded = false
    private var compactFrame: NSRect?
    private struct Cycle {
        let modifiers: NSEvent.ModifierFlags
        let lastEvent: TimeInterval
        let change: Int
        let selected: UUID?
    }
    @Published private var cycle: Cycle?
    var pastingOnRelease: Bool { cycle?.selected != nil }
    var holdingHistoryKey: Bool { cycle != nil }
    @Published var query = "" {
        didSet { if isQuickHistory && query != oldValue { resetQuickSelection() } }
    }
    @Published var quickPinnedOnly = false {
        didSet { if isQuickHistory && quickPinnedOnly != oldValue { resetQuickSelection() } }
    }
    @Published var kind: ClipKind?
    @Published var lengthFilter = PasteLengthFilter()
    @Published var includeCaptures = false
    @Published var selection = PasteSelection()
    @Published var separator = PasteSeparator.line
    @Published var custom = ""
    @Published var trim = false
    @Published var commands = false
    @Published var deletion: Set<UUID>?
    @Published var notice: (() -> String)?
    var message: String? { notice?() }
    @Published var media: ClipItem?
    @Published var text = ""
    @Published var original = ""
    @Published var selectionRange = NSRange(location: 0, length: 0)
    // Keep the draft and its editing session intact when switching languages.
    @Published private var draftLabel: () -> String = { L("テキスト") }
    var draftTitle: String { draftLabel() }
    @Published var findInEditor = false
    @Published var editorSession = UUID()
    @Published var searchRequest = 0
    var editingSeparator = false
    @Published private(set) var targetName: String?
    private var target: NSRunningApplication?
    private var origin: ManualCopyOrigin?
    private var lastSentTextChange: Int?
    private var activationObserver: NSObjectProtocol?
    private var keyMonitor: Any?
    private var panel: NSPanel?
    private var detailSize = NSSize(width: 850, height: 526)
    var isQuickHistory: Bool { panel is QuickHistoryPanel }
    private var automaticRecipient: ApplicationRecipient? {
        let recipient = target.map { ApplicationRecipient(app: $0) }
        return shortcuts.canAutoPaste(to: recipient) ? recipient : nil
    }
    var canPasteDirectly: Bool { automaticRecipient != nil }
    private var textWasLast = false
    private var recognition: Task<Void, Never>?
    private var scheduledPaste: Task<Void, Never>?
    private let board: () -> NSPasteboard
    var clipboardRevision: Int { board().changeCount }

    init(model: AppModel, store: ClipboardStore, snippets: SnippetStore,
         shortcuts: PasteShortcuts, board: @escaping () -> NSPasteboard = { .general }) {
        self.model = model
        self.store = store
        self.snippets = snippets
        self.shortcuts = shortcuts
        self.board = board
    }

    func start() {
        origin = ManualCopyOrigin(foreground: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
                                  count: board().changeCount)
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                guard let self else { return }
                self.origin?.observe(app?.bundleIdentifier, count: self.board().changeCount)
            }
        }
        store.start()
        snippets.start()
        shortcuts.onDoubleCopy = { [weak self] source in
            guard let self, self.canPresent, let item = self.store.readCurrent(sourceBundleID: source) else { return }
            if item.kind == .image && !self.store.temporary { self.editImage(item.imageData) }
            else if item.kind != .files {
                self.show(.history)
                self.edit(item)
            }
        }
        shortcuts.start()
        model.willEditImage = { [weak self] in self?.textWasLast = false }
        keyMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            guard let self else { return event }
            if event.type == .flagsChanged {
                if self.cycle != nil {
                    if self.panel?.isKeyWindow == true && self.canPresent {
                        self.historyModifiersChanged(event.modifierFlags, at: event.timestamp)
                    } else { self.cycle = nil }
                }
                return event
            }
            // Carbon owns the registered chord. Do not let a local repeat
            // cancel the cycle or insert text into the search field.
            if self.cycle != nil, event.type == .keyDown, event.keyCode == kVK_ANSI_V,
               event.window === self.panel,
               event.modifierFlags.intersection([.command, .shift, .option, .control]) == self.shortcuts.historyModifiers {
                return nil
            }
            if self.cycle != nil { self.cycle = nil }
            return event.type == .keyDown && self.handleKey(event) ? nil : event
        }
    }

    func stop() {
        historyVisible = false
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        activationObserver = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        recognition?.cancel()
        scheduledPaste?.cancel()
        shortcuts.stop()
        store.stop()
        snippets.stop()
        panel?.contentView = nil
        panel?.close()
        panel = nil
    }

    private var canPresent: Bool {
        !model.isBusy && !model.recorder.isRecording && !model.recorder.isFinishing &&
            !model.scrollingActive && panel?.attachedSheet == nil && NSApp.modalWindow == nil
    }

    nonisolated static func origin(pointer: CGPoint, visible: CGRect, size: CGSize) -> CGPoint {
        CGPoint(x: max(visible.minX, min(visible.maxX - size.width, pointer.x - 48)),
                y: max(visible.minY, min(visible.maxY - size.height, pointer.y - size.height + 24)))
    }

    nonisolated static func expandedFrame(_ frame: CGRect, visible: CGRect) -> CGRect {
        let width = min(visible.width, max(1160, frame.width * 1.3))
        let height = min(visible.height, max(760, frame.height * 1.3))
        return CGRect(x: max(visible.minX, min(visible.maxX - width, frame.midX - width / 2)),
                      y: max(visible.minY, min(visible.maxY - height, frame.midY - height / 2)),
                      width: width, height: height).integral.intersection(visible)
    }

    func toggleExpanded() {
        guard tab == .history else { return }
        if expanded { restoreCompactFrame(); return }
        expanded = true
        guard let panel, let screen = panel.screen ?? NSScreen.main else { return }
        compactFrame = panel.frame
        panel.setFrame(Self.expandedFrame(panel.frame, visible: screen.visibleFrame), display: true)
    }

    private func restoreCompactFrame() {
        guard expanded else { return }
        expanded = false
        if let compactFrame, let panel {
            panel.setFrame(panel.constrainFrameRect(compactFrame, to: panel.screen), display: true)
        }
        compactFrame = nil
    }

    private func endHistoryInteraction() {
        cycle = nil
        restoreCompactFrame()
    }

    // The first press only opens history. Arm a paste only when the same
    // modifier chord is held through a second V press.
    func recordHistoryPress(_ modifiers: NSEvent.ModifierFlags, at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard !modifiers.isEmpty, tab == .history, !commands, !editingSeparator,
              selection.order.isEmpty else { cycle = nil; return }
        let change = clipboardRevision
        guard let pending = cycle, pending.modifiers == modifiers,
              pending.change == change else {
            cycle = Cycle(modifiers: modifiers, lastEvent: time, change: change, selected: nil)
            return
        }
        let visible = rows
        guard !visible.isEmpty else { cycle = nil; return }
        let index = visible.firstIndex { $0.id == selection.cursor } ?? 0
        let next = visible[(index + 1) % visible.count].id
        selection.focus(next)
        cycle = Cycle(modifiers: modifiers, lastEvent: time, change: change, selected: next)
    }

    func historyModifiersChanged(_ flags: NSEvent.ModifierFlags, at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard let pending = cycle else { return }
        let held = flags.intersection([.shift, .control, .option, .command])
        // A delayed event or re-pressing an already released modifier
        // breaks continuity with the chord that selected this item.
        guard time >= pending.lastEvent, held.isSubset(of: pending.modifiers) else { cycle = nil; return }
        guard held.isEmpty else {
            cycle = Cycle(modifiers: held, lastEvent: time, change: pending.change, selected: pending.selected)
            return
        }
        cycle = nil
        guard let id = pending.selected, tab == .history, !commands, !editingSeparator,
              selection.order.isEmpty, selection.cursor == id, pending.change == clipboardRevision,
              let current = rows.first(where: { $0.id == id }) else { return }
        sendEntries([current], paste: true)
    }

    func windowDidResignKey(_ notification: Notification) {
        guard notification.object as? NSWindow === panel else { return }
        cycle = nil
        if isQuickHistory && historyVisible { hide() }
    }

    func handleShortcut(_ action: PasteAction, pressed: Bool = true, at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        switch action {
        case .history:
            guard shortcuts.historyPress(pressed: pressed, at: time) else { return }
            guard canPresent else { cycle = nil; show(.history); return }
            if panel?.isKeyWindow == true, (panel?.firstResponder as? NSTextView)?.hasMarkedText() == true {
                cycle = nil
                return
            }
            // A second tap can arrive while the panel is still becoming key.
            // Reopening would replace the original paste destination.
            if tab != .history || !historyVisible || (panel?.isKeyWindow != true && cycle == nil) {
                showQuickHistory()
            }
            if historyVisible { recordHistoryPress(shortcuts.historyModifiers, at: time) }
            else { cycle = nil }
        case .resume: resume()
        case .sampler: pickColor()
        case .commands: break
        }
    }

    func refreshWindowTitle() {
        panel?.title = L("クリップボード · Waco")
    }

    func showQuickHistory() { present(.history, quick: true) }

    func show(_ requested: PasteTab) { present(requested, quick: false) }

    private func present(_ requested: PasteTab, quick: Bool) {
        cycle = nil
        guard canPresent else {
            model.notify(L("撮影・録画やダイアログを閉じてから開いてください。"))
            return
        }
        scheduledPaste?.cancel()
        // Switching to the full history is part of the same invocation.
        // Remember the destination before changing windows or activating Waco.
        let continuing = panel?.isKeyWindow == true
        if !continuing {
            store.poll()
            let front = NSWorkspace.shared.frontmostApplication
            target = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
            targetName = target?.localizedName
            origin?.observe(front?.bundleIdentifier, count: board().changeCount)
            if requested == .history { query = ""; selection = PasteSelection() }
        }
        let panel = preparePanel(quick: quick)
        if !panel.isKeyWindow {
            let pointer = NSEvent.mouseLocation
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main {
                panel.setFrameOrigin(Self.origin(pointer: pointer, visible: screen.visibleFrame, size: panel.frame.size))
            }
        }
        notice = nil
        tab = store.temporary && !requested.availableInTemporaryMode ? .history : requested
        if tab != requested { notice = { L("一時履歴を終了すると「%@」を使えます。", requested.title) } }
        if !quick { NSApp.activate(ignoringOtherApps: true) }
        panel.makeKeyAndOrderFront(nil)
        historyVisible = panel.isVisible
        if tab == .history { searchRequest += 1 }
    }

    // AppKit determines non-activating behavior when a panel is created.
    // Keep only one hosting tree alive, so a hidden detail preview cannot
    // respond to quick selections or start loading a URL.
    func preparePanel(quick: Bool) -> NSPanel {
        if let panel, quick != isQuickHistory {
            // The implicit first item in chronological order may be far below
            // the pinned items in the full view. Transfer its identity.
            if isQuickHistory && selection.cursor == nil { selection.focus(rows.first?.id) }
            endHistoryInteraction()
            if !isQuickHistory, let size = panel.contentView?.bounds.size { detailSize = size }
            panel.delegate = nil
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
            self.panel = nil
        }
        if quick {
            tab = .history
            recognition?.cancel()
            commands = false
            editingSeparator = false
            findInEditor = false
            kind = nil
            lengthFilter = PasteLengthFilter()
            includeCaptures = false
            query = ""
            quickPinnedOnly = false
            selection = PasteSelection()
        } else if quickPinnedOnly {
            quickPinnedOnly = false
        }
        if let panel { return panel }
        let window: NSPanel
        if quick {
            window = QuickHistoryPanel()
            self.panel = window
            let host = NSHostingView(rootView: QuickHistoryView(controller: self, store: store))
            host.sizingOptions = []
            window.contentView = host
        } else {
            window = NSPanel(contentRect: NSRect(origin: .zero, size: detailSize),
                             styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.contentMinSize = NSSize(width: 780, height: 460)
            self.panel = window
            let host = NSHostingView(rootView: PastePanelView(controller: self))
            // A scrollable form must not resize the panel when switching tabs.
            host.sizingOptions = []
            window.contentView = host
        }
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.isFloatingPanel = true
        window.hidesOnDeactivate = !quick
        window.level = .floating
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        refreshWindowTitle()
        return window
    }

    private func resetQuickSelection() {
        cycle = nil
        selection = PasteSelection()
        notice = nil
    }

    func hide() {
        historyVisible = false
        endHistoryInteraction()
        recognition?.cancel()
        commands = false
        panel?.orderOut(nil)
        target = nil
        targetName = nil
        editingSeparator = false
    }

    func windowWillClose(_ notification: Notification) {
        hide()
    }

    func resignActive() {
        target = nil
        targetName = nil
        if panel?.attachedSheet == nil { hide() }
    }

    func prepareForCapture() {
        recognition?.cancel()
        if panel?.attachedSheet == nil { hide() }
    }

    func resetPrivateState() {
        endHistoryInteraction()
        recognition?.cancel()
        scheduledPaste?.cancel()
        selection = PasteSelection()
        deletion = nil
        includeCaptures = false
        query = ""
        quickPinnedOnly = false
        kind = nil
        lengthFilter = PasteLengthFilter()
        custom = ""
        text = ""
        original = ""
        draftLabel = { L("テキスト") }
        textWasLast = false
        findInEditor = false
        editorSession = UUID()
        lastSentTextChange = nil
        snippets.draft = nil
        media = nil
        commands = false
        notice = nil
        selectionRange = NSRange(location: 0, length: 0)
        tab = .history
    }

    func previous() -> ClipItem? {
        let source = origin?.count == board().changeCount ? origin?.source : nil
        return store.readCurrent(sourceBundleID: source)
    }

    func previousForSnippet() -> ClipItem? {
        guard !store.temporary else { return nil }
        let board = board()
        // Also allow the exact text the panel just published, without feeding
        // our own writes back into collection or retaining a second copy.
        if let count = lastSentTextChange, count == board.changeCount,
           let value = board.string(forType: .string), count == board.changeCount {
            return ClipItem(kind: .text, text: value)
        }
        return previous()
    }

    func importCurrent() {
        guard let clip = previous() else {
            notice = { L("読み取れません。コピー元で履歴キーを押すか、除外設定とアクセス権を確認してください。") }
            return
        }
        kind = nil
        quickPinnedOnly = false
        query = ""
        lengthFilter = PasteLengthFilter()
        selection = PasteSelection()
        store.insert(clip)
    }

    var rows: [PasteEntry] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if isQuickHistory {
            return store.items.filter { (!quickPinnedOnly || $0.pinned) && (term.isEmpty || $0.matches(term)) }
                .sorted { $0.createdAt > $1.createdAt }.map(PasteEntry.clip)
        }
        return PasteEntry.results(clips: store.items, library: model.library, index: model.textIndex,
                                  query: term, kind: kind, includeCaptures: includeCaptures,
                                  temporary: store.temporary, length: lengthFilter)
    }

    func chooseQuickHistory(_ id: UUID, modifiers: NSEvent.ModifierFlags = []) {
        guard isQuickHistory, canPresent else { return }
        cycle = nil
        let visible = rows
        guard let entry = visible.first(where: { $0.id == id }) else { return }
        switch modifiers.intersection([.shift, .command, .control, .option]) {
        case []:
            selection.focus(id)
            sendEntries([entry], paste: true)
        case .command:
            selection.toggle(id)
            show(.history)
        case .shift:
            selection.extend(to: id, ids: visible.map(\.id))
            show(.history)
        default: break
        }
    }

    // Search narrows the left list, while the ordered items remain visible on
    // the right. Never retain a copied payload after it leaves its collection.
    var availableEntries: [PasteEntry] {
        var entries = store.items.map(PasteEntry.clip)
        if includeCaptures && !store.temporary {
            entries += model.library.items.filter(\.availableToPastePanel).map(PasteEntry.capture)
        }
        return entries
    }

    func selectedEntries(in visible: [PasteEntry]) -> [PasteEntry] {
        selection.entries(in: selection.order.isEmpty ? visible : availableEntries)
    }

    func requestDeletion() {
        let entries = selectedEntries(in: rows)
        guard !entries.isEmpty, entries.allSatisfy({ if case .clip = $0 { return true }; return false }) else {
            notice = { L("コピー履歴だけを選んでください。撮影画像はライブラリで管理します。") }
            return
        }
        deletion = Set(entries.map(\.id))
    }

    func editCombined() {
        do {
            let clips = try selectedEntries(in: rows).map { entry -> ClipItem in
                guard case .clip(let item) = entry, item.kind != .image, item.kind != .files else { throw PasteFailure.mixed }
                return item
            }
            let batch = try PasteBatch(clips, separator: separator.value(custom), trim: clips.count > 1 && trim)
            if case .text(let combined) = batch { beginText(combined, title: L("まとめたテキスト")) }
        } catch { notice = { error.localizedDescription } }
    }

    func resume() {
        guard canPresent else { return }
        if textWasLast { show(.editor) }
        else if !store.temporary && model.resumeEditor() { hide() }
        else { show(.editor) }
    }

    func beginText(_ value: String, title: @autoclosure @escaping () -> String) {
        if text != original && !text.isEmpty && text != value {
            let alert = NSAlert()
            alert.messageText = L("編集中のテキストを置き換えますか？")
            alert.informativeText = L("今の変更は失われます。")
            alert.addButton(withTitle: L("置き換える"))
            alert.addButton(withTitle: L("キャンセル"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        selectionRange = NSRange(location: 0, length: 0)
        editorSession = UUID()
        findInEditor = false
        text = value
        original = value
        draftLabel = title
        textWasLast = true
        tab = .editor
    }

    func markTextActive() { textWasLast = true }

    var selectedText: String? {
        guard selectionRange.length > 0, let range = Range(selectionRange, in: text) else { return nil }
        return String(text[range])
    }

    func edit(_ clip: ClipItem) {
        switch clip.kind {
        case .image: editImage(clip.imageData)
        case .color: openTools(clip)
        case .files: beginText(clip.files.map(\.path).joined(separator: "\n"), title: L("ファイルパス"))
        default:
            let kind = clip.kind
            beginText(clip.text, title: kind.title)
        }
    }

    func editImage(_ data: Data?) {
        guard let data else { notice = { LibraryError.invalidImage.localizedDescription }; return }
        if store.temporary {
            let alert = NSAlert()
            alert.messageText = L("撮影ライブラリで編集しますか？")
            alert.informativeText = L("変更すると元画像を含む下書きが通常のライブラリに保存されます。一時履歴を終了しても残ります。")
            alert.addButton(withTitle: L("キャンセル"))
            alert.addButton(withTitle: L("編集へ進む"))
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        do { try model.editCopiedImage(data); hide() }
        catch { notice = { error.localizedDescription } }
    }

    func openTools(_ clip: ClipItem) {
        media = clip
        tab = .tools
    }

    func pickColor() {
        guard canPresent else { return }
        hide()
        sampleScreenColor { [weak self] value in
            self?.media = ClipItem(kind: .color, text: value)
            self?.show(.tools)
        }
    }

    func registerSnippet(_ clip: ClipItem) {
        guard !store.temporary else { return }
        snippets.add(clip)
        tab = .snippets
    }

    func withEntry(_ entry: PasteEntry, perform: (ClipItem) -> Void) {
        do { try perform(entry.resolve(in: model.library)) }
        catch { notice = { error.localizedDescription } }
    }

    func recognize(_ clip: ClipItem) {
        recognition?.cancel()
        if !clip.ocr.isEmpty { beginText(clip.ocr, title: L("画像の認識結果")); return }
        guard let data = clip.imageData, let image = NSImage(data: data) else { return }
        notice = { L("画像内の文字を読み取っています…") }
        recognition = Task { [weak self] in
            do {
                let result = try await ImageServices.recognizeText(in: image)
                guard !Task.isCancelled else { return }
                self?.notice = result.isEmpty ? { L("文字が見つかりませんでした。") } : nil
                if !result.isEmpty { self?.beginText(result, title: L("画像の認識結果")) }
            } catch { if !Task.isCancelled { self?.notice = { error.localizedDescription } } }
        }
    }

    func sendSelected(paste: Bool) {
        sendEntries(selectedEntries(in: rows), paste: paste)
    }

    private func sendEntries(_ entries: [PasteEntry], paste: Bool) {
        do {
            guard entries.count <= 100 else { throw PasteFailure.tooLarge }
            var bytes = 0
            let clips = try entries.map { entry in
                let item = try entry.resolve(in: model.library)
                bytes += item.storageSize
                guard bytes <= 128 * 1024 * 1024 else { throw PasteFailure.tooLarge }
                return item
            }
            send(clips, paste: paste)
        } catch { notice = { error.localizedDescription } }
    }

    func copy(_ items: [ClipItem]) -> Bool {
        let board = board()
        do {
            let batch = try PasteBatch(items, separator: separator.value(custom), trim: items.count > 1 && trim)
            try batch.write(to: board, temporary: store.temporary)
            lastSentTextChange = nil
            if case .text = batch, !store.temporary { lastSentTextChange = board.changeCount }
            store.ignoreCurrentChange()
        } catch { notice = { error.localizedDescription }; return false }
        notice = { L("コピーしました。") }
        return true
    }

    func send(_ items: [ClipItem], paste: Bool) {
        guard copy(items) else { return }
        guard paste else {
            if isQuickHistory { hide() }
            return
        }
        let board = board()
        guard let recipient = automaticRecipient else {
            notice = { L("コピーしました。貼り付け先で ⌘V を押してください。") }
            if isQuickHistory { hide() }
            return
        }
        let change = board.changeCount
        hide()
        scheduledPaste?.cancel()
        scheduledPaste = Task { [weak self] in
            let result = await PasteDelivery.deliver(to: recipient, board: board, change: change)
            if result == .manual { self?.model.notify(L("コピーしました。⌘V で貼り付けてください。")) }
        }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard let panel, panel.isKeyWindow, event.window === panel, panel.attachedSheet == nil,
              NSApp.modalWindow == nil, !commands,
              (panel.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
        let flags = event.modifierFlags.intersection([.shift, .option, .command, .control])
        if event.keyCode == kVK_Escape {
            if tab == .editor && findInEditor { findInEditor = false }
            else if tab == .history && !selection.order.isEmpty { selection = PasteSelection(cursor: selection.cursor) }
            else if tab == .history && !query.isEmpty { query = "" }
            else if isQuickHistory && quickPinnedOnly { quickPinnedOnly = false }
            else if tab == .history && kind != nil { kind = nil }
            else if tab == .history && lengthFilter.isActive { lengthFilter = PasteLengthFilter() }
            else if expanded { restoreCompactFrame() }
            else { hide() }
            return true
        }
        guard tab == .history, !editingSeparator else { return false }
        if shortcuts.opensCommands(event), !rows.isEmpty {
            if isQuickHistory { show(.history) }
            commands = true
            return true
        }
        if flags == .command && event.keyCode == kVK_ANSI_F { searchRequest += 1; return true }
        if let view = panel.firstResponder as? NSTextView, !view.isEditable, view.selectedRange().length > 0 {
            return false
        }
        let hasSelection = (panel.firstResponder as? NSTextView)?.selectedRange().length ?? 0 > 0
        return handleHistoryKey(Int(event.keyCode), flags: flags, textSelected: hasSelection, repeated: event.isARepeat)
    }

    func handleHistoryKey(_ code: Int, flags: NSEvent.ModifierFlags, textSelected: Bool, repeated: Bool) -> Bool {
        if isQuickHistory {
            if flags == .command && code == kVK_ANSI_W { hide(); return true }
            if flags == .command && [kVK_ANSI_P, kVK_ANSI_E, kVK_ANSI_R].contains(code) {
                guard !repeated, case .clip(let clip)? = selectedEntries(in: rows).first else { return true }
                switch code {
                case kVK_ANSI_P: store.togglePin(clip.id)
                case kVK_ANSI_E: show(.history); edit(clip)
                default:
                    if clip.kind == .url, let link = PasteLink(clip.text) {
                        if NSWorkspace.shared.open(link.url) { hide() }
                        else { notice = { L("URLを開けませんでした。") } }
                    }
                }
                return true
            }
            if flags.isEmpty, code == kVK_Space, query.isEmpty, !textSelected {
                if !repeated { show(.history) }
                return true
            }
        }
        if flags == .command {
            if let i = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
                        kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9].firstIndex(of: code) {
                let visible = rows
                if !repeated, selection.order.isEmpty, visible.indices.contains(i) {
                    selection = PasteSelection(cursor: visible[i].id)
                    sendEntries([visible[i]], paste: true)
                }
                return true
            }
            switch code {
            case kVK_ANSI_C:
                guard !textSelected else { return false }
                if !repeated { sendSelected(paste: false) }
            case kVK_Delete:
                guard !textSelected && query.isEmpty else { return false }
                if !repeated {
                    if isQuickHistory {
                        guard let id = selectedEntries(in: rows).first?.id else { return true }
                        show(.history)
                        deletion = [id]
                    } else { requestDeletion() }
                }
            case kVK_UpArrow: selection.focus(rows.first?.id)
            case kVK_DownArrow: selection.focus(rows.last?.id)
            default: return false
            }
            return true
        }
        guard flags.isEmpty || flags == .shift else { return false }
        switch code {
        case kVK_Space:
            guard flags.isEmpty, query.isEmpty, !textSelected else { return false }
            if !repeated { toggleExpanded() }
            return true
        case kVK_UpArrow, kVK_DownArrow:
            selection.step(code == kVK_UpArrow ? -1 : 1, ids: rows.map(\.id), extending: flags == .shift)
            if isQuickHistory && flags == .shift && !selection.order.isEmpty { show(.history) }
        case kVK_Return, kVK_ANSI_KeypadEnter:
            guard !repeated else { return true }
            if flags == .shift {
                if let id = selection.cursor ?? rows.first?.id { selection.toggle(id) }
                if isQuickHistory && !selection.order.isEmpty { show(.history) }
            } else { sendSelected(paste: true) }
        default: return false
        }
        return true
    }
}
