import AppKit
import ImageIO
import XCTest
@testable import HSShot

final class LibraryRecoveryTests: XCTestCase {
    private func withLibrary(_ test: (URL, LibraryStore) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try test(root, LibraryStore(root: root))
    }

    private func image() throws -> NSImage {
        let context = try XCTUnwrap(EditorRenderer.context(width: 97, height: 43))
        context.setFillColor(NSColor.systemBlue.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 97, height: 43))
        return try NSImage(cgImage: XCTUnwrap(context.makeImage()), size: .zero)
    }

    @MainActor
    func testCorruptIndexRecoversLatestDraftAndRecordsThePreviousGeneration() throws {
        try withLibrary { root, store in
            let original = try store.add(image: image(), title: "撮影原本")
            let document = try XCTUnwrap(EditorDocument(image: image()))
            let project = try EditorProject(document: document, sourceTitle: original.title)
            let first = try store.saveDraft(image: image(), project: project, title: "編集中")
            try store.toggleFavorite(first.id)
            let oldPixels = try Data(contentsOf: store.url(for: first))
            let updated = try store.saveDraft(image: image(), project: project, title: "最新の下書き", replacing: first.id)
            let backup = try JSONDecoder().decode(LibraryBackup.self, from: Data(contentsOf: root.appendingPathComponent("library-backup.json")))
            XCTAssertTrue(backup.previous.contains { $0.id == updated.id && $0.filename == first.filename })
            // Simulate interruption during cleanup of a previous draft generation.
            try oldPixels.write(to: store.url(for: first))
            try Data("broken".utf8).write(to: root.appendingPathComponent("library.json"))
            let reopened = try LibraryStore(root: root)
            XCTAssertEqual(reopened.items, [updated, original])
            XCTAssertTrue(updated.isFavorite)
            XCTAssertNotNil(try reopened.editableProject(for: updated))
            XCTAssertNotNil(reopened.recoveryMessage)
            XCTAssertEqual(try reopened.recoverMissingItems(), 0)
            XCTAssertEqual(try LibraryStore(root: root).items, reopened.items)
        }
    }

    func testExplicitlyDeletedCaptureIsNotRecoveredFromLeftoverMedia() throws {
        try withLibrary { root, store in
            let deleted = try store.add(image: image(), title: "削除対象")
            let bytes = try Data(contentsOf: store.url(for: deleted))
            try store.delete(deleted.id)
            let retained = try store.add(image: image(), title: "残す画像")
            try bytes.write(to: store.url(for: deleted))
            try FileManager.default.removeItem(at: root.appendingPathComponent("library.json"))
            let reopened = try LibraryStore(root: root)
            XCTAssertEqual(reopened.items, [retained])
            XCTAssertEqual(try reopened.recoverMissingItems(), 0)
        }
    }

    func testHealthyPrimaryRemainsReadableWhenSecondaryCatalogIsInaccessible() throws {
        try withLibrary { root, store in
            let item = try store.add(image: image(), title: "読める撮影")
            let secondary = root.appendingPathComponent("library-backup.json")
            try FileManager.default.removeItem(at: secondary)
            // Unlike chmod this also fails predictably under an administrator test runner.
            try FileManager.default.createDirectory(at: secondary, withIntermediateDirectories: false)
            let reopened = try LibraryStore(root: root)
            XCTAssertEqual(reopened.items, [item])
            XCTAssertNotNil(reopened.recoveryMessage)
            XCTAssertThrowsError(try reopened.rename(item.id, title: "今回失敗する変更"))
            try FileManager.default.removeItem(at: secondary)
            try reopened.rename(item.id, title: "再試行成功")
            XCTAssertEqual(try LibraryStore(root: root).items.first?.title, "再試行成功")
        }
    }

    func testInterruptedDeletionCannotExcludeCurrentCaptureOnLaterRecovery() throws {
        try withLibrary { root, store in
            let kept = try store.add(image: image(), title: "削除は未確定")
            let recovery = LibraryRecovery(root: root)
            let pending = LibraryBackup(previous: [kept], next: [], prior: nil)
            try JSONEncoder().encode(pending).write(to: recovery.pendingURL)
            let reopened = try LibraryStore(root: root)
            XCTAssertEqual(reopened.items, [kept])
            let newer = try reopened.add(image: image(), title: "次の撮影")
            try Data("broken".utf8).write(to: root.appendingPathComponent("library.json"))
            XCTAssertEqual(try LibraryStore(root: root).items, [newer, kept])
        }
    }

    @MainActor
    func testUncommittedDraftReplacementIsNotAddedByRescan() throws {
        try withLibrary { root, store in
            let doc = try XCTUnwrap(EditorDocument(image: image()))
            let project = try EditorProject(document: doc, sourceTitle: "撮影")
            let current = try store.saveDraft(image: image(), project: project, title: "確定")
            let recovery = LibraryRecovery(root: root)
            let index = root.appendingPathComponent("library.json")
            let confirmed = try Data(contentsOf: recovery.backupURL)
            let indexData = try Data(contentsOf: index)
            let pixels = try Data(contentsOf: store.url(for: current))
            let projectData = try Data(contentsOf: store.editableProjectURL(for: current))
            _ = try store.saveDraft(image: image(), project: project, title: "途中", replacing: current.id)
            try FileManager.default.moveItem(at: recovery.backupURL, to: recovery.pendingURL)
            try confirmed.write(to: recovery.backupURL)
            try indexData.write(to: index)
            try pixels.write(to: store.url(for: current))
            try projectData.write(to: store.editableProjectURL(for: current))
            let reopened = try LibraryStore(root: root)
            XCTAssertEqual(reopened.items, [current])
            XCTAssertEqual(try reopened.recoverMissingItems(), 0)
        }
    }

    func testPreparedBackupMatchingCommittedPrimaryFinishesPromotion() throws {
        try withLibrary { root, store in
            let original = try store.add(image: image(), title: "未変更")
            let recovery = LibraryRecovery(root: root)
            let old = try Data(contentsOf: recovery.backupURL)
            try store.rename(original.id, title: "最新")
            try FileManager.default.moveItem(at: recovery.backupURL, to: recovery.pendingURL)
            try old.write(to: recovery.backupURL)
            XCTAssertEqual(try LibraryStore(root: root).items.first?.title, "最新")
            XCTAssertFalse(FileManager.default.fileExists(atPath: recovery.pendingURL.path))
            try FileManager.default.removeItem(at: root.appendingPathComponent("library.json"))
            XCTAssertEqual(try LibraryStore(root: root).items.first?.title, "最新")
        }
    }

    @MainActor
    func testPartialBackupCannotResurrectLongRetiredDraftGeneration() throws {
        try withLibrary { root, store in
            let doc = try XCTUnwrap(EditorDocument(image: image()))
            let project = try EditorProject(document: doc, sourceTitle: "撮影")
            let first = try store.saveDraft(image: image(), project: project, title: "以前")
            let firstImage = try Data(contentsOf: store.url(for: first))
            let firstProject = try Data(contentsOf: store.editableProjectURL(for: first))
            let latest = try store.saveDraft(image: image(), project: project, title: "最新", replacing: first.id)
            try store.toggleFavorite(latest.id)
            try firstImage.write(to: store.url(for: first))
            try firstProject.write(to: store.editableProjectURL(for: first))
            try FileManager.default.removeItem(at: root.appendingPathComponent("library.json"))
            XCTAssertEqual(try LibraryStore(root: root).items.map(\.filename), [latest.filename])
        }
    }

    @MainActor
    func testSurvivingProjectRegeneratesMissingFlattenedPreviewWithRedactions() throws {
        try withLibrary { root, store in
            let doc = try XCTUnwrap(EditorDocument(image: image()))
            doc.add(EditorAnnotation(tool: .redact, points: [CGPoint(x: 0, y: 0), CGPoint(x: 97, y: 43)],
                                     color: .red, width: 3))
            let item = try store.saveDraft(image: XCTUnwrap(doc.exportedImage()),
                                           project: EditorProject(document: doc, sourceTitle: "元画像"), title: "黒塗り")
            try FileManager.default.removeItem(at: store.url(for: item))
            try FileManager.default.removeItem(at: root.appendingPathComponent("library.json"))
            let reopened = try LibraryStore(root: root)
            XCTAssertEqual(reopened.items, [item])
            let rep = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: reopened.url(for: item))))
            let pixel = try XCTUnwrap(rep.colorAt(x: 40, y: 20)?.usingColorSpace(.sRGB))
            XCTAssertEqual(pixel.redComponent, 0, accuracy: 0.01)
            XCTAssertEqual(pixel.greenComponent, 0, accuracy: 0.01)
            XCTAssertEqual(pixel.blueComponent, 0, accuracy: 0.01)
            XCTAssertEqual(pixel.alphaComponent, 1, accuracy: 0.01)
        }
    }

    @MainActor
    func testMediaScanWithoutEitherCatalogRecoversOnlyOwnedMediaAndEditableLayers() throws {
        try withLibrary { root, store in
            let flat = try store.add(image: image(), title: "原本")
            let document = try XCTUnwrap(EditorDocument(image: image()))
            document.add(EditorAnnotation(tool: .text, points: [.zero], color: .red, width: 3, text: "復元", fontSize: 16))
            let edited = try store.add(image: image(), project: EditorProject(document: document, sourceTitle: "日本語"),
                                       title: "編集済み")
            let videoURL = root.appendingPathComponent("import.mov")
            try Data([1, 2, 3]).write(to: videoURL)
            let movie = try store.add(file: videoURL)
            try FileManager.default.copyItem(at: store.url(for: flat), to: root.appendingPathComponent("unknown.png"))
            try FileManager.default.createSymbolicLink(at: root.appendingPathComponent(UUID().uuidString + ".png"),
                                                        withDestinationURL: store.url(for: flat))
            try FileManager.default.removeItem(at: root.appendingPathComponent("library.json"))
            try Data("corrupt backup".utf8).write(to: root.appendingPathComponent("library-backup.json"))
            let reopened = try LibraryStore(root: root)
            XCTAssertEqual(Set(reopened.items.map(\.id)), Set([flat.id, edited.id, movie.id]))
            let scanned = try XCTUnwrap(reopened.items.first { $0.id == edited.id })
            XCTAssertEqual(scanned.width, 97)
            XCTAssertEqual(scanned.height, 43)
            XCTAssertEqual(scanned.isDraft, true)
            XCTAssertEqual(try XCTUnwrap(reopened.editableProject(for: scanned)).restore().state.annotations.first?.text, "復元")
            XCTAssertEqual(reopened.items.first { $0.id == movie.id }?.kind, .video)
            XCTAssertEqual(try reopened.recoverMissingItems(), 0)
        }
    }

    func testManualScanAddsMediaWithoutChangingExistingMetadata() throws {
        try withLibrary { root, store in
            let existing = try store.add(image: image(), title: "元の名前")
            try store.toggleFavorite(existing.id)
            let newName = UUID().uuidString + ".png"
            try FileManager.default.copyItem(at: store.url(for: existing), to: root.appendingPathComponent(newName))
            XCTAssertEqual(try store.recoverMissingItems(), 1)
            XCTAssertEqual(try store.recoverMissingItems(), 0)
            XCTAssertEqual(store.items.first { $0.id == existing.id }?.title, existing.title)
            XCTAssertEqual(store.items.first { $0.id == existing.id }?.isFavorite, true)
            XCTAssertEqual(try LibraryStore(root: root).items, store.items)
        }
    }
}
