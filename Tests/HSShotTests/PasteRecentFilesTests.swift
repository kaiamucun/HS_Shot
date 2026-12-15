import AppKit
import CryptoKit
import XCTest
@testable import HSShot

final class PasteRecentFilesTests: XCTestCase {
    private let manager = FileManager.default
    private var root: URL {
        get throws {
            let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try manager.createDirectory(at: folder, withIntermediateDirectories: false)
            addTeardownBlock {
                try FileManager.default.removeItem(at: folder)
                XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
            }
            return folder
        }
    }

    private func makeFolder(in root: URL, name: String) throws -> URL {
        let folder = root.appendingPathComponent(name, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    private func fixtures() throws -> (URL, URL, LocalVault, RecentCatalog) {
        let root = try root
        let library = try makeFolder(in: root, name: "Library")
        let vault = LocalVault(directory: library.appendingPathComponent("RecentFiles", isDirectory: true),
                               key: SymmetricKey(size: .bits256))
        return (root, library, vault, RecentCatalog(library: library, vault: vault))
    }

    @MainActor func testExplicitEncryptedFolderRegistrationSortingFilteringAndPasteOrder() async throws {
        let (root, library, vault, catalog) = try fixtures()
        let downloads = try makeFolder(in: root, name: "ダウンロード")
        let desktop = try makeFolder(in: root, name: "デスクトップ")
        let a = downloads.appendingPathComponent("東京.txt")
        let b = desktop.appendingPathComponent("Memo.pdf")
        try Data("test".utf8).write(to: a)
        try Data("abc".utf8).write(to: b)
        try manager.setAttributes([.modificationDate: Date().addingTimeInterval(120)], ofItemAtPath: a.path)
        XCTAssertTrue(try catalog.registered().isEmpty)
        XCTAssertFalse(manager.fileExists(atPath: vault.directory.path))
        try catalog.register(downloads)
        try catalog.register(downloads)
        try catalog.register(desktop)
        let restored = RecentCatalog(library: library, vault: vault)
        let folders = try restored.registered()
        XCTAssertEqual(folders.map(\.url), [downloads, desktop])
        let ciphertext = try Data(contentsOf: vault.directory.appendingPathComponent("folders.bin"))
        XCTAssertNil(ciphertext.range(of: Data(root.lastPathComponent.utf8)))
        let listing = try await restored.scan(folders)
        XCTAssertTrue(listing.unavailable.isEmpty)
        XCTAssertEqual(listing.files.map(\.url), [a, b])
        XCTAssertEqual(listing.results(in: nil, query: "mEmO").map(\.url), [b])
        XCTAssertEqual(listing.results(in: downloads, query: " 東京 ").map(\.url), [a])
        XCTAssertTrue(listing.results(in: downloads, query: "pdf").isEmpty)
        let item = try restored.prepare(listing.files)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try PasteBatch([item], separator: "", trim: false).write(to: board)
        XCTAssertEqual(board.pasteboardItems?.compactMap { $0.string(forType: .fileURL) }, [a.absoluteString, b.absoluteString])
        try restored.unregister(folders[0])
        XCTAssertThrowsError(try restored.prepare(listing.files))
        XCTAssertEqual(try restored.registered().map(\.url), [desktop])
        XCTAssertTrue(manager.fileExists(atPath: a.path))
    }

    func testHiddenNestedAliasSymlinkPartialAndLibraryEntriesAreExcluded() async throws {
        let (root, library, _, catalog) = try fixtures()
        let folder = try makeFolder(in: root, name: "Recent")
        let nested = try makeFolder(in: folder, name: "nested")
        let protected = try makeFolder(in: library, name: "originals")
        let source = protected.appendingPathComponent("original.png")
        try Data().write(to: source)
        try manager.createSymbolicLink(at: folder.appendingPathComponent("link.png"), withDestinationURL: source)
        let alias = root.appendingPathComponent("redirected", isDirectory: true)
        try manager.createSymbolicLink(at: alias, withDestinationURL: folder)
        try Data().write(to: nested.appendingPathComponent("nested.txt"))
        try Data().write(to: folder.appendingPathComponent(".hidden"))
        try Data().write(to: folder.appendingPathComponent("incomplete.crdownload"))
        XCTAssertThrowsError(try catalog.register(library))
        XCTAssertThrowsError(try catalog.register(protected))
        XCTAssertThrowsError(try catalog.register(alias))
        XCTAssertThrowsError(try catalog.register(source))
        try catalog.register(folder)
        let listing = try await catalog.scan(catalog.registered())
        XCTAssertTrue(listing.unavailable.isEmpty)
        XCTAssertTrue(listing.files.isEmpty)
    }

    func testFileAndDirectoryReplacementsOrRemovalCannotReuseASelection() async throws {
        let (root, _, _, catalog) = try fixtures()
        let folder = try makeFolder(in: root, name: "Recent")
        let file = folder.appendingPathComponent("想定.txt")
        try Data().write(to: file)
        try catalog.register(folder)
        let folders = try catalog.registered()
        let listing = try await catalog.scan(folders)
        XCTAssertEqual(try catalog.prepare(listing.files).files, [file])
        try Data("changed".utf8).write(to: file, options: .atomic)
        XCTAssertThrowsError(try catalog.prepare(listing.files))
        let refreshed = try await catalog.scan(folders)
        try manager.removeItem(at: file)
        XCTAssertThrowsError(try catalog.prepare(refreshed.files))
        try manager.createSymbolicLink(at: file, withDestinationURL: root)
        XCTAssertThrowsError(try catalog.prepare(refreshed.files))
        try manager.moveItem(at: folder, to: root.appendingPathComponent("moved"))
        let missing = try await catalog.scan(folders)
        XCTAssertEqual(missing.unavailable, folders)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data().write(to: file)
        let replaced = try await catalog.scan(folders)
        XCTAssertEqual(replaced.unavailable, folders)
        XCTAssertTrue(replaced.files.isEmpty)
        try catalog.register(folder)
        let accepted = try await catalog.scan(catalog.registered())
        XCTAssertEqual(accepted.files.map(\.url), [file])
    }

    func testPerFolderLimitRetainsNewestFiles() async throws {
        let (root, _, _, catalog) = try fixtures()
        let folder = try makeFolder(in: root, name: "資料")
        let start = Date().addingTimeInterval(3600)
        for n in 0...RecentCatalog.perFolder * 2 {
            let file = folder.appendingPathComponent("\(n).png")
            try Data().write(to: file)
            try manager.setAttributes([.modificationDate: start.addingTimeInterval(Double(n))], ofItemAtPath: file.path)
        }
        try catalog.register(folder)
        let listing = try await catalog.scan(catalog.registered())
        XCTAssertEqual(listing.files.count, RecentCatalog.perFolder)
        XCTAssertEqual(listing.files.first?.url.lastPathComponent, "200.png")
        XCTAssertEqual(listing.files.last?.url.lastPathComponent, "101.png")
        XCTAssertThrowsError(try catalog.prepare(listing.files + listing.files))
        XCTAssertThrowsError(try catalog.prepare([]))
    }
}
