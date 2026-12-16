import AppKit
import SwiftUI
import UniformTypeIdentifiers
import Combine

@MainActor
enum EditorWindow {
    private static var controllers: [UUID: EditorWindowController] = [:]

    static func resume(_ sessionID: UUID) -> Bool {
        guard let window = controllers[sessionID]?.window else { return false }
        window.deminiaturize(nil)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    @discardableResult
    static func open(sessionID: UUID, document: EditorDocument, title: String, forSharing: Bool = false,
                     inheritedEdits: EditorSnapshot? = nil,
                     onSave: @escaping (NSImage) throws -> Void,
                     onAutosave: ((NSImage) throws -> Void)? = nil, autosaveDelay: TimeInterval = 0.7,
                     onClose: @escaping () -> Void) -> NSWindow {
        if let controller = controllers[sessionID], let window = controller.window {
            window.deminiaturize(nil)
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return window
        }
        let controller = EditorWindowController(document: document, title: title, forSharing: forSharing, onSave: onSave,
                                                onAutosave: onAutosave, autosaveDelay: autosaveDelay) {
            controllers.removeValue(forKey: sessionID)
            onClose()
        }
        controllers[sessionID] = controller
        if let inheritedEdits {
            // Apply masks before the first visible frame, after autosave observes
            // revisions. Undo can remove the whole transfer in one step.
            document.change { $0 = inheritedEdits }
            document.statusMessage = { L("編集を引き継ぎました。黒塗りや切り抜きの位置を確認してください") }
        }
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return controller.window!
    }

    static func flushAutosaves() throws {
        for controller in Array(controllers.values) {
            do { try controller.flushAutosave() }
            catch {
                controller.window?.makeKeyAndOrderFront(nil)
                throw error
            }
        }
    }
}

@MainActor
final class EditorWindowController: NSWindowController, NSWindowDelegate {
    private let editingDocument: EditorDocument
    private let onSave: (NSImage) throws -> Void
    private let onAutosave: ((NSImage) throws -> Void)?
    private let autosaveDelay: TimeInterval
    private var savedRevision: Int
    private var completedRevision: Int?
    private var pendingAutosave: DispatchWorkItem?
    private var revisionSubscription: AnyCancellable?
    private var onClose: (() -> Void)?

    init(document: EditorDocument, title: String, forSharing: Bool = false, onSave: @escaping (NSImage) throws -> Void,
         onAutosave: ((NSImage) throws -> Void)? = nil, autosaveDelay: TimeInterval = 0.7,
         onClose: @escaping () -> Void) {
        self.editingDocument = document
        self.onSave = onSave
        self.onAutosave = onAutosave
        self.autosaveDelay = autosaveDelay
        savedRevision = document.revision
        self.onClose = onClose
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 790), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "\(title) — Waco"
        window.minSize = NSSize(width: 900, height: 600)
        window.titlebarAppearsTransparent = true
        window.backgroundColor = NSColor(ShotTheme.background)
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)
        window.delegate = self
        let host = NSHostingView(rootView: EditorWorkspace(document: document, imageTitle: title, forSharing: forSharing, onDone: { [weak self] copy in
            try self?.completeEditing(copyTo: copy ? .general : nil)
        }))
        // Keep the editor's minimum size stable when the toolbar labels change language.
        host.sizingOptions = []
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        revisionSubscription = document.$revision.dropFirst().sink { [weak self] _ in self?.scheduleAutosave() }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func completeEditing(copyTo pasteboard: NSPasteboard? = nil) throws {
        window?.makeFirstResponder(nil)
        try editingDocument.saveToLibrary { image in
            let png = try pasteboard.map { _ in try EditedClipboard.encode(image) }
            if completedRevision != editingDocument.revision {
                try onSave(image)
                completedRevision = editingDocument.revision
                savedRevision = editingDocument.revision
            }
            if let pasteboard, let png { try EditedClipboard.write(png, to: pasteboard) }
        }
        pendingAutosave?.cancel()
        close()
    }

    private func scheduleAutosave() {
        guard onAutosave != nil else { return }
        pendingAutosave?.cancel()
        editingDocument.autosaveMessage = { L("変更を保存中…") }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // autosaveNow publishes any failure in the editor footer.
            try? self.autosaveNow()
        }
        pendingAutosave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + autosaveDelay, execute: work)
    }

    /// Background autosaves leave the active text input and its undo grouping intact.
    func autosaveNow() throws {
        pendingAutosave?.cancel()
        guard let onAutosave, editingDocument.revision != savedRevision else { return }
        let revision = editingDocument.revision
        do {
            guard let image = editingDocument.autosaveImage() else { throw LibraryError.invalidImage }
            try onAutosave(image)
            savedRevision = revision
            editingDocument.autosaveMessage = { L("自動保存済み") }
        } catch {
            editingDocument.autosaveMessage = { L("自動保存できません：%@", error.localizedDescription) }
            throw error
        }
    }

    func flushAutosave() throws {
        window?.makeFirstResponder(nil)
        try autosaveNow()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        do { try flushAutosave(); return true }
        catch {
            let alert = NSAlert(error: error)
            alert.messageText = L("編集内容を保存できませんでした")
            alert.informativeText = L("編集画面を開いたままにしています。\n%@\n空き容量や保存先を確認して、もう一度閉じてください。", error.localizedDescription)
            alert.runModal()
            return false
        }
    }
    func windowWillClose(_ notification: Notification) {
        // AppKit does not end an active field editor automatically on window close.
        // Preserve the live text in the preview's draft before releasing the UI.
        window?.makeFirstResponder(nil)
        pendingAutosave?.cancel()
        revisionSubscription = nil
        let callback = onClose
        onClose = nil
        callback?()
    }
}

@MainActor
private struct EditorWorkspace: View {
    @ObservedObject var document: EditorDocument
    let imageTitle: String
    let forSharing: Bool
    let onDone: (Bool) throws -> Void
    @State private var exportJPEG = false
    @State private var zoom = CanvasZoom.fit

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(ShotTheme.border).frame(height: 1)
            HStack(spacing: 0) {
                toolRail
                CanvasHost(document: document, zoom: zoom)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                inspector
            }
            footer
        }
        .background(ShotTheme.background)
        .foregroundStyle(ShotTheme.text)
        .tint(ShotTheme.accent)
        .environment(\.locale, AppLanguage.shared.locale)
        .preferredColorScheme(.light)
        .background {
            Group {
                Button(L("元に戻す"), action: document.undo).keyboardShortcut("z", modifiers: .command).disabled(!document.canUndo)
                Button(L("やり直す"), action: document.redo).keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!document.canRedo)
            }.hidden()
        }
    }

    private var header: some View {
        HStack(spacing: 18) {
            Image(systemName: "viewfinder").font(.system(size: 22, weight: .semibold)).foregroundStyle(ShotTheme.accent)
            VStack(alignment: .leading, spacing: 3) {
                Text(forSharing ? L("共有用の画像を編集") : L("画像を仕上げる")).font(.system(size: 16, weight: .semibold))
                Text(imageTitle).font(.system(size: 11)).foregroundStyle(ShotTheme.muted).lineLimit(1)
            }
            Spacer()
            HStack(spacing: 4) {
                Button(action: document.undo) { Image(systemName: "arrow.uturn.backward").frame(width: 30, height: 28) }
                    .help(L("元に戻す ⌘Z")).disabled(!document.canUndo)
                Button(action: document.redo) { Image(systemName: "arrow.uturn.forward").frame(width: 30, height: 28) }
                    .help(L("やり直す ⇧⌘Z")).disabled(!document.canRedo)
            }.buttonStyle(.borderless)
            Rectangle().fill(ShotTheme.border).frame(width: 1, height: 24)
            Button(action: copyImage) { Label(L("コピー"), systemImage: "doc.on.doc") }
                .keyboardShortcut("c", modifiers: .command)
            Button(action: exportImage) { Label(L("書き出す"), systemImage: "square.and.arrow.up") }
                .keyboardShortcut("s", modifiers: [.command, .shift])
            if forSharing {
                doneButton(copy: false, primary: false)
                doneButton(copy: true, primary: true)
            } else {
                doneButton(copy: true, primary: false)
                doneButton(copy: false, primary: true)
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
        .padding(.horizontal, 22)
        .padding(.vertical, 17)
        .background(ShotTheme.panel)
    }

    private func doneButton(copy: Bool, primary: Bool) -> some View {
        Button {
            finishEditing(copy: copy)
        } label: {
            Label(copy ? L("編集済みをコピーして完了") : L("完了"), systemImage: copy ? "doc.on.clipboard" : "checkmark")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(primary ? ShotTheme.onAccent : ShotTheme.text)
                .padding(.horizontal, 10).padding(.vertical, 8)
                .background(primary ? ShotTheme.accent : ShotTheme.background, in: RoundedRectangle(cornerRadius: 7))
        }
        .keyboardShortcut(copy ? .return : "s", modifiers: .command)
        .buttonStyle(.plain)
        .help(copy ? L("編集後の画像をコピーし、保存して閉じる ⌘↩") : L("編集内容を保存して閉じる ⌘S"))
    }

    private var toolRail: some View {
        VStack(spacing: 4) {
            ForEach(EditorTool.allCases) { tool in
                Button {
                    document.tool = tool
                    if tool != .select { document.select(nil) }
                    document.statusMessage = { tool.instructions }
                } label: {
                    Image(systemName: tool.symbol)
                        .font(.system(size: 17, weight: .medium))
                        .frame(width: 42, height: 35)
                        .foregroundStyle(document.tool == tool ? ShotTheme.onAccent : ShotTheme.muted)
                        .background(document.tool == tool ? ShotTheme.accent : .clear, in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .help(tool.title + (tool.keyHint.isEmpty ? "" : " (\(tool.keyHint))"))
                .accessibilityLabel(tool.title)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.top, 18)
        .frame(width: 66)
        .background(ShotTheme.sidebar)
    }

    private var inspectorTool: EditorTool { document.selectedAnnotation?.tool ?? document.tool }
    private var inspector: some View {
        ScrollView {
            inspectorContent
        }
        .frame(width: 234)
        .frame(maxHeight: .infinity)
        .background(ShotTheme.panel)
    }
    private var inspectorContent: some View {
        VStack(alignment: .leading, spacing: 23) {
            VStack(alignment: .leading, spacing: 7) {
                Text(document.selectedAnnotationID == nil ? L("編集ツール") : L("選択した注釈")).font(.system(size: 10, weight: .semibold)).tracking(1.5).foregroundStyle(ShotTheme.muted)
                Label(inspectorTool.title, systemImage: inspectorTool.symbol).font(.system(size: 18, weight: .semibold))
            }
            Divider().overlay(ShotTheme.border)
            VStack(alignment: .leading, spacing: 12) {
                if ![EditorTool.redact, .pixelate, .crop].contains(inspectorTool) {
                    inspectorLabel(L("スタイル"))
                    ColorPicker(L("カラー"), selection: Binding(get: { Color(nsColor: document.inspectorColor) }, set: { document.setColor(NSColor($0)) }), supportsOpacity: false)
                        .font(.system(size: 12))
                    HStack(spacing: 9) {
                        ForEach(Array(palette.enumerated()), id: \.offset) { _, color in
                            Button { document.setColor(color) } label: {
                                Circle().fill(Color(nsColor: color)).frame(width: 21, height: 21)
                                    .overlay(Circle().stroke(ShotTheme.border, lineWidth: 1))
                                    .overlay(Circle().stroke(document.inspectorColor.isEqual(color) ? ShotTheme.accent : .clear, lineWidth: 2).padding(-3))
                            }.buttonStyle(.plain).accessibilityLabel(L("注釈カラー"))
                        }
                    }
                }
                if ![EditorTool.text, .number, .highlight, .redact, .pixelate, .crop].contains(inspectorTool) {
                    HStack {
                        Text(L("線の太さ")).font(.system(size: 12))
                        Spacer()
                        Text("\(Int(document.inspectorLineWidth)) px").font(.system(size: 11, design: .monospaced)).foregroundStyle(ShotTheme.muted)
                    }.padding(.top, 8)
                    Slider(value: Binding(get: { document.inspectorLineWidth }, set: { document.setLineWidth($0) }), in: 1...20, step: 1)
                }
                if [.text, .number].contains(inspectorTool) || (document.tool == .select && document.selectedAnnotationID == nil) {
                    HStack {
                        Text(L("文字サイズ")).font(.system(size: 12))
                        Spacer()
                        Text("\(Int(document.inspectorFontSize)) px").font(.system(size: 11, design: .monospaced)).foregroundStyle(ShotTheme.muted)
                    }
                    Slider(value: Binding(get: { document.inspectorFontSize }, set: { document.setFontSize($0) }), in: 12...160, step: 1)
                }
            }
            if document.tool == .select {
                VStack(alignment: .leading, spacing: 10) {
                    Text(document.selectedAnnotation.map(AnnotationCanvas.selectionHelp) ?? L("クリックで選択、ドラッグで移動。図形は四隅、矢印・線は両端で調整。文字はダブルクリックで修正できます。"))
                        .font(.system(size: 11)).foregroundStyle(ShotTheme.muted)
                    if let selected = document.selectedAnnotation {
                        if selected.hasCorners {
                            Text("\(Int(selected.rect.integral.width)) × \(Int(selected.rect.integral.height)) px")
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                        }
                        Text(L("矢印キーで 1 px、Shift＋矢印キーで 10 px 移動"))
                            .font(.system(size: 11)).foregroundStyle(ShotTheme.muted)
                        Button(role: .destructive, action: document.removeSelected) {
                            Label(L("選択した注釈を削除"), systemImage: "trash")
                        }.font(.system(size: 11))
                    }
                }
            }
            if document.tool == .text {
                VStack(alignment: .leading, spacing: 9) {
                    inspectorLabel(L("テキスト"))
                    TextField(L("配置するテキスト"), text: $document.text, axis: .vertical)
                        .textFieldStyle(.roundedBorder).lineLimit(2...4)
                    Text(L("画像をクリック → 入力 → Enter で確定")).font(.system(size: 10)).foregroundStyle(ShotTheme.muted)
                }
            }
            if inspectorTool == .redact || inspectorTool == .pixelate {
                Text(inspectorTool == .redact ? L("秘匿範囲は不透明な黒で塗りつぶします。共有前に出力画像をご確認ください。") : L("ピクセル化は装飾用です。機密情報には「塗りつぶし秘匿」を使用してください。"))
                    .font(.system(size: 11)).foregroundStyle(ShotTheme.muted).fixedSize(horizontal: false, vertical: true)
            }
            Divider().overlay(ShotTheme.border)
            VStack(alignment: .leading, spacing: 13) {
                inspectorLabel(L("背景と余白"))
                Picker(L("背景"), selection: Binding(get: { document.state.background }, set: { value in document.change { $0.background = value } })) {
                    ForEach(EditorBackground.allCases) { background in Text(background.title).tag(background) }
                }.labelsHidden().frame(maxWidth: .infinity)
                HStack {
                    Text(L("余白")).font(.system(size: 12))
                    Spacer()
                    Picker(L("余白"), selection: Binding(get: { document.state.padding }, set: { document.setPadding($0) })) {
                        ForEach(Array(Set([0, 16, 32, 64, 96, 128, document.state.padding])).sorted(), id: \.self) { Text("\($0) px").tag($0) }
                    }.labelsHidden().frame(width: 96)
                }
                if document.state.crop != nil {
                    Button(L("切り抜きを解除")) { document.change { $0.crop = nil } }.font(.system(size: 11))
                }
            }
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 12) {
                inspectorLabel(L("書き出し形式"))
                Picker(L("形式"), selection: $exportJPEG) {
                    Text("PNG").tag(false)
                    Text("JPEG").tag(true)
                }.pickerStyle(.segmented).labelsHidden()
                Text(exportJPEG ? L("JPEG・高画質 / 透明部分は白") : L("PNG・ロスレス / 透明背景に対応"))
                    .font(.system(size: 10)).foregroundStyle(ShotTheme.muted)
                HStack {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                    Text(document.dimensions).fontDesign(.monospaced)
                }.font(.system(size: 11)).foregroundStyle(ShotTheme.muted)
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var footer: some View {
        HStack(spacing: 9) {
            Circle().fill(ShotTheme.accent).frame(width: 5, height: 5)
            Text(document.status).lineLimit(1).help(document.status)
            Spacer()
            Picker(L("表示倍率"), selection: $zoom) {
                ForEach(CanvasZoom.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .fixedSize().controlSize(.small)
            .help(L("拡大中はスクロールまたはスペース＋ドラッグで移動できます"))
            Text(document.autosaveStatus).lineLimit(1).help(document.autosaveStatus)
            Text("・")
            Text(LF("%@ 個の注釈", document.state.annotations.count))
            Text("・")
            Text(L("原本は保持されます"))
        }
        .font(.system(size: 10))
        .foregroundStyle(ShotTheme.muted)
        .padding(.horizontal, 20)
        .frame(height: 32)
        .background(ShotTheme.panel)
        .overlay(alignment: .top) { Rectangle().fill(ShotTheme.border).frame(height: 1) }
    }
    private func inspectorLabel(_ text: String) -> some View {
        Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(ShotTheme.muted)
    }
    private var palette: [NSColor] {
        [NSColor(ShotTheme.accent), .systemRed, .systemOrange, .systemBlue, .white, .black]
    }
    private func finishEditing(copy: Bool) {
        do {
            try onDone(copy)
        } catch {
            document.statusMessage = { error.localizedDescription }
            showFailure(error.localizedDescription)
        }
    }
    private func copyImage() {
        NSApp.keyWindow?.makeFirstResponder(nil)
        guard let image = document.exportedImage() else { showFailure(L("画像の生成に失敗しました。")); return }
        do {
            try EditedClipboard.write(EditedClipboard.encode(image), to: .general)
            document.statusMessage = { L("編集した画像をコピーしました") }
        } catch { showFailure(error.localizedDescription) }
    }
    private func exportImage() {
        NSApp.keyWindow?.makeFirstResponder(nil)
        guard let image = document.exportedImage(), let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { showFailure(L("画像の生成に失敗しました。余白や切り抜き範囲を調整してください。")); return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [exportJPEG ? .jpeg : .png]
        panel.nameFieldStringValue = imageTitle.replacingOccurrences(of: "/", with: "-") + "-edited." + (exportJPEG ? "jpg" : "png")
        panel.title = L("編集した画像を書き出す")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var output = cg
        if exportJPEG, let context = EditorRenderer.context(width: cg.width, height: cg.height) {
            context.setFillColor(NSColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            context.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            if let flattened = context.makeImage() { output = flattened }
        }
        guard let data = NSBitmapImageRep(cgImage: output).representation(using: exportJPEG ? .jpeg : .png, properties: [.compressionFactor: 0.92]) else { showFailure(L("選択した形式で書き出せませんでした。")); return }
        do {
            try data.write(to: url, options: .atomic)
            document.statusMessage = { L("%@ を書き出しました", url.lastPathComponent) }
        } catch { showFailure(error.localizedDescription) }
    }
    private func showFailure(_ message: String) {
        let alert = NSAlert()
        alert.messageText = L("操作を完了できませんでした")
        alert.informativeText = message
        alert.runModal()
    }
}

@MainActor
private struct CanvasHost: NSViewRepresentable {
    @ObservedObject var document: EditorDocument
    let zoom: CanvasZoom
    func makeNSView(context: Context) -> AnnotationCanvas { AnnotationCanvas(document: document) }
    func updateNSView(_ view: AnnotationCanvas, context: Context) {
        view.zoom = zoom
        view.needsDisplay = true
    }
}

private enum EditedClipboard {
    static func encode(_ image: NSImage) throws -> Data {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
            throw LibraryError.invalidImage
        }
        return png
    }

    static func write(_ png: Data, to pasteboard: NSPasteboard) throws {
        pasteboard.clearContents()
        guard pasteboard.setData(png, forType: .png) else {
            throw NSError(domain: "HSShot.Clipboard", code: 1, userInfo: [NSLocalizedDescriptionKey: L("編集済み画像をコピーできませんでした。もう一度コピーしてください。")])
        }
    }
}
