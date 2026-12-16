import AppKit
import SwiftUI
import UniformTypeIdentifiers
import Combine

struct WorkspaceIssue {
    let message: String
    let needsScreenAccess: Bool

    init(message: String) {
        self.message = message
        needsScreenAccess = false
    }

    init(_ error: Error) {
        message = error.localizedDescription
        switch error {
        case CaptureError.permissionDenied, RecordingError.permissionDenied: needsScreenAccess = true
        default: needsScreenAccess = false
        }
    }
}

enum CapturePurpose { case standard, sharing, textRecognition }

enum SettingsDestination { case privacy, updates }

enum LibrarySection: String, CaseIterable {
    case home = "ホーム"
    case all = "すべてのキャプチャ", images = "スクリーンショット", videos = "画面録画", favorites = "お気に入り", settings = "設定"
    var title: String { L(rawValue) }
    var icon: String {
        switch self {
        case .home: return "house.fill"
        case .all: return "square.grid.2x2"
        case .images: return "photo.on.rectangle"
        case .videos: return "video"
        case .favorites: return "star"
        case .settings: return "slider.horizontal.3"
        }
    }
}

struct CaptureStorageError: LocalizedError {
    let recoveryURL: URL
    let underlyingError: Error

    var errorDescription: String? {
        L("ライブラリに保存できませんでした。撮影ファイルは次の場所に保持しています。\n%@\n%@", recoveryURL.path, underlyingError.localizedDescription)
    }
}

@MainActor final class AppModel: ObservableObject {
    let updates = AppUpdateController()
    let library: LibraryStore
    let textIndex: LibraryTextIndex
    let captureService: ScreenshotCapturing
    private let capturePasteboard: NSPasteboard
    let recorder = RecordingService()
    @Published private(set) var lastArea: AreaRetake?
    @Published var section: LibrarySection = .all
    @Published var settingsDestination: SettingsDestination?
    @Published var search = ""
    @Published var selectedID: UUID?
    @Published var isBusy = false
    @Published var toast: String?
    @Published var issue: WorkspaceIssue?
    var errorMessage: String? { issue?.message }
    @Published private(set) var scrollingFrames: [ScrollFrame] = []
    @Published private(set) var scrollingSeam: ScrollSeam?
    private(set) var scrollingRegion: CaptureRegion?
    @Published var scrollingActive = false
    @Published var scrollingError: WorkspaceIssue?
    let privacy = PrivacyAccess()
    var showPrivacyGuide: () -> Void = {}
    @AppStorage("captureDelay") var captureDelay = 0.0
    @AppStorage("autoCopy") var autoCopy = true
    @AppStorage("showQuickAccess") var showQuickAccess = true
    @AppStorage("recordAudio") var recordAudio = false

    var showWorkspace: () -> Void = {}
    var openPastePanel: (PasteTab) -> Void = { _ in }
    var showRecognizedText: (String) -> Void = { _ in }
    var didCopy: () -> Void = {}
    var readImageToImport: () -> Data? = { nil }
    var willEditImage: () -> Void = {}
    private var lastEditSession: UUID?
    private var lastEditedItemID: UUID?
    var hideWorkspace: () -> Void = {}
    var restoreAfterCapture: (_ includeWorkspace: Bool) -> Void = { _ in }
    var showQuickPanel: (CaptureItem, AreaRetake?) -> Void = { _, _ in }
    var previewForEditing: (CaptureItem) -> QuickAccessPreviewState = { QuickAccessPreviewState(item: $0) }
    var refreshQuickPanels: () -> Void = {}
    var closeQuickPanelsForItem: (UUID) -> Void = { _ in }
    var showPin: (NSImage) -> Void = { _ in }
    var showRecordingPanel: () -> Void = {}
    var showScrollPanel: () -> Void = {}
    var closeActivityPanels: () -> Void = {}
    private var subscriptions = Set<AnyCancellable>()
    // Floating previews can be evicted while their editor is open. Keep one writer
    // for each active draft independently of the preview panel's lifetime.
    private(set) var activeEditorPreviews: [UUID: QuickAccessPreviewState] = [:]

    init(library: LibraryStore, captureService: ScreenshotCapturing? = nil, capturePasteboard: NSPasteboard = .general,
         recognizeForSearch: @escaping LibraryTextIndex.Recognizer = { url in
        try await LibraryTextIndex.recognizeRenderedImage(url)
    }) {
        self.library = library
        self.captureService = captureService ?? CaptureService()
        self.capturePasteboard = capturePasteboard
        self.textIndex = LibraryTextIndex(root: library.root, recognize: recognizeForSearch)
        textIndex.objectWillChange.sink { [weak self] _ in
            guard let self, !self.search.isEmpty else { return }
            self.objectWillChange.send()
        }.store(in: &subscriptions)
        library.$items.sink { [weak self] items in self?.textIndex.reconcile(items) }.store(in: &subscriptions)
        library.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
        recorder.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
    }

    var filteredItems: [CaptureItem] {
        guard section != .home else { return [] }
        return library.items.filter { item in
            let matchesSection = section == .all || section == .settings ||
                (section == .images && item.kind == .image) || (section == .videos && item.kind == .video) ||
                (section == .favorites && item.isFavorite)
            return matchesSection && (search.isEmpty || item.title.localizedCaseInsensitiveContains(search) ||
                                      textIndex.contains(search, in: item))
        }
    }
    var selected: CaptureItem? { library.items.first { $0.id == selectedID } }
    var totalSize: String {
        library.items.reduce(Int64.zero) { $0 + $1.byteCount }
            .formatted(.byteCount(style: .file).locale(AppLanguage.shared.locale))
    }

    var canCapture: Bool { !isBusy && !recorder.isRecording && !recorder.isFinishing && !scrollingActive }

    func capture(_ mode: CaptureMode, delay: Double? = nil, purpose: CapturePurpose = .standard) {
        let previous = mode == .area ? lastArea?.suggestion(for: purpose) : nil
        beginCapture(mode, delay: delay ?? captureDelay, purpose: purpose, target: .select(previous: previous))
    }

    func recaptureLastArea() {
        guard let lastArea else { return }
        beginCapture(.area, delay: captureDelay, purpose: lastArea.forSharing ? .sharing : .standard,
                     target: .fixed(lastArea.region))
    }

    func recapture(_ preview: QuickAccessPreviewState) {
        guard canCapture, !preview.isEditing, let retake = preview.retake else { return }
        guard library.items.contains(where: { $0.id == preview.item.id && $0.filename == preview.item.filename }) else {
            closeQuickPanelsForItem(preview.item.id)
            fail(LibraryError.missingFile)
            showWorkspace()
            return
        }
        do {
            var edits: EditorSnapshot?
            if preview.item.editableProjectVersion != nil {
                let document = try preview.prepareDocument(using: library, preferences: EditorPreferences(defaults: .standard))
                guard CGSize(width: document.base.width, height: document.base.height) == retake.region.pixelRect.size
                else { throw EditorProjectError.invalidData }
                edits = document.state
            }
            // A black bar may no longer cover the same text. Always review the
            // new image before copying when reusing edits, even for ordinary shots.
            beginCapture(.area, delay: captureDelay, purpose: retake.forSharing || edits != nil ? .sharing : .standard,
                         target: .fixed(retake.region), edits: edits)
        } catch { fail(error); showWorkspace() }
    }

    private func beginCapture(_ mode: CaptureMode, delay: Double, purpose: CapturePurpose,
                              target: AreaTarget, edits: EditorSnapshot? = nil) {
        guard canCapture else { return }
        isBusy = true
        hideWorkspace()
        Task {
            defer { isBusy = false }
            do {
                let result = try await captureService.captureFile(mode, delay: delay, target: target, purpose: purpose)
                privacy.refresh()
                if let result {
                    let item = try storeCapturedFile(result.url, title: Self.captureTitle(), protectedSource: purpose == .sharing)
                    if mode == .area, purpose != .textRecognition, let region = result.region {
                        lastArea = AreaRetake(itemID: item.id, region: region, forSharing: purpose == .sharing)
                    }
                    selectedID = item.id
                    restoreAfterCapture(false)
                    captureFinished(item, purpose: purpose, edits: edits)
                } else { restoreAfterCapture(true) }
            } catch { restoreAfterCapture(true); fail(error); showWorkspace() }
        }
    }

    /// Keep the completed capture recoverable until both the media and metadata persist.
    @discardableResult
    func storeCapturedFile(_ url: URL, title: String, protectedSource: Bool = false) throws -> CaptureItem {
        let item: CaptureItem
        do { item = try library.add(file: url, title: title, protectedSource: protectedSource) }
        catch { throw CaptureStorageError(recoveryURL: url, underlyingError: error) }
        try? FileManager.default.removeItem(at: url)
        return item
    }

    func retake(for item: CaptureItem) -> AreaRetake? { lastArea?.itemID == item.id ? lastArea : nil }

    func captureFinished(_ item: CaptureItem, purpose: CapturePurpose, edits: EditorSnapshot? = nil) {
        switch purpose {
        case .sharing:
            edit(item, forSharing: true, edits: edits)
        case .textRecognition:
            recognize(item)
        case .standard:
            if autoCopy && item.kind == .image { copy(item, feedback: false) }
            if showQuickAccess { showQuickPanel(item, retake(for: item)) }
            else {
                if section == .home { section = .all }
                showWorkspace()
                notify(L("ライブラリに保存しました"))
            }
        }
    }

    func importFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .movie]
        panel.allowsMultipleSelection = true
        panel.prompt = L("読み込む")
        guard panel.runModal() == .OK else { return }
        importURLs(panel.urls)
    }

    func importURLs(_ urls: [URL]) {
        for url in urls {
            do { let item = try library.add(file: url); selectedID = item.id }
            catch { fail(error) }
        }
        section = .all
    }

    func pasteImage() {
        guard let data = readImageToImport(), let image = NSImage(data: data) else {
            notify(L("コピー元と画像を確認できません。一時履歴ではパネルから編集できます。"))
            return
        }
        do {
            let item = try library.add(image: image, title: L("ペーストした画像"))
            selectedID = item.id
            if section == .home { section = .all }
        }
        catch { fail(error) }
    }

    func edit(_ item: CaptureItem, forSharing: Bool = false, edits: EditorSnapshot? = nil) {
        guard let item = library.items.first(where: { $0.id == item.id }) else {
            closeQuickPanelsForItem(item.id)
            showWorkspace()
            fail(LibraryError.missingFile)
            return
        }
        guard item.kind == .image else {
            NSWorkspace.shared.open(library.url(for: item)); return
        }
        let sharing = forSharing || item.isProtectedSource == true
        let preview = activeEditorPreviews.values.first(where: { $0.canResume(item) }) ??
            (sharing ? QuickAccessPreviewState(item: item, retake: retake(for: item)) : previewForEditing(item))
        let document: EditorDocument
        do { document = try preview.prepareDocument(using: library, preferences: EditorPreferences(defaults: .standard)) }
        catch { showWorkspace(); fail(error); return }
        presentEditor(document, preview: preview, forSharing: sharing, inheritedEdits: edits)
    }

    // Keep a pasted image in memory until the user makes an edit. Only the
    // established autosave/completion path may create a library entry.
    func editCopiedImage(_ data: Data) throws {
        guard let image = NSImage(data: data) else { throw LibraryError.invalidImage }
        let item = CaptureItem(id: UUID(), title: L("コピーした画像"), filename: "", kind: .image, createdAt: Date(),
                               width: Int(image.size.width), height: Int(image.size.height),
                               byteCount: Int64(data.count), isFavorite: false, isProtectedSource: true)
        let preview = QuickAccessPreviewState(item: item)
        guard let document = preview.prepareDocument(image: image, preferences: EditorPreferences(defaults: .standard))
        else { throw LibraryError.invalidImage }
        presentEditor(document, preview: preview, forSharing: true)
    }

    func resumeEditor() -> Bool {
        if let session = lastEditSession, EditorWindow.resume(session) { return true }
        if let session = activeEditorPreviews.keys.first, EditorWindow.resume(session) { return true }
        guard let item = library.items.first(where: { $0.id == lastEditedItemID }) ??
                library.items.first(where: { $0.isDraft == true }) else { return false }
        edit(item)
        return true
    }

    private func presentEditor(_ document: EditorDocument, preview: QuickAccessPreviewState, forSharing: Bool,
                               inheritedEdits: EditorSnapshot? = nil) {
        willEditImage()
        lastEditSession = preview.sessionID
        activeEditorPreviews[preview.sessionID] = preview
        preview.isEditing = true
        refreshQuickPanels()
        EditorWindow.open(sessionID: preview.sessionID, document: document, title: preview.originalItem.title,
                          forSharing: forSharing, inheritedEdits: inheritedEdits, onSave: { [weak self] edited in
            guard let self else { throw LibraryError.missingFile }
            try self.saveEditedImage(edited, original: preview.originalItem, document: document, updating: preview)
        }, onAutosave: { [weak self] edited in
            guard let self else { throw LibraryError.missingFile }
            try self.autosaveEditedImage(edited, document: document, updating: preview)
        }, onClose: { [weak self] in
            self?.activeEditorPreviews.removeValue(forKey: preview.sessionID)
            preview.isEditing = false
            if self?.lastEditSession == preview.sessionID { self?.lastEditedItemID = preview.item.id }
            if forSharing, preview.item.editableProjectVersion != nil, preview.item.availableToPastePanel {
                self?.showQuickPanel(preview.item, preview.retake)
            }
            self?.refreshQuickPanels()
        })
    }

    @discardableResult
    func saveEditedImage(_ image: NSImage, original: CaptureItem, document: EditorDocument,
                         updating preview: QuickAccessPreviewState? = nil) throws -> CaptureItem {
        let sourceTitle = preview?.sourceTitle ?? original.title
        let project = try EditorProject(document: document, sourceTitle: sourceTitle)
        let saved: CaptureItem
        if let preview, preview.item.isDraft == true {
            let draft = try library.saveDraft(image: image, project: project, title: L("%@ — 編集中", sourceTitle),
                                              replacing: preview.item.id, protectedSource: original.isProtectedSource == true)
            // If promotion fails, the latest saved draft remains recoverable and retryable.
            preview.replace(sourceID: preview.item.id, with: draft)
            saved = try library.finalizeDraft(draft.id, title: L("%@ — 編集済み", sourceTitle))
        } else {
            saved = try library.add(image: image, project: project, title: L("%@ — 編集済み", sourceTitle))
        }
        selectedID = saved.id
        preview?.replace(sourceID: original.id, with: saved)
        notify(L("編集した画像を保存しました"))
        return saved
    }

    @discardableResult
    func autosaveEditedImage(_ image: NSImage, document: EditorDocument,
                            updating preview: QuickAccessPreviewState) throws -> CaptureItem {
        let current = preview.item
        let project = try EditorProject(document: document, sourceTitle: preview.sourceTitle, snapshot: document.autosaveSnapshot)
        let draft = try library.saveDraft(image: image, project: project, title: L("%@ — 編集中", preview.sourceTitle),
                                         replacing: current.isDraft == true ? current.id : nil,
                                         protectedSource: preview.originalItem.isProtectedSource == true)
        preview.replace(sourceID: current.id, with: draft)
        if selectedID == nil || selectedID == current.id { selectedID = draft.id }
        return draft
    }

    func copy(_ item: CaptureItem, feedback: Bool = true) {
        guard item.isProtectedSource != true else { return }
        let pasteboard = capturePasteboard
        if item.kind == .image, let image = NSImage(contentsOf: library.url(for: item)) {
            pasteboard.clearContents(); pasteboard.writeObjects([image])
        } else {
            pasteboard.clearContents(); pasteboard.writeObjects([library.url(for: item) as NSURL])
        }
        didCopy()
        if feedback { notify(L("コピーしました")) }
    }

    func export(_ item: CaptureItem) {
        guard item.isProtectedSource != true else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = item.title.replacingOccurrences(of: "/", with: "-") + "." + library.url(for: item).pathExtension
        panel.allowedContentTypes = item.kind == .image ? [.png] : [.mpeg4Movie, .quickTimeMovie]
        panel.prompt = L("書き出す")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            // Autosave may rotate a draft's files while the save panel is open.
            guard let current = library.items.first(where: { $0.id == item.id }) else { throw LibraryError.missingFile }
            let source = library.url(for: current)
            guard source.standardizedFileURL != url.standardizedFileURL else { return }
            // Atomic write preserves the old file if reading or writing fails.
            try Data(contentsOf: source).write(to: url, options: .atomic)
            notify(L("書き出しました"))
        } catch { fail(error) }
    }

    func pin(_ item: CaptureItem) {
        guard item.isProtectedSource != true else { return }
        guard let image = NSImage(contentsOf: library.url(for: item)) else { return }
        showPin(image)
    }

    func favorite(_ item: CaptureItem) { do { try library.toggleFavorite(item.id) } catch { fail(error) } }
    func reveal(_ item: CaptureItem) { NSWorkspace.shared.activateFileViewerSelecting([library.url(for: item)]) }
    func delete(_ item: CaptureItem) {
        if activeEditorPreviews.values.contains(where: { $0.item.id == item.id && $0.item.isDraft == true }) {
            issue = WorkspaceIssue(message: L("この下書きは編集中です。編集画面を閉じるか「完了」を押してから削除してください。"))
            return
        }
        let alert = NSAlert()
        alert.messageText = L("このキャプチャを削除しますか？")
        alert.informativeText = L("ライブラリ内のファイルを削除します。書き出したファイルは残ります。")
        alert.addButton(withTitle: L("削除")); alert.addButton(withTitle: L("キャンセル"))
        alert.alertStyle = .warning
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try library.delete(item.id)
            if lastArea?.itemID == item.id { lastArea = nil }
            closeQuickPanelsForItem(item.id)
            if selectedID == item.id { selectedID = nil }
        }
        catch { fail(error) }
    }

    func recognize(_ item: CaptureItem) {
        guard item.isProtectedSource != true, item.kind == .image,
              let image = NSImage(contentsOf: library.url(for: item)) else { return }
        Task {
            do {
                let text = try await ImageServices.recognizeText(in: image)
                showWorkspace()
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { notify(L("文字を検出できませんでした")); return }
                showRecognizedText(text)
            } catch { fail(error); showWorkspace() }
        }
    }

    func startRecording() {
        guard !isBusy, !recorder.isRecording, !recorder.isFinishing, !scrollingActive else { return }
        isBusy = true
        hideWorkspace()
        Task {
            do {
                try await Task.sleep(nanoseconds: 300_000_000)
                try await recorder.start(includeAudio: recordAudio)
                restoreAfterCapture(true)
                showRecordingPanel()
            } catch { restoreAfterCapture(true); fail(error); showWorkspace() }
            isBusy = false
        }
    }

    func stopRecording() {
        guard recorder.isRecording, !recorder.isFinishing else { return }
        Task {
            do {
                if let url = try await recorder.stop() {
                    let item = try storeCapturedFile(url, title: L("画面録画 %@", Self.captureTitle()))
                    selectedID = item.id
                    if section == .home { section = .videos }
                    closeActivityPanels(); showWorkspace(); notify(L("録画を保存しました"))
                }
            } catch { closeActivityPanels(); fail(error); showWorkspace() }
        }
    }

    func startScrolling() {
        guard !isBusy, !recorder.isRecording, !recorder.isFinishing, !scrollingActive else { return }
        scrollingError = nil
        scrollingActive = true
        hideWorkspace(); restoreAfterCapture(false); showScrollPanel()
    }

    func addScrollFrame(replacingLast: Bool = false) {
        guard scrollingActive, !isBusy, !replacingLast || !scrollingFrames.isEmpty else { return }
        isBusy = true
        scrollingError = nil
        hideWorkspace()
        Task {
            do {
                let target = scrollingRegion.map(AreaTarget.fixed) ?? .select(previous: nil)
                if let capture = try await captureService.captureFile(.area, delay: 0, target: target, purpose: .standard),
                   let region = capture.region {
                    try await acceptScrollFrame(file: capture.url, region: region, replacingLast: replacingLast)
                }
            } catch { scrollingError = WorkspaceIssue(error) }
            restoreAfterCapture(false)
            isBusy = false; showScrollPanel()
        }
    }

    /// The previous frame and its temporary file remain available until the replacement passes validation.
    func acceptScrollFrame(file: URL, region: CaptureRegion, replacingLast: Bool) async throws {
        let kept = replacingLast ? scrollingFrames.dropLast() : scrollingFrames[...]
        let previous = kept.last
        let count = kept.count + 1
        do {
            let (frame, seam) = try await Task.detached(priority: .userInitiated) {
                try ImageServices.prepareScrollFrame(file: file, after: previous, count: count)
            }.value
            if replacingLast, let replaced = scrollingFrames.popLast() {
                try? FileManager.default.removeItem(at: replaced.file)
            }
            scrollingRegion = region
            scrollingFrames.append(frame)
            scrollingSeam = seam
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    func finishScrolling() {
        guard !scrollingFrames.isEmpty, !isBusy else { return }
        isBusy = true
        scrollingError = nil
        let frames = scrollingFrames.map(\.image)
        Task {
            do {
                let image = try await Task.detached(priority: .userInitiated) { try ImageServices.stitch(frames) }.value
                let item = try library.add(image: image, title: L("スクロールキャプチャ %@", Self.captureTitle()))
                clearScrollSession()
                closeActivityPanels(); showWorkspace()
                selectedID = item.id; edit(item)
            } catch { scrollingError = WorkspaceIssue(error); showScrollPanel() }
            isBusy = false
        }
    }

    func cancelScrolling() {
        guard !isBusy else { return }
        clearScrollSession()
        closeActivityPanels(); showWorkspace()
    }

    private func clearScrollSession() {
        for frame in scrollingFrames { try? FileManager.default.removeItem(at: frame.file) }
        scrollingFrames.removeAll()
        scrollingSeam = nil
        scrollingRegion = nil
        scrollingError = nil
        scrollingActive = false
    }

    func notify(_ text: String) {
        toast = text
        Task { try? await Task.sleep(nanoseconds: 2_800_000_000); if toast == text { toast = nil } }
    }
    func fail(_ error: Error) {
        issue = WorkspaceIssue(error)
        if issue?.needsScreenAccess == true { privacy.refresh() }
    }
    static func captureTitle() -> String {
        let formatter = DateFormatter(); formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return formatter.string(from: Date())
    }
}
