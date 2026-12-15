import AppKit
import Combine
import CryptoKit

/// A path can point to a different folder after moving a directory or
/// changing iCloud accounts. Never publish plaintext to a replacement.
struct SnippetFolderID: Codable, Equatable {
    let volume: String?
    let inode: UInt64
    let created: Date?

    init(_ folder: URL) throws {
        let manager = FileManager.default
        guard folder.isFileURL,
              let info = try? manager.attributesOfItem(atPath: folder.path),
              info[.type] as? FileAttributeType == .typeDirectory,
              let number = info[.systemFileNumber] as? NSNumber,
              manager.isReadableFile(atPath: folder.path), manager.isWritableFile(atPath: folder.path)
        else { throw SnippetError.missingFolder }
        inode = number.uint64Value
        created = info[.creationDate] as? Date
        volume = try URL(fileURLWithPath: folder.path).resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
    }
}

/// Each Mac owns a separate file in a user-selected iCloud Drive folder.
/// Files contain only the book. Folder paths, clipboard history and rendered
/// field values are never part of the exchange format.
struct SnippetSync {
    let folder: URL
    let deviceID: UUID
    var expectedFolder: SnippetFolderID? = nil
    private let prefix = "HSShot-Snippets-"

    func exchange(_ local: SnippetBook) throws -> SnippetBook {
        let identity = try SnippetFolderID(folder)
        if let expectedFolder, identity != expectedFolder { throw SnippetError.missingFolder }
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let destination = folder.appendingPathComponent(prefix + deviceID.uuidString + ".json")
        var merged = local
        var own: SnippetBook?
        for file in files {
            try Task.checkCancellation()
            let name = file.lastPathComponent
            if name.hasPrefix("." + prefix), name.hasSuffix(".json.icloud") {
                let target = folder.appendingPathComponent(String(name.dropFirst().dropLast(7)))
                try FileManager.default.startDownloadingUbiquitousItem(at: target)
                throw SnippetError.downloading
            }
            guard name.hasPrefix(prefix), file.pathExtension == "json" else { continue }
            let info = try file.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey, .ubiquitousItemHasUnresolvedConflictsKey])
            if info.ubiquitousItemHasUnresolvedConflicts == true { throw SnippetError.conflict }
            if let status = info.ubiquitousItemDownloadingStatus, status != .current {
                try FileManager.default.startDownloadingUbiquitousItem(at: file)
                throw SnippetError.downloading
            }
            let book = try Self.coordinatedRead(file)
            try merged.merge(book)
            if name == destination.lastPathComponent { own = book }
        }
        guard try SnippetFolderID(folder) == identity else { throw SnippetError.missingFolder }
        if merged != own {
            let data = try merged.encoded()
            try Task.checkCancellation()
            // Recheck the device's file under coordination before replacing:
            // a restored Mac may have a copy of this same installation ID.
            var coordinationError: NSError?
            var writeError: Error?
            NSFileCoordinator().coordinate(writingItemAt: destination, options: .forReplacing,
                                           error: &coordinationError) { url in
                do {
                    guard try SnippetFolderID(folder) == identity else { throw SnippetError.missingFolder }
                    if FileManager.default.fileExists(atPath: url.path) {
                        guard try SnippetBook.read(url) == own else { throw SnippetError.conflict }
                    } else if own != nil { throw SnippetError.conflict }
                    try Task.checkCancellation()
                    try data.write(to: url, options: .atomic)
                } catch { writeError = error }
            }
            if let coordinationError { throw coordinationError }
            if let writeError { throw writeError }
        }
        return merged
    }

    static func coordinatedRead(_ file: URL) throws -> SnippetBook {
        var coordinationError: NSError?
        var result: Result<SnippetBook, Error>?
        NSFileCoordinator().coordinate(readingItemAt: file, options: .withoutChanges, error: &coordinationError) { url in
            result = Result { try SnippetBook.read(url) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw SnippetError.invalidFile(file.lastPathComponent) }
        return try result.get()
    }
}

@MainActor
final class SnippetStore: ObservableObject {
    private struct State: Codable {
        var book = SnippetBook()
        var deviceID = UUID()
        var folder: URL?
        var folderID: SnippetFolderID?
    }

    private let vault: LocalVault
    private let filename = "snippets.bin"
    private var lastWrite: SHA256.Digest?
    @Published private var state = State()
    @Published private(set) var ready = false
    @Published private(set) var syncing = false
    @Published private(set) var lastSync: Date?
    @Published var draft: Snippet?
    @Published var errorDetails: (() -> String)?
    @Published var syncErrorDetails: (() -> String)?
    var errorMessage: String? { errorDetails?() }
    var syncErrorMessage: String? { syncErrorDetails?() }
    private var timer: Timer?
    private var operation: Task<SnippetBook, Error>?
    private var generation = UUID()
    private var pending = false

    var book: SnippetBook { state.book }
    var syncFolder: URL? { state.folder }

    init(vault: LocalVault? = nil) {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HS Shot/Snippets", isDirectory: true)
        self.vault = vault ?? LocalVault(directory: directory)
    }

    func start() {
        guard !ready else { return }
        do {
            if let latest = try changedState() {
                state = latest.value
                lastWrite = latest.digest
            }
            ready = true
            errorDetails = nil
            scheduleSync()
        } catch { errorDetails = { SnippetError.unavailable.localizedDescription } }
    }

    func stop() {
        cancelSync()
        ready = false
        lastWrite = nil
        lastSync = nil
        draft = nil
        state = State()
    }

    private func changedState() throws -> (value: State, digest: SHA256.Digest)? {
        guard let data = try vault.read(filename) else {
            if lastWrite != nil { throw SnippetError.unavailable }
            return nil
        }
        let digest = SHA256.hash(data: data)
        guard digest != lastWrite else { return nil }
        let value = try JSONDecoder().decode(State.self, from: data)
        try value.book.validate()
        return (value, digest)
    }

    /// Check the last committed version before an explicit export, copy, or
    /// timer-triggered sync. A second instance may have turned off sync.
    func refresh() throws {
        guard ready else { throw SnippetError.unavailable }
        guard let latest = try changedState() else { return }
        let changed = latest.value.folder != state.folder || latest.value.folderID != state.folderID
        state = latest.value
        lastWrite = latest.digest
        if changed {
            cancelSync()
            lastSync = nil
            scheduleSync()
        }
    }

    /// The user confirms the name and destination before copying any
    /// potentially temporary item into persistent (possibly synced) storage.
    func add(_ item: ClipItem) {
        guard ready else { errorDetails = { SnippetError.unavailable.localizedDescription }; return }
        guard draft == nil else { errorDetails = { L("編集中のスニペットを保存またはキャンセルしてください。") }; return }
        switch item.kind {
        case .image:
            draft = Snippet(kind: .image, title: L("画像"), imageData: item.imageData)
        case .files:
            errorDetails = { L("ファイルの登録には画像を選んでください。") }
        case .color, .text, .url:
            draft = Snippet(kind: .text, title: String(item.title.prefix(60)), body: item.text)
        }
    }

    private func commit(_ revised: State) throws {
        guard ready else { throw SnippetError.unavailable }
        var next = revised
        var coordinationError: NSError?
        var failure: Error?
        let url = vault.directory.appendingPathComponent(filename)
        // Multiple running builds may share the local vault. Rebase the
        // pending change on a newer encrypted file inside the write lock.
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forMerging, error: &coordinationError) { _ in
            do {
                if let latest = try changedState()?.value {
                    guard latest.folder == state.folder, latest.folderID == state.folderID else {
                        throw SnippetError.syncSettingsChanged
                    }
                    var combined = latest.book
                    try combined.merge(next.book)
                    next.book = combined
                    next.deviceID = latest.deviceID
                }
                let data = try JSONEncoder().encode(next)
                guard data.count <= SnippetBook.sizeLimit, next.book.entries.count <= 5_000 else { throw SnippetError.tooLarge }
                try vault.write(data, name: filename)
                lastWrite = SHA256.hash(data: data)
            } catch { failure = error }
        }
        if let coordinationError { throw coordinationError }
        if let failure {
            if case SnippetError.syncSettingsChanged = failure { try refresh() }
            throw failure
        }
        state = next
    }

    private func modify(_ change: (inout SnippetBook) throws -> Void) throws {
        var revised = state
        try change(&revised.book)
        try commit(revised)
        launchSync()
    }

    func save(_ snippet: Snippet) throws {
        try modify { try $0.save(snippet) }
    }

    func remove(_ id: UUID) throws {
        try modify { $0.remove(id) }
    }

    func changeFolder(_ old: String?, to name: String) throws {
        try modify { try $0.changeFolder(old, to: name) }
    }

    func importBook(from url: URL) throws {
        let incoming = try SnippetSync.coordinatedRead(url)
        try modify { try $0.merge(incoming, importing: true) }
    }

    func exportBook(to url: URL) throws {
        try refresh()
        try book.encoded(exporting: true).write(to: url, options: .atomic)
    }

    func setSyncFolder(_ folder: URL?) throws {
        var revised = state
        revised.folderID = try folder.map(SnippetFolderID.init)
        revised.folder = folder
        try commit(revised)
        cancelSync()
        lastSync = nil
        scheduleSync()
    }

    private func cancelSync() {
        generation = UUID()
        timer?.invalidate()
        timer = nil
        operation?.cancel()
        operation = nil
        syncing = false
        pending = false
        syncErrorDetails = nil
    }

    private func scheduleSync() {
        guard syncFolder != nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sync() }
        }
        launchSync()
    }

    func sync() {
        let token = generation
        do {
            try refresh()
            if generation == token { launchSync() }
        } catch { syncErrorDetails = { L("同期できません。 ") + error.localizedDescription } }
    }

    private func launchSync() {
        guard ready, let folder = syncFolder else { return }
        guard state.folderID != nil else { syncErrorDetails = { SnippetError.missingFolder.localizedDescription }; return }
        guard !syncing else { pending = true; return }
        syncing = true
        let service = SnippetSync(folder: folder, deviceID: state.deviceID, expectedFolder: state.folderID)
        let snapshot = book
        let token = generation
        let task = Task.detached(priority: .utility) { try service.exchange(snapshot) }
        operation = task
        Task { [weak self] in
            let result = await task.result
            guard let self, self.generation == token else { return }
            do {
                var revised = self.state
                // A local edit might have occurred during the file operation.
                try revised.book.merge(result.get())
                if revised.book != self.book { try self.commit(revised) }
                self.lastSync = Date()
                self.syncErrorDetails = nil
            } catch {
                guard self.generation == token else { return }
                self.syncErrorDetails = { L("同期できません。 ") + error.localizedDescription }
            }
            self.syncing = false
            self.operation = nil
            if self.pending {
                self.pending = false
                self.sync()
            }
        }
    }
}
