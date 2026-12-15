import AppKit
import Combine

@MainActor final class ClipboardStore: ObservableObject {
    typealias Recognizer = @Sendable (Data) async throws -> String
    typealias ImageDecoder = @Sendable (Data) async -> ClipItem?

    @Published private(set) var items: [ClipItem] = []
    @Published var errorDetails: (() -> String)?
    var errorMessage: String? { errorDetails?() }
    @Published var enabled = false {
        didSet {
            guard running, enabled != oldValue else { return }
            defaults.set(enabled, forKey: "clipboard.enabled")
            resetMonitoring()
        }
    }
    @Published var temporary = false {
        didSet {
            guard running, temporary != oldValue else { return }
            defaults.set(temporary, forKey: "clipboard.temporary")
            ignoreCurrentChange()
            openCollection()
        }
    }
    @Published var maxCount = 100 {
        didSet {
            guard running, maxCount != oldValue else { return }
            if !(1...1000).contains(maxCount) { maxCount = min(1000, max(1, maxCount)) }
            defaults.set(maxCount, forKey: "clipboard.maxCount")
            expire()
        }
    }
    @Published var retentionDays = 30 {
        didSet {
            guard running, retentionDays != oldValue else { return }
            if !(1...365).contains(retentionDays) { retentionDays = min(365, max(1, retentionDays)) }
            defaults.set(retentionDays, forKey: "clipboard.retentionDays")
            expire()
        }
    }
    @Published var excludedApps = "" {
        didSet {
            guard running, excludedApps != oldValue else { return }
            defaults.set(excludedApps, forKey: "clipboard.excludedApps")
            if let knownSource, !privacy.allows(knownSource), lastCount == board.changeCount {
                ignoreCurrentChange()
            }
            resetMonitoring()
        }
    }

    private let archive: ClipboardArchive
    private let injectedDefaults: UserDefaults?
    private let injectedBoard: NSPasteboard?
    private let currentSource: () -> String?
    private let decodeImage: ImageDecoder
    private let recognize: Recognizer
    private var defaults: UserDefaults { injectedDefaults ?? .standard }
    private var board: NSPasteboard { injectedBoard ?? .general }
    private var privacy: ClipboardPrivacy { ClipboardPrivacy(excludedApps: excludedApps) }
    private var running = false
    private var available = false
    private var sampler: Timer?
    private var activationObserver: NSObjectProtocol?
    private var expiry: Timer?
    private var lastCount: Int?
    private var ignoredCount: Int?
    private var lastFrontmost: String?
    private var knownSource: String?
    private var monitoringID = UUID()
    private struct PendingImage {
        let data: Data
        let date: Date
        let source: String
    }
    private var pendingImages: [PendingImage] = []
    private var conversion: Task<Void, Never>?
    private var indexing: Task<Void, Never>?
    private var failedOCR = Set<UUID>()

    init(vault: LocalVault? = nil, defaults: UserDefaults? = nil, pasteboard: NSPasteboard? = nil,
         currentSource: @escaping () -> String? = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier },
         decodeImage: @escaping ImageDecoder = { ClipboardPayload.image($0).decoded() },
         recognize: @escaping Recognizer = { data in
             guard let image = NSImage(data: data) else { throw LibraryError.invalidImage }
             return try await ImageServices.recognizeText(in: image)
         }) {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HS Shot/Clipboard", isDirectory: true)
        archive = ClipboardArchive(vault: vault ?? LocalVault(directory: directory))
        injectedDefaults = defaults
        injectedBoard = pasteboard
        self.currentSource = currentSource
        self.decodeImage = decodeImage
        self.recognize = recognize
    }

    func start() {
        guard !running else { return }
        enabled = defaults.bool(forKey: "clipboard.enabled")
        temporary = defaults.bool(forKey: "clipboard.temporary")
        excludedApps = defaults.string(forKey: "clipboard.excludedApps") ?? ""
        maxCount = min(1000, max(1, defaults.object(forKey: "clipboard.maxCount") as? Int ?? 100))
        retentionDays = min(365, max(1, defaults.object(forKey: "clipboard.retentionDays") as? Int ?? 30))
        running = true
        openCollection()
        expiry = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.expire() }
        }
    }

    func stop() {
        running = false
        available = false
        resetMonitoring()
        expiry?.invalidate()
        expiry = nil
        indexing?.cancel()
        indexing = nil
        items = []
    }

    private func openCollection() {
        indexing?.cancel()
        indexing = nil
        failedOCR.removeAll()
        items = []
        available = false
        errorDetails = nil
        do {
            // Entering temporary mode unloads the entire normal collection.
            // No temporary object, even a pin or OCR result, goes to disk.
            if !temporary { items = try archive.load() }
            available = true
            expire()
            scheduleOCR()
        } catch {
            // Never overwrite an inaccessible archive with a new empty history.
            errorDetails = { L("コピー履歴を開けません。記録を停止しました。%@", error.localizedDescription) }
        }
        resetMonitoring()
    }

    private func resetMonitoring() {
        monitoringID = UUID()
        sampler?.invalidate()
        sampler = nil
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
            self.activationObserver = nil
        }
        conversion?.cancel()
        conversion = nil
        pendingImages.removeAll()
        lastCount = nil
        knownSource = nil
        lastFrontmost = nil
        guard running, available, enabled else { return }
        // Enabling is prospective. Never ingest a pre-existing clipboard.
        lastCount = board.changeCount
        lastFrontmost = currentSource()
        if injectedBoard == nil {
            activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                MainActor.assumeIsolated { self?.foregroundChanged(to: app?.bundleIdentifier) }
            }
        }
        sampler = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
    }

    var knownSourceBundleID: String? {
        guard let knownSource, privacy.allows(knownSource), lastCount == board.changeCount else { return nil }
        return knownSource
    }

    func ignoreCurrentChange() {
        ignoredCount = board.changeCount
        lastCount = ignoredCount
        knownSource = nil
    }

    /// An explicit invocation can inspect a fresh copy without collecting it.
    /// With no known frontmost app, require declared pasteboard source metadata.
    func readCurrent(sourceBundleID: String?) -> ClipItem? {
        guard running, available else { return nil }
        let session = monitoringID
        let foreground = currentSource()
        let count = board.changeCount
        guard ignoredCount != count, sourceBundleID == nil || privacy.allows(sourceBundleID),
              let (payload, source) = privacy.read(board, source: knownSourceBundleID ?? sourceBundleID),
              session == monitoringID, privacy.allows(source), var item = payload.decoded(),
              ignoredCount != count, board.changeCount == count, currentSource() == foreground else { return nil }
        item.temporary = temporary
        return item
    }

    func poll() {
        guard running, available, enabled else { return }
        foregroundChanged(to: currentSource())
    }

    /// Sample on activation as well as timer ticks. A copy first noticed
    /// during an app switch belongs to the outgoing app, not its recipient.
    func foregroundChanged(to foreground: String?) {
        guard running, available, enabled else { return }
        let previous = lastFrontmost
        lastFrontmost = foreground
        let count = board.changeCount
        guard count != lastCount else { return }
        lastCount = count
        knownSource = nil
        let session = monitoringID
        guard count != ignoredCount, privacy.allows(previous), privacy.allows(foreground),
              currentSource() == foreground else {
            ignoredCount = count
            return
        }
        if #available(macOS 15.4, *), board.accessBehavior == .alwaysDeny {
            errorDetails = { L("クリップボードへのアクセスが拒否されています。システム設定で許可してください。") }
            ignoredCount = count
            return
        }
        // Reading a promised type or showing a system permission prompt can
        // run the event loop. Recheck the entire observation after that read.
        guard let (payload, source) = privacy.read(board, source: previous),
              session == monitoringID, lastCount == count, board.changeCount == count,
              ignoredCount != count, lastFrontmost == foreground, currentSource() == foreground else {
            if session == monitoringID, lastCount == count { ignoredCount = count }
            return
        }
        knownSource = source
        switch payload {
        case .ready(let item): insert(item)
        case .image(let data):
            // Keep polling while one image is converted. Count the in-flight
            // image too, so a burst of large TIFFs cannot grow without bound.
            guard pendingImages.count < 8,
                  pendingImages.reduce(data.count, { $0 + $1.data.count }) <= 128 * 1024 * 1024 else {
                errorDetails = { L("処理中の画像が多いため、今回の画像は記録できませんでした。") }
                return
            }
            pendingImages.append(PendingImage(data: data, date: Date(), source: source))
            convertPendingImages()
        }
    }

    private func convertPendingImages() {
        guard conversion == nil else { return }
        conversion = Task(priority: .utility) { [weak self, monitoringID, decodeImage] in
            while !Task.isCancelled, let pending = self?.pendingImages.first {
                let item = await decodeImage(pending.data)
                guard !Task.isCancelled, let self, self.monitoringID == monitoringID else { return }
                self.pendingImages.removeFirst()
                if var item, self.privacy.allows(pending.source) {
                    item.createdAt = pending.date
                    self.insert(item)
                }
            }
            if self?.monitoringID == monitoringID { self?.conversion = nil }
        }
    }

    func insert(_ item: ClipItem) {
        guard running, available, temporary || !item.temporary else { return }
        guard item.storageSize <= 16 * 1024 * 1024 else {
            errorDetails = { L("16 MBを超える項目は履歴に保存できません。") }
            return
        }
        var next = items
        var added = item
        if let existing = next.firstIndex(where: { $0.hasSameContent(as: item) }) {
            added = next.remove(at: existing)
            added.createdAt = max(added.createdAt, item.createdAt)
        } else if next.contains(where: { $0.id == item.id }) {
            // An edited payload must have its own identity and fresh OCR.
            added = ClipItem(kind: item.kind, text: item.text, imageData: item.imageData, files: item.files)
        }
        added.temporary = temporary
        next.insert(added, at: 0)
        commit(retained(next))
    }

    func togglePin(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        var next = items
        next[index].pinned.toggle()
        let pins = next.filter(\.pinned)
        guard pins.count <= 100, pins.reduce(0, { $0 + $1.storageSize }) <= 96 * 1024 * 1024 else {
            errorDetails = { L("ピン留めは100件、合計96 MBまでです。") }
            return
        }
        commit(retained(next))
    }

    func remove(_ ids: Set<UUID>) {
        commit(items.filter { !ids.contains($0.id) })
    }

    func clearUnpinned() {
        resetMonitoring()
        commit(items.filter(\.pinned))
    }

    private func retained(_ candidates: [ClipItem]) -> [ClipItem] {
        let cutoff = Date().addingTimeInterval(-Double(retentionDays) * 86_400)
        let newest = candidates.sorted { $0.createdAt > $1.createdAt }
        var result = newest.filter(\.pinned)
        var remaining = maxCount
        var bytes = 96 * 1024 * 1024
        for item in newest where !item.pinned && item.createdAt >= cutoff {
            bytes -= item.storageSize
            guard remaining > 0, bytes >= 0 else { break }
            remaining -= 1
            result.append(item)
        }
        return result
    }

    private func expire() {
        let next = retained(items)
        if next.count != items.count { commit(next) }
    }

    @discardableResult private func commit(_ next: [ClipItem]) -> Bool {
        guard running, available else { return false }
        do {
            if !temporary, let error = try archive.save(next, replacing: items) {
                errorDetails = { L("不要な暗号化ファイルの削除に失敗しました。%@", error.localizedDescription) }
            }
            items = next
            failedOCR.formIntersection(next.map(\.id))
            scheduleOCR()
            return true
        } catch {
            errorDetails = { L("コピー履歴を保存できません。%@", error.localizedDescription) }
            return false
        }
    }

    private func nextImage() -> (UUID, Data)? {
        guard let item = items.first(where: {
            $0.kind == .image && !$0.indexed && $0.imageData != nil && !failedOCR.contains($0.id)
        }), let data = item.imageData else { return nil }
        return (item.id, data)
    }

    private func scheduleOCR() {
        guard indexing == nil, nextImage() != nil else { return }
        indexing = Task(priority: .utility) { [weak self, recognize] in
            while !Task.isCancelled, let (id, data) = self?.nextImage() {
                let text = try? await recognize(data)
                guard !Task.isCancelled, let self else { return }
                guard let index = self.items.firstIndex(where: { $0.id == id && $0.imageData == data && !$0.indexed }) else { continue }
                guard let text else { self.failedOCR.insert(id); continue }
                var next = self.items
                next[index].ocr = String(text.prefix(32_768))
                next[index].indexed = true
                if !self.commit(next) { self.failedOCR.insert(id) }
            }
            if !Task.isCancelled { self?.indexing = nil }
        }
    }
}
