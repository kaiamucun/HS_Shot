import AppKit
import CryptoKit
import XCTest
@testable import HSShot

final class SnippetTests: XCTestCase {
    func testConfirmationRejectsChangedCopyUnreadableSourceAndRetiredTemplate() throws {
        var book = SnippetBook()
        let snippet = Snippet(kind: .prompt, title: "要約", body: "要約 {{clipboard}}")
        try book.save(snippet)
        var revision = 1
        let template = SnippetTemplate(snippet.body)
        let read = { ClipItem(kind: .text, text: "テスト") }
        var preview = try SnippetPreview(snippetID: snippet.id, template: template, values: [:],
                                         previous: read, clipboardRevision: { revision })
        preview.text += " 変更"
        XCTAssertEqual(try preview.confirmedItem(in: book, previous: read, clipboardRevision: { revision }).text,
                       "要約 テスト 変更")
        revision += 1
        XCTAssertThrowsError(try preview.confirmedItem(in: book, previous: { XCTFail("Changed copy must not be read"); return nil },
                                                       clipboardRevision: { revision }))
        XCTAssertThrowsError(try SnippetPreview(snippetID: snippet.id, template: template, values: [:],
                                                previous: { revision += 1; return read() }, clipboardRevision: { revision }))
        let withoutCounter = try SnippetPreview(snippetID: snippet.id, template: template, values: [:],
                                                 previous: read, clipboardRevision: nil)
        XCTAssertThrowsError(try withoutCounter.confirmedItem(in: book, previous: { nil }, clipboardRevision: nil))
        XCTAssertThrowsError(try withoutCounter.confirmedItem(in: book, previous: {
            ClipItem(kind: .url, text: "https://example.org")
        }, clipboardRevision: nil))
        book.remove(snippet.id)
        XCTAssertThrowsError(try withoutCounter.confirmedItem(in: book, previous: read, clipboardRevision: nil))
    }

    func testInputOnlyPreviewNeverReadsClipboard() throws {
        var book = SnippetBook()
        let item = Snippet(kind: .text, title: "挨拶", body: #"{{input name="相手"}} 様"#)
        try book.save(item)
        let read: () -> ClipItem? = { XCTFail("Unexpected clipboard access"); return nil }
        let counter = { XCTFail("Unexpected clipboard revision access"); return 1 }
        let preview = try SnippetPreview(snippetID: item.id, template: SnippetTemplate(item.body),
                                         values: ["相手": "青木"], previous: read, clipboardRevision: counter)
        XCTAssertEqual(try preview.confirmedItem(in: book, previous: read, clipboardRevision: counter).text, "青木 様")
    }

    func testFieldReuseDefaultsEscapeAndSinglePassExpansion() throws {
        let template = SnippetTemplate(#"🍀{{input name="宛名" default="担当者"}} / {{input name="宛名" default="別名"}} / \{{date}} / {{clipboard}}"#)
        XCTAssertTrue(template.usesClipboard)
        XCTAssertEqual(template.fields, [.init(name: "宛名", initial: "担当者")])
        XCTAssertEqual(try template.render(clipboard: "{{date}}"), "🍀担当者 / 担当者 / {{date}} / {{date}}")
        XCTAssertEqual(try template.render(clipboard: "本文", values: ["宛名": "{{clipboard}}"]),
                       "🍀{{clipboard}} / {{clipboard}} / {{date}} / 本文")
        XCTAssertThrowsError(try template.render())
        XCTAssertThrowsError(try SnippetTemplate("{{clipboard}}{{clipboard}}").render(clipboard: String(repeating: "A", count: 2_100_000)))
        let literal = SnippetTemplate(#"\{{clipboard}} {{unrecognized}} {{input}} {{date offset="bad"}}"#)
        XCTAssertFalse(literal.usesClipboard)
        XCTAssertEqual(try literal.render(), #"{{clipboard}} {{unrecognized}} {{input}} {{date offset="bad"}}"#)
    }

    func testDateTimeUsesInvocationCalendarAndOffsets() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let time = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 23, minute: 15)))
        let template = SnippetTemplate(#"{{datetime}} | {{time}} | {{date offset="+1d" format="yyyy/MM/dd"}} | {{date offset="-1w"}}"#)
        XCTAssertEqual(try template.render(at: time, calendar: calendar), "2026-12-31 23:15 | 23:15 | 2027/01/01 | 2026-12-24")
    }

    func testFolderRenameAndDeletePreserveContentsAndQueries() throws {
        var book = SnippetBook()
        try book.changeFolder(nil, to: "営業")
        try book.save(Snippet(kind: .text, title: "返信", body: "A test", folder: "営業"))
        try book.save(Snippet(kind: .prompt, title: "要約", body: "{{clipboard}}"))
        XCTAssertEqual(book.filtered(query: "TEST", folder: "営業").map(\.title), ["返信"])
        XCTAssertEqual(book.filtered(query: AppLanguage.shared.isEnglish ? "Prompt" : "プロンプト", folder: nil).map(\.title), ["要約"])
        try book.changeFolder("営業", to: "連絡")
        XCTAssertEqual(book.folders, ["連絡"])
        XCTAssertThrowsError(try book.changeFolder(nil, to: "連絡"))
        XCTAssertEqual(book.filtered(query: "", folder: "連絡").map(\.body), ["A test"])
        try book.changeFolder("連絡", to: "")
        XCTAssertTrue(book.folders.isEmpty)
        XCTAssertEqual(book.filtered(query: "", folder: nil).count, 2)
    }

    func testConcurrentEditsSurviveAndDeletionWinsAgainstStaleReplica() throws {
        var old = SnippetBook()
        var draft = Snippet(kind: .text, title: "案内", body: "元原稿")
        try old.save(draft)
        var a = old, b = old
        draft.body = "A"
        let first = try a.save(draft)
        draft.body = "B"
        try b.save(draft)
        try a.merge(b)
        try b.merge(a)
        XCTAssertEqual(Set(a.entries.map(\.body)), ["A", "B"])
        XCTAssertEqual(Set(a.entries.map(\.id)), Set(b.entries.map(\.id)))
        a.remove(first)
        try b.merge(a)
        try b.merge(old)
        XCTAssertEqual(b.entries.map(\.body), ["B"])
        try b.merge(old, importing: true)
        try b.merge(old, importing: true)
        XCTAssertEqual(b.entries.count, 2)
        XCTAssertEqual(Set(b.entries.map(\.body)), ["B", "元原稿"])
        let exported = try JSONDecoder().decode(SnippetBook.self, from: b.encoded(exporting: true))
        XCTAssertTrue(exported.retired.isEmpty)
    }

    func testImportPreservesLocalEditsAndIgnoresForeignDeletion() throws {
        var local = SnippetBook()
        let original = Snippet(kind: .text, title: "例", body: "ローカル")
        try local.save(original)
        var deletion = local
        deletion.remove(original.id)
        try local.merge(deletion, importing: true)
        XCTAssertEqual(local.entries, [original])
        var duplicate = SnippetBook()
        var conflict = original
        conflict.body = "別の内容"
        try duplicate.save(conflict)
        XCTAssertThrowsError(try local.merge(duplicate))
        try local.merge(duplicate, importing: true)
        XCTAssertEqual(Set(local.entries.map(\.body)), ["ローカル", "別の内容"])
        XCTAssertEqual(Set(local.entries.map(\.id)).count, 2)
    }

    func testTwoReplicasExchangeOnlySnippetsAndCorruptionStopsWrites() throws {
        let folder = try temporaryFolder()
        let a = SnippetSync(folder: folder, deviceID: UUID())
        let b = SnippetSync(folder: folder, deviceID: UUID())
        var first = SnippetBook()
        let id = try first.save(Snippet(kind: .prompt, title: "サンプル", body: "{{clipboard}}"))
        _ = try a.exchange(first)
        var second = try b.exchange(SnippetBook())
        XCTAssertEqual(second.entries.map(\.body), ["{{clipboard}}"])
        second.remove(id)
        _ = try b.exchange(second)
        first = try a.exchange(first)
        XCTAssertTrue(first.entries.isEmpty)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 2)
        for file in files {
            let bytes = try Data(contentsOf: file)
            XCTAssertNil(bytes.range(of: Data("{{clipboard}}".utf8)))
            XCTAssertNil(bytes.range(of: Data(folder.path.utf8)))
        }
        let corrupt = folder.appendingPathComponent("HSShot-Snippets-broken.json")
        try Data("broken".utf8).write(to: corrupt)
        let previous = try files.map { try Data(contentsOf: $0) }
        try first.save(Snippet(kind: .text, title: "追加", body: "未同期"))
        XCTAssertThrowsError(try a.exchange(first)) { error in
            XCTAssertTrue(error.localizedDescription.contains(corrupt.lastPathComponent))
        }
        XCTAssertEqual(try Data(contentsOf: corrupt), Data("broken".utf8))
        XCTAssertEqual(try files.map { try Data(contentsOf: $0) }, previous)
        try FileManager.default.removeItem(at: corrupt)
        XCTAssertEqual(try a.exchange(first).entries.map(\.body), ["未同期"])
    }

    @MainActor
    func testLocalEditorsPreserveConcurrentEditsAndRejectDamagedVault() throws {
        let root = try temporaryFolder()
        let vault = LocalVault(directory: root, key: SymmetricKey(size: .bits256))
        let a = SnippetStore(vault: vault), b = SnippetStore(vault: vault)
        a.start()
        defer { a.stop(); b.stop() }
        var draft = Snippet(kind: .text, title: "日報", body: "原稿")
        try a.save(draft)
        b.start()
        draft.body = "A"
        try a.save(draft)
        draft.body = "B"
        try b.save(draft)
        XCTAssertEqual(Set(b.book.entries.map(\.body)), ["A", "B"])
        try a.save(Snippet(kind: .text, title: "追加", body: "C"))
        XCTAssertEqual(Set(a.book.entries.map(\.body)), ["A", "B", "C"])
        let url = root.appendingPathComponent("snippets.bin")
        let corrupt = Data("corrupt".utf8)
        try corrupt.write(to: url, options: .atomic)
        XCTAssertThrowsError(try a.remove(XCTUnwrap(a.book.entries.first?.id)))
        XCTAssertEqual(a.book.entries.count, 3)
        XCTAssertEqual(try Data(contentsOf: url), corrupt)
    }

    @MainActor
    func testSyncRejectsMissingOrReplacedFolderAndAcceptsExplicitReselection() async throws {
        let root = try temporaryFolder()
        let sync = root.appendingPathComponent("sync", isDirectory: true)
        let store = SnippetStore(vault: LocalVault(directory: root, key: SymmetricKey(size: .bits256)))
        store.start()
        defer { store.stop() }
        try store.save(Snippet(kind: .text, title: "テスト", body: "Private"))
        XCTAssertThrowsError(try store.setSyncFolder(sync))
        XCTAssertNil(store.syncFolder)
        let manager = FileManager.default
        try manager.createDirectory(at: sync, withIntermediateDirectories: false)
        try store.setSyncFolder(sync)
        try await waitForSync(store)
        XCTAssertNil(store.syncErrorMessage)
        store.stop()
        try manager.moveItem(at: sync, to: root.appendingPathComponent("moved"))
        try manager.createDirectory(at: sync, withIntermediateDirectories: false)
        store.start()
        try await waitForSync(store)
        XCTAssertNotNil(store.syncErrorMessage)
        XCTAssertTrue(try manager.contentsOfDirectory(atPath: sync.path).isEmpty)
        try store.setSyncFolder(sync)
        try await waitForSync(store)
        XCTAssertNil(store.syncErrorMessage)
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: sync.path).count, 1)
    }

    @MainActor
    func testSecondInstanceCannotReenableSyncOrPublishAfterOptOut() async throws {
        let root = try temporaryFolder()
        let sync = root.appendingPathComponent("shared", isDirectory: true)
        try FileManager.default.createDirectory(at: sync, withIntermediateDirectories: false)
        let vault = LocalVault(directory: root, key: SymmetricKey(size: .bits256))
        let first = SnippetStore(vault: vault), second = SnippetStore(vault: vault)
        first.start()
        defer { first.stop(); second.stop() }
        try first.setSyncFolder(sync)
        try await waitForSync(first)
        second.start()
        try await waitForSync(second)
        let localOnly = Snippet(kind: .text, title: "手元の下書き", body: "Dummy local only")
        try first.setSyncFolder(nil)
        XCTAssertThrowsError(try second.save(localOnly))
        XCTAssertNil(second.syncFolder)
        try second.save(localOnly)
        try first.refresh()
        XCTAssertEqual(first.book.entries, [localOnly])
        try first.setSyncFolder(sync)
        try await waitForSync(first)
        try second.refresh()
        try await waitForSync(second)
        try first.setSyncFolder(nil)
        try first.remove(localOnly.id)
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: sync, includingPropertiesForKeys: nil).first)
        try FileManager.default.removeItem(at: file)
        second.sync()
        XCTAssertFalse(second.syncing)
        XCTAssertNil(second.syncFolder)
        XCTAssertTrue(second.book.entries.isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: sync.path).isEmpty)
    }

    @MainActor
    func testImportRejectsDuplicateIDsAndSymlinkWithoutChangingVault() throws {
        let root = try temporaryFolder()
        let store = SnippetStore(vault: LocalVault(directory: root, key: SymmetricKey(size: .bits256)))
        store.start()
        defer { store.stop() }
        let sample = Snippet(kind: .text, title: "ダミー", body: "テスト")
        try store.save(sample)
        let disk = root.appendingPathComponent("snippets.bin")
        let original = try Data(contentsOf: disk)
        let json = root.appendingPathComponent("test.json")
        let duplicate = try JSONSerialization.jsonObject(with: JSONEncoder().encode(sample))
        try JSONSerialization.data(withJSONObject: ["version": 1, "entries": [duplicate, duplicate], "retired": []])
            .write(to: json)
        XCTAssertThrowsError(try store.importBook(from: json))
        try store.exportBook(to: json)
        let alias = root.appendingPathComponent("link.json")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: json)
        XCTAssertThrowsError(try store.importBook(from: alias))
        XCTAssertEqual(try Data(contentsOf: disk), original)
        XCTAssertEqual(store.book.entries, [sample])
    }

    @MainActor private func waitForSync(_ store: SnippetStore) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while store.syncing, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertFalse(store.syncing)
    }

    @MainActor
    func testFolderSyncOptInQueuedChangesAndDisabledRestart() async throws {
        let root = try temporaryFolder()
        let shared = root.appendingPathComponent("shared", isDirectory: true)
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: false)
        let vault = LocalVault(directory: root.appendingPathComponent("vault"), key: SymmetricKey(size: .bits256))
        let store = SnippetStore(vault: vault)
        store.start()
        defer { store.stop() }
        let fake = Snippet(kind: .text, title: "開発用", body: "テスト")
        try store.save(fake)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: shared.path).isEmpty)
        try store.setSyncFolder(shared)
        try store.remove(fake.id)
        let updated = Snippet(kind: .text, title: "差し替え", body: "ダミー")
        try store.save(updated)
        try await waitForSync(store)
        XCTAssertNil(store.errorMessage)
        XCTAssertNil(store.syncErrorMessage)
        XCTAssertNotNil(store.lastSync)
        let remote = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: shared, includingPropertiesForKeys: nil).first)
        XCTAssertEqual(try SnippetBook.read(remote).entries, [updated])
        try store.setSyncFolder(nil)
        try store.remove(updated.id)
        store.stop()
        store.start()
        XCTAssertTrue(store.ready)
        XCTAssertNil(store.syncFolder)
        XCTAssertTrue(store.book.entries.isEmpty)
        XCTAssertEqual(try SnippetBook.read(remote).entries, [updated])
    }

    @MainActor
    func testEncryptedSaveExplicitRegistrationRecoveryAndFailedImport() throws {
        let folder = try temporaryFolder()
        let vault = LocalVault(directory: folder, key: SymmetricKey(size: .bits256))
        let store = SnippetStore(vault: vault)
        store.start()
        XCTAssertTrue(store.ready)
        XCTAssertNil(store.syncFolder)
        let body = "Dummy Text 702532"
        store.add(ClipItem(kind: .text, text: body))
        XCTAssertTrue(store.book.entries.isEmpty)
        let draft = try XCTUnwrap(store.draft)
        try store.save(draft)
        store.stop()
        let file = folder.appendingPathComponent("snippets.bin")
        let original = try Data(contentsOf: file)
        XCTAssertNil(original.range(of: Data(body.utf8)))
        let wrongKey = SnippetStore(vault: LocalVault(directory: folder, key: SymmetricKey(size: .bits256)))
        wrongKey.start()
        XCTAssertFalse(wrongKey.ready)
        XCTAssertThrowsError(try wrongKey.save(draft))
        XCTAssertEqual(try Data(contentsOf: file), original)

        let restored = SnippetStore(vault: vault)
        restored.start()
        XCTAssertEqual(restored.book.entries, [draft])
        let imported = folder.appendingPathComponent("unknown.json")
        try Data(#"{"version":99,"entries":[],"retired":[]}"#.utf8).write(to: imported)
        XCTAssertThrowsError(try restored.importBook(from: imported))
        XCTAssertEqual(try Data(contentsOf: file), original)
        try restored.exportBook(to: imported)
        try restored.importBook(from: imported)
        XCTAssertEqual(restored.book.entries, [draft])
        restored.stop()
    }

    @MainActor
    func testImageSnippetExcludesOCRAndInvalidImages() throws {
        let folder = try temporaryFolder()
        let store = SnippetStore(vault: LocalVault(directory: folder, key: SymmetricKey(size: .bits256)))
        store.start()
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        let bytes = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        var image = ClipItem(kind: .image, imageData: bytes)
        image.ocr = "PRIVATE OCR 13"
        store.add(image)
        try store.save(XCTUnwrap(store.draft))
        XCTAssertNil(try store.book.encoded().range(of: Data(image.ocr.utf8)))
        XCTAssertThrowsError(try store.save(Snippet(kind: .image, title: "invalid", imageData: Data([0xFF]))))
        XCTAssertEqual(store.book.entries.first?.imageData, bytes)
        store.stop()
    }

    private func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        addTeardownBlock {
            try FileManager.default.removeItem(at: url)
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        }
        return url
    }
}
