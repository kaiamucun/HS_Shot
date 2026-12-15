import Foundation

/// The payloads are immutable. Pinning or finishing OCR replaces only the
/// encrypted catalog instead of repeatedly encrypting the whole image history.
struct ClipboardArchive {
    private struct Entry: Codable, Equatable {
        let id: UUID
        let createdAt: Date
        let pinned: Bool
        let indexed: Bool
        let ocr: String

        init(_ item: ClipItem) {
            id = item.id
            createdAt = item.createdAt
            pinned = item.pinned
            indexed = item.indexed
            ocr = item.ocr
        }
    }

    let vault: LocalVault
    private let catalog = "history.bin"
    private func payload(_ id: UUID) -> String { id.uuidString + ".clip" }

    private struct ChangedHistory: LocalizedError {
        var errorDescription: String? { "別のHS Shotで履歴が更新されました。アプリを1つだけ開き直してください。" }
    }

    // Loading also retires unreferenced ciphertext. Serialize it with the
    // entire write so another process can't retire a not-yet-published clip.
    private func coordinated<T>(_ work: () throws -> T) throws -> T {
        var result: Result<T, Error>?
        var failure: NSError?
        NSFileCoordinator().coordinate(writingItemAt: vault.directory, options: .forMerging, error: &failure) { url in
            result = Result {
                guard url.standardizedFileURL.path == vault.directory.standardizedFileURL.path else {
                    throw ChangedHistory()
                }
                return try work()
            }
        }
        if let failure { throw failure }
        guard let result else { throw ChangedHistory() }
        return try result.get()
    }

    func load() throws -> [ClipItem] {
        try coordinated { try readCatalogAndCleanUp() }
    }

    private func readCatalogAndCleanUp() throws -> [ClipItem] {
        let data = try vault.read(catalog)
        let files: [String]
        do { files = try FileManager.default.contentsOfDirectory(atPath: vault.directory.path) }
        catch let error as CocoaError where data == nil && error.code == .fileReadNoSuchFile { return [] }
        // A missing catalog with surviving payloads is not a fresh installation.
        // Never replace the catalog and then garbage-collect those payloads.
        guard let data else {
            guard !files.contains(where: { $0.hasSuffix(".clip") }) else { throw CocoaError(.fileReadNoSuchFile) }
            return []
        }
        let decoder = PropertyListDecoder()
        let entries = try decoder.decode([Entry].self, from: data)
        let ids = Set(entries.map(\.id))
        guard ids.count == entries.count else { throw CocoaError(.fileReadCorruptFile) }
        let items = try entries.map { entry -> ClipItem in
            guard let bytes = try vault.read(payload(entry.id)) else { throw CocoaError(.fileReadNoSuchFile) }
            var item = try decoder.decode(ClipItem.self, from: bytes)
            guard item.id == entry.id, !item.temporary else { throw CocoaError(.fileReadCorruptFile) }
            item.createdAt = entry.createdAt
            item.pinned = entry.pinned
            item.ocr = entry.ocr
            item.indexed = entry.indexed
            return item
        }
        // A crash after publishing the catalog may leave retired ciphertext.
        for name in files where name.hasSuffix(".clip") {
            if let id = UUID(uuidString: String(name.dropLast(5))), name == payload(id), !ids.contains(id),
               let bytes = try vault.read(name), try decoder.decode(ClipItem.self, from: bytes).id == id {
                try vault.remove(name)
            }
        }
        return items
    }

    /// A cleanup failure occurs after the catalog has been committed. Report
    /// it separately so the UI cannot republish a now deleted entry.
    func save(_ items: [ClipItem], replacing previous: [ClipItem]) throws -> Error? {
        guard !items.contains(where: \.temporary) else { throw CocoaError(.fileWriteUnknown) }
        return try coordinated {
            let saved = try vault.read(catalog).map { try PropertyListDecoder().decode([Entry].self, from: $0) } ?? []
            guard saved == previous.map(Entry.init) else { throw ChangedHistory() }
            return try writeCatalog(items, replacing: previous)
        }
    }

    private func writeCatalog(_ items: [ClipItem], replacing previous: [ClipItem]) throws -> Error? {
        let previousIDs = Set(previous.map(\.id))
        let encoder = PropertyListEncoder()
        var added: [UUID] = []
        do {
            for item in items where !previousIDs.contains(item.id) {
                try vault.write(encoder.encode(item), name: payload(item.id))
                added.append(item.id)
            }
            try vault.write(encoder.encode(items.map(Entry.init)), name: catalog)
        } catch {
            for id in added { try? vault.remove(payload(id)) }
            throw error
        }
        var cleanupError: Error?
        for removed in previousIDs.subtracting(items.map(\.id)) {
            do { try vault.remove(payload(removed)) } catch { cleanupError = error }
        }
        return cleanupError
    }
}
