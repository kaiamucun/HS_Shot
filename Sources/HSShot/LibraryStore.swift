import AppKit
import AVFoundation
import Combine

enum MediaKind: String, Codable { case image, video }

struct CaptureItem: Identifiable, Codable, Hashable {
    let id: UUID
    var title: String
    let filename: String
    let kind: MediaKind
    let createdAt: Date
    let width: Int
    let height: Int
    let byteCount: Int64
    var isFavorite: Bool
    var editableProjectVersion: Int? = nil
    var isDraft: Bool? = nil
    // nil means an older catalog without provenance. Never offer unknown
    // originals in the paste panel, even if their title looks innocuous.
    var isProtectedSource: Bool? = nil

    var availableToPastePanel: Bool {
        kind == .image && isDraft != true &&
            (isProtectedSource == false || (isProtectedSource == nil && editableProjectVersion != nil))
    }
}

enum LibraryError: LocalizedError {
    case invalidImage, missingFile, unsupportedFile, invalidDraft
    var errorDescription: String? {
        switch self {
        case .invalidImage: return L("画像を読み込めませんでした。")
        case .missingFile: return L("元のファイルが見つかりません。")
        case .unsupportedFile: return L("PNG・JPEGなどの画像、MP4・MOVの動画に対応しています。")
        case .invalidDraft: return L("下書きが見つからないか、すでに完了しています。履歴から開き直してください。")
        }
    }
}

final class LibraryStore: ObservableObject {
    @Published private(set) var items: [CaptureItem] = []
    @Published private var recoveryNotice: (() -> String)?
    var recoveryMessage: String? { recoveryNotice?() }
    let root: URL
    private let recovery: LibraryRecovery
    private var backup: LibraryBackup?
    private var retryBackupLoad = false
    private var indexURL: URL { root.appendingPathComponent("library.json") }
    var hasCatalog: Bool { FileManager.default.fileExists(atPath: indexURL.path) }

    init(root: URL? = nil) throws {
        self.root = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HS Shot", isDirectory: true)
        recovery = LibraryRecovery(root: self.root)
        try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
        let catalog = try readCatalog([CaptureItem].self, from: indexURL)
        if let catalog {
            items = try recovery.existing(catalog)
            do {
                try loadBackup(catalog: catalog)
            } catch {
                retryBackupLoad = true
                recoveryNotice = { L("履歴は読み込めました。バックアップを利用できません：") + error.localizedDescription }
            }
            return
        }

        try loadBackup(catalog: nil)
        let rebuilt = try recovery.supplement([], backup: backup).items
        if !rebuilt.isEmpty || backup != nil || FileManager.default.fileExists(atPath: indexURL.path) {
            // Keep the last usable backup intact during recovery. It can contain
            // metadata for files temporarily missing from a restored folder.
            try JSONEncoder().encode(rebuilt).write(to: indexURL, options: .atomic)
            items = rebuilt
            recoveryNotice = { [count = rebuilt.count] in LF("履歴を復元しました（%@件）。", count) }
        }
    }

    private func loadBackup(catalog: [CaptureItem]?) throws {
        // If a commit was interrupted, the primary determines whether its prepared
        // backup was published. Discard a pending deletion when the primary still
        // contains that item, and finish promotion when the primary already changed.
        if let pending = try readCatalog(LibraryBackup.self, from: recovery.pendingURL) {
            if catalog == nil || Set(pending.latest) == Set(catalog ?? []) {
                backup = pending
                try recovery.promotePending()
                return
            }
            // Also retire files created by an uncommitted replacement. If those
            // files survived the interruption, a media scan must not import the
            // abandoned draft generation as a second, unrelated capture.
            if let catalog, Set(pending.previous) == Set(catalog) {
                let prior = try readCatalog(LibraryBackup.self, from: recovery.backupURL)
                let retained = LibraryBackup(previous: pending.latest, next: catalog, prior: prior)
                try JSONEncoder().encode(retained).write(to: recovery.backupURL, options: .atomic)
                backup = retained
                try FileManager.default.removeItem(at: recovery.pendingURL)
                return
            }
            try FileManager.default.removeItem(at: recovery.pendingURL)
        }
        backup = try readCatalog(LibraryBackup.self, from: recovery.backupURL)
        if let catalog {
            // A restored folder may contain a backup ahead of its valid primary.
            // Reconcile it before a later mutation or another recovery attempt.
            let snapshot: LibraryBackup
            if let backup {
                guard Set(backup.latest) != Set(catalog), Set(backup.previous) == Set(catalog) else { return }
                snapshot = LibraryBackup(previous: backup.latest, next: catalog, prior: backup)
            } else {
                snapshot = LibraryBackup(previous: catalog, next: catalog, prior: nil)
            }
            try JSONEncoder().encode(snapshot).write(to: recovery.backupURL, options: .atomic)
            backup = snapshot
        }
    }

    /// Preserve malformed catalogs. A permissions or disk I/O error must stop the
    /// load rather than mistaking an inaccessible library for an empty one.
    private func readCatalog<T: Decodable>(_ type: T.Type, from url: URL) throws -> T? {
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
        do { return try JSONDecoder().decode(type, from: data) }
        catch is DecodingError {
            let prefix = url == indexURL ? "library-corrupt-" : "library-backup-corrupt-"
            let archive = root.appendingPathComponent(prefix + UUID().uuidString + ".json")
            try data.write(to: archive, options: .atomic)
            return nil
        }
    }

    @discardableResult
    func recoverMissingItems() throws -> Int {
        let restored = try recovery.supplement(items, backup: backup)
        let added = restored.items.count - items.count
        if added > 0 { try commit(restored.items) }
        recoveryNotice = { added == 0 ? L("追加で復元できる項目はありません。") : LF("%@件を履歴に復元しました。", added) }
        if restored.rebuiltPreviews > 0 {
            recoveryNotice = { [count = restored.rebuiltPreviews] in
                LF("編集データから画像を%@件再生成し、履歴を復元しました。", count)
            }
        }
        return added
    }

    func url(for item: CaptureItem) -> URL { root.appendingPathComponent(item.filename) }

    func editableProjectURL(for item: CaptureItem) -> URL {
        let stem = URL(fileURLWithPath: item.filename).deletingPathExtension().lastPathComponent
        return root.appendingPathComponent("\(stem).hsedit.json")
    }

    /// A missing marker means a legacy flat image. Marked but broken projects must never
    /// silently reopen the flattened PNG and lose their original editable annotations.
    func editableProject(for item: CaptureItem) throws -> EditorProject? {
        guard let version = item.editableProjectVersion else { return nil }
        guard version == EditorProject.currentSchemaVersion else {
            if version > EditorProject.currentSchemaVersion { throw EditorProjectError.unsupportedVersion(version) }
            throw EditorProjectError.invalidData
        }
        guard item.kind == .image, ownedMediaURL(for: item) != nil else { throw EditorProjectError.invalidData }
        let projectURL = editableProjectURL(for: item)
        guard FileManager.default.fileExists(atPath: projectURL.path) else { throw EditorProjectError.missingData }
        do {
            let attributes = try projectURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard attributes.isRegularFile == true, attributes.isSymbolicLink != true,
                  let byteCount = attributes.fileSize, byteCount <= EditorProject.maximumFileBytes else {
                throw EditorProjectError.invalidData
            }
            let data = try Data(contentsOf: projectURL)
            // Read the version before decoding the schema, so newer layouts receive the right message.
            struct Header: Decodable { let schemaVersion: Int }
            let header = try JSONDecoder().decode(Header.self, from: data)
            guard header.schemaVersion == EditorProject.currentSchemaVersion else {
                if header.schemaVersion > EditorProject.currentSchemaVersion {
                    throw EditorProjectError.unsupportedVersion(header.schemaVersion)
                }
                throw EditorProjectError.invalidData
            }
            let project = try JSONDecoder().decode(EditorProject.self, from: data)
            try project.validate()
            return project
        } catch let error as EditorProjectError { throw error }
          catch { throw EditorProjectError.invalidData }
    }

    @discardableResult func add(image: NSImage, title: String, protectedSource: Bool = false) throws -> CaptureItem {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let data = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
            throw LibraryError.invalidImage
        }
        return try persist(data: data, ext: "png", kind: .image, title: title, width: cg.width, height: cg.height,
                           protectedSource: protectedSource)
    }

    @discardableResult func add(image: NSImage, project: EditorProject, title: String) throws -> CaptureItem {
        try project.validate()
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let data = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
            throw LibraryError.invalidImage
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let projectData = try encoder.encode(project)
        guard projectData.count <= EditorProject.maximumFileBytes else { throw EditorProjectError.invalidData }
        return try persist(data: data, ext: "png", kind: .image, title: title, width: cg.width, height: cg.height,
                           projectData: projectData)
    }

    /// Each write uses a new file pair. The index switches to it only after both files
    /// are complete, so a failed save cannot damage the last recoverable draft.
    @discardableResult
    func saveDraft(image: NSImage, project: EditorProject, title: String,
                   replacing draftID: UUID? = nil, protectedSource: Bool = false) throws -> CaptureItem {
        let previous: CaptureItem?
        if let draftID {
            guard let item = items.first(where: { $0.id == draftID }), item.isDraft == true,
                  item.kind == .image, item.editableProjectVersion == EditorProject.currentSchemaVersion,
                  ownedMediaURL(for: item) != nil else { throw LibraryError.invalidDraft }
            previous = item
        } else { previous = nil }
        try project.validate()
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let imageData = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
            throw LibraryError.invalidImage
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let projectData = try encoder.encode(project)
        guard projectData.count <= EditorProject.maximumFileBytes else { throw EditorProjectError.invalidData }

        let generation = UUID()
        let item = CaptureItem(id: previous?.id ?? UUID(), title: title,
            filename: "\(generation.uuidString).png", kind: .image,
            createdAt: previous?.createdAt ?? Date(), width: cg.width, height: cg.height,
            byteCount: Int64(imageData.count) + Int64(projectData.count), isFavorite: previous?.isFavorite ?? false,
            editableProjectVersion: EditorProject.currentSchemaVersion, isDraft: true,
            isProtectedSource: protectedSource || previous?.isProtectedSource == true)
        let imageURL = url(for: item)
        let projectURL = editableProjectURL(for: item)
        do {
            if item.isProtectedSource == true { try Data().write(to: recovery.protectionMarker(item), options: .atomic) }
            try imageData.write(to: imageURL, options: .atomic)
            try projectData.write(to: projectURL, options: .atomic)
            var next = items
            if let previous, let index = next.firstIndex(where: { $0.id == previous.id }) {
                next[index] = item
            } else { next.insert(item, at: 0) }
            try commit(next)
        } catch {
            try? FileManager.default.removeItem(at: imageURL)
            try? FileManager.default.removeItem(at: projectURL)
            try? FileManager.default.removeItem(at: recovery.protectionMarker(item))
            throw error
        }
        // The published generation is already durable; orphan cleanup must never turn
        // a successful save into an error or remove another history entry's files.
        if let previous { try? removeUnreferencedOwnedFiles(for: previous) }
        return item
    }

    @discardableResult
    func finalizeDraft(_ id: UUID, title: String) throws -> CaptureItem {
        var next = items
        guard let index = next.firstIndex(where: { $0.id == id }), next[index].isDraft == true,
              next[index].kind == .image, next[index].editableProjectVersion == EditorProject.currentSchemaVersion,
              ownedMediaURL(for: next[index]) != nil else { throw LibraryError.invalidDraft }
        next[index].isDraft = nil
        next[index].isProtectedSource = false
        next[index].title = title
        try commit(next)
        try? FileManager.default.removeItem(at: recovery.protectionMarker(next[index]))
        return next[index]
    }

    @discardableResult func add(file: URL, title: String? = nil, protectedSource: Bool = false) throws -> CaptureItem {
        guard FileManager.default.fileExists(atPath: file.path) else { throw LibraryError.missingFile }
        let name = title ?? file.deletingPathExtension().lastPathComponent
        if ["mp4", "mov", "m4v"].contains(file.pathExtension.lowercased()) {
            let id = UUID()
            let filename = "\(id.uuidString).\(file.pathExtension.lowercased())"
            let destination = root.appendingPathComponent(filename)
            try FileManager.default.copyItem(at: file, to: destination)
            let bytes = (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            let item = CaptureItem(id: id, title: name, filename: filename, kind: .video,
                createdAt: Date(), width: 0, height: 0, byteCount: Int64(bytes), isFavorite: false)
            do { try commit([item] + items) } catch { try? FileManager.default.removeItem(at: destination); throw error }
            return item
        }
        guard let image = NSImage(contentsOf: file) else { throw LibraryError.unsupportedFile }
        return try add(image: image, title: name, protectedSource: protectedSource)
    }

    private func persist(data: Data, ext: String, kind: MediaKind, title: String, width: Int, height: Int,
                         projectData: Data? = nil, protectedSource: Bool = false) throws -> CaptureItem {
        let id = UUID()
        let filename = "\(id.uuidString).\(ext)"
        let destination = root.appendingPathComponent(filename)
        let item = CaptureItem(id: id, title: title, filename: filename, kind: kind, createdAt: Date(),
            width: width, height: height, byteCount: Int64(data.count) + Int64(projectData?.count ?? 0), isFavorite: false,
            editableProjectVersion: projectData == nil ? nil : EditorProject.currentSchemaVersion,
            isProtectedSource: protectedSource)
        let projectURL = editableProjectURL(for: item)
        do {
            if protectedSource { try Data().write(to: recovery.protectionMarker(item), options: .atomic) }
            try data.write(to: destination, options: .atomic)
            if let projectData { try projectData.write(to: projectURL, options: .atomic) }
            // Publish the new item only once both complete files exist.
            try commit([item] + items)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            if protectedSource { try? FileManager.default.removeItem(at: recovery.protectionMarker(item)) }
            if projectData != nil { try? FileManager.default.removeItem(at: projectURL) }
            throw error
        }
        return item
    }

    func toggleFavorite(_ id: UUID) throws {
        var updated = items
        guard let i = updated.firstIndex(where: { $0.id == id }) else { return }
        updated[i].isFavorite.toggle()
        try commit(updated)
    }

    func rename(_ id: UUID, title: String) throws {
        var updated = items
        guard let i = updated.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        updated[i].title = trimmed
        try commit(updated)
    }

    func delete(_ id: UUID) throws {
        guard let item = items.first(where: { $0.id == id }) else { return }
        // Commit metadata first; a failed file removal leaves only an orphan, never a broken history entry.
        try commit(items.filter { $0.id != id })
        try removeUnreferencedOwnedFiles(for: item)
    }

    private func ownedMediaURL(for item: CaptureItem) -> URL? {
        let name = URL(fileURLWithPath: item.filename)
        guard name.lastPathComponent == item.filename,
              UUID(uuidString: name.deletingPathExtension().lastPathComponent) != nil,
              (item.kind == .image ? ["png"] : ["mp4", "mov", "m4v"]).contains(name.pathExtension) else { return nil }
        return root.appendingPathComponent(item.filename)
    }

    private func removeUnreferencedOwnedFiles(for item: CaptureItem) throws {
        guard let imageURL = ownedMediaURL(for: item),
              !items.contains(where: { $0.filename == item.filename }) else { return }
        if FileManager.default.fileExists(atPath: imageURL.path) {
            try FileManager.default.removeItem(at: imageURL)
        }
        if item.editableProjectVersion != nil,
           FileManager.default.fileExists(atPath: editableProjectURL(for: item).path) {
            try FileManager.default.removeItem(at: editableProjectURL(for: item))
        }
        if item.isProtectedSource == true { try? FileManager.default.removeItem(at: recovery.protectionMarker(item)) }
    }

    private func commit(_ next: [CaptureItem]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        // Do not overwrite the sole durable copy of the last committed backup.
        if retryBackupLoad || FileManager.default.fileExists(atPath: recovery.pendingURL.path) {
            try loadBackup(catalog: items)
            retryBackupLoad = false
        }
        let nextBackup = LibraryBackup(previous: items, next: next, prior: backup)
        let catalogData = try encoder.encode(next)
        try encoder.encode(nextBackup).write(to: recovery.pendingURL, options: .atomic)
        do {
            try catalogData.write(to: indexURL, options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: recovery.pendingURL)
            throw error
        }
        // After the primary commits, the new media are durable and must not be
        // rolled back by callers if promotion fails. The prepared copy survives.
        backup = nextBackup
        do { try recovery.promotePending() }
        catch { recoveryNotice = { L("履歴を保存しました。バックアップの更新を次回再試行します。") } }
        items = next
    }
}
