import Foundation

/// The directory path alone is insufficient if a folder is moved or replaced.
struct RecentFolder: Codable, Hashable, Identifiable {
    let url: URL
    let inode: UInt64
    let volume: String?
    let created: Date?
    var id: URL { url }

    init(_ chosen: URL, excluding library: URL) throws {
        guard chosen.isFileURL else { throw RecentFileError.folder }
        let url = URL(fileURLWithPath: chosen.path, isDirectory: true)
        let info = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isReadableKey,
                                                     .fileIdentifierKey, .volumeUUIDStringKey, .creationDateKey])
        guard info.isDirectory == true, info.isSymbolicLink == false, info.isReadable == true,
              let number = info.fileIdentifier else { throw RecentFileError.folder }
        // Never expose protected source images or drafts through this second route.
        var relationship = FileManager.URLRelationship.other
        try FileManager.default.getRelationship(&relationship, ofDirectoryAt: library, toItemAt: url.resolvingSymlinksInPath())
        guard relationship == .other else { throw RecentFileError.privateFolder }
        self.url = url
        inode = number
        created = info.creationDate
        volume = info.volumeUUIDString
    }
}

struct RecentFile: Identifiable, Equatable {
    let folder: RecentFolder
    let url: URL
    let date: Date
    let bytes: Int
    private let inode: UInt64
    private let modified: Date
    var id: URL { url }

    static let keys: Set<URLResourceKey> = [.isRegularFileKey, .isReadableKey, .isSymbolicLinkKey,
        .isAliasFileKey, .isHiddenKey, .fileIdentifierKey, .fileSizeKey, .addedToDirectoryDateKey, .contentModificationDateKey]

    init?(_ file: URL, in folder: RecentFolder) {
        guard !["crdownload", "download", "part", "partial"].contains(file.pathExtension.lowercased()),
              let info = try? file.resourceValues(forKeys: Self.keys),
              info.isRegularFile == true, info.isReadable == true, info.isSymbolicLink == false,
              info.isHidden != true, info.isAliasFile != true,
              let inode = info.fileIdentifier, let size = info.fileSize, let modified = info.contentModificationDate
        else { return nil }
        // Directory enumeration can normalize /var to /private/var or decompose
        // Japanese characters. Keep the registered parent URL for stable identity.
        self.url = folder.url.appendingPathComponent(file.lastPathComponent, isDirectory: false)
        self.folder = folder
        self.inode = inode
        self.modified = modified
        bytes = size
        date = max(modified, info.addedToDirectoryDate ?? modified)
    }

    static func newestFirst(_ lhs: Self, _ rhs: Self) -> Bool {
        lhs.date == rhs.date ? lhs.url.path < rhs.url.path : lhs.date > rhs.date
    }
}

enum RecentFileError: LocalizedError {
    case folder, privateFolder, stale
    var errorDescription: String? {
        switch self {
        case .folder: return L("読み取れるフォルダを選んでください。")
        case .privateFolder: return L("撮影原本や下書きの保護のため、Wacoの保存先は登録できません。")
        case .stale: return L("ファイルまたは登録フォルダが変わりました。更新して選び直してください。")
        }
    }
}

struct RecentListing {
    var files: [RecentFile] = []
    var unavailable: [RecentFolder] = []

    func results(in folder: URL?, query: String) -> [RecentFile] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return files.filter {
            (folder == nil || $0.folder.url == folder) && (term.isEmpty || $0.url.lastPathComponent.localizedStandardContains(term))
        }
    }
}

/// Only the registered folder identities are persisted. No file index, thumbnails or file contents.
struct RecentCatalog {
    private let library: URL
    private let vault: LocalVault
    private let filename = "folders.bin"
    static let perFolder = 100

    init(library: URL, vault: LocalVault? = nil) {
        self.library = library
        self.vault = vault ?? LocalVault(directory: library.appendingPathComponent("RecentFiles", isDirectory: true))
    }

    func registered() throws -> [RecentFolder] {
        guard let data = try vault.read(filename) else { return [] }
        return try PropertyListDecoder().decode([RecentFolder].self, from: data)
    }

    func register(_ url: URL) throws {
        let folder = try RecentFolder(url, excluding: library)
        var all = try registered()
        all.removeAll { $0.url == folder.url || ($0.inode == folder.inode && $0.volume == folder.volume) }
        all.append(folder)
        try vault.write(PropertyListEncoder().encode(all), name: filename)
    }

    func unregister(_ folder: RecentFolder) throws {
        let remaining = try registered().filter { $0 != folder }
        try vault.write(PropertyListEncoder().encode(remaining), name: filename)
    }

    // Runs off the main actor. Cancellation is checked during traversal, including in large folders.
    func scan(_ folders: [RecentFolder]) async throws -> RecentListing {
        var listing = RecentListing()
        for folder in folders {
            try Task.checkCancellation()
            var failed = false
            guard current(folder), let enumerator = FileManager.default.enumerator(
                at: folder.url, includingPropertiesForKeys: Array(RecentFile.keys),
                options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants],
                errorHandler: { _, _ in failed = true; return false }
            ) else { listing.unavailable.append(folder); continue }
            var entries: [RecentFile] = []
            while let url = enumerator.nextObject() as? URL {
                try Task.checkCancellation()
                if let entry = RecentFile(url, in: folder) { entries.append(entry) }
                if entries.count == Self.perFolder * 2 {
                    entries.sort(by: RecentFile.newestFirst)
                    entries.removeLast(Self.perFolder)
                }
            }
            guard !failed, current(folder) else { listing.unavailable.append(folder); continue }
            listing.files += entries.sorted(by: RecentFile.newestFirst).prefix(Self.perFolder)
        }
        listing.files.sort(by: RecentFile.newestFirst)
        return listing
    }

    func prepare(_ files: [RecentFile]) throws -> ClipItem {
        guard !files.isEmpty else { throw PasteFailure.empty }
        guard files.count <= 100 else { throw PasteFailure.tooLarge }
        let allowed = Set(try registered())
        guard Set(files.map(\.folder)).allSatisfy({ allowed.contains($0) && current($0) }) else {
            throw RecentFileError.stale
        }
        let urls = try files.map { file -> URL in
            // Recreate the URL to bypass the enumerator's cached metadata.
            let url = URL(fileURLWithPath: file.url.path, isDirectory: false)
            guard url.deletingLastPathComponent() == file.folder.url, RecentFile(url, in: file.folder) == file else {
                throw RecentFileError.stale
            }
            return url
        }
        return ClipItem(kind: .files, files: urls)
    }

    private func current(_ folder: RecentFolder) -> Bool {
        (try? RecentFolder(folder.url, excluding: library)) == folder
    }
}
