import AppKit
import CryptoKit
import XCTest
@testable import HSShot

private final class ClipboardFixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let suite = "hs-shot-clipboard-test-" + UUID().uuidString
    let defaults: UserDefaults
    let board = NSPasteboard.withUniqueName()
    let key = SymmetricKey(size: .bits256)
    var source: String? = "org.example.editor"
    var vault: LocalVault { LocalVault(directory: root, key: key) }

    init() { defaults = UserDefaults(suiteName: suite)! }

    @MainActor func store(recognize: @escaping ClipboardStore.Recognizer = { _ in "サンプル OCR" }) -> ClipboardStore {
        ClipboardStore(vault: vault, defaults: defaults, pasteboard: board,
                       currentSource: { self.source }, recognize: recognize)
    }

    func put(_ text: String, marker: String? = nil, declaration: String? = nil) {
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        if let marker { item.setString("", forType: .init(marker)) }
        if let declaration { item.setString(declaration, forType: .init("org.nspasteboard.source")) }
        board.clearContents()
        XCTAssertTrue(board.writeObjects([item]))
    }

    func putImage(_ image: Data) {
        board.clearContents()
        XCTAssertTrue(board.setData(image, forType: .png))
    }

    func cleanup() {
        board.releaseGlobally()
        defaults.removePersistentDomain(forName: suite)
        if FileManager.default.fileExists(atPath: root.path) {
            do { try FileManager.default.removeItem(at: root) } catch { XCTFail(error.localizedDescription) }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }
}

private actor ClipboardImageGate {
    private var entered = false
    private var continuation: CheckedContinuation<Void, Never>?

    func decode(_ data: Data, started: XCTestExpectation) async -> ClipItem? {
        if !entered {
            entered = true
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                started.fulfill()
            }
        }
        // Simulate a system decoder that can finish even after cancellation.
        return ClipboardPayload.image(data).decoded()
    }

    func resume() {
        continuation?.resume()
        continuation = nil
    }
}

final class ClipboardTests: XCTestCase {
    @MainActor func testSecondInstanceCannotOverwriteNewerOrPinnedHistory() throws {
        let fixture = ClipboardFixture()
        defer { fixture.cleanup() }
        let first = fixture.store()
        let other = fixture.store()
        first.start()
        other.start()
        defer { first.stop(); other.stop() }
        let item = ClipItem(kind: .text, text: "共有履歴")
        first.insert(item)
        other.insert(ClipItem(kind: .text, text: "古い一覧"))
        XCTAssertNotNil(other.errorMessage)
        other.stop()
        other.start()
        XCTAssertEqual(other.items.map(\.id), [item.id])
        first.togglePin(item.id)
        other.remove([item.id])
        XCTAssertNotNil(other.errorMessage)
        first.stop()
        first.start()
        XCTAssertEqual(first.items.map(\.id), [item.id])
        XCTAssertEqual(first.items.first?.pinned, true)
    }

    @MainActor func testCollectionRequiresOptInAndOnlyRecordsSubsequentChanges() throws {
        let f = ClipboardFixture()
        defer { f.cleanup() }
        let store = f.store()
        store.start()
        defer { store.stop() }
        XCTAssertFalse(store.enabled)
        f.put("existing")
        store.poll()
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(store.readCurrent(sourceBundleID: f.source)?.text, "existing")
        XCTAssertNil(store.readCurrent(sourceBundleID: nil))
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.root.path))
        store.enabled = true
        store.poll()
        XCTAssertTrue(store.items.isEmpty)
        f.put("fresh")
        store.poll()
        XCTAssertEqual(store.items.map(\.text), ["fresh"])
        XCTAssertEqual(store.knownSourceBundleID, f.source)
        XCTAssertEqual(store.readCurrent(sourceBundleID: nil)?.text, "fresh")
        f.put("own copy")
        store.ignoreCurrentChange()
        store.poll()
        XCTAssertNil(store.readCurrent(sourceBundleID: f.source))
        XCTAssertNil(store.knownSourceBundleID)
        store.enabled = false
        f.put("paused")
        store.poll()
        XCTAssertEqual(store.items.map(\.text), ["fresh"])
        store.enabled = true
        store.poll()
        XCTAssertEqual(store.items.map(\.text), ["fresh"])
    }

    @MainActor func testSensitiveMarkersDeclaredSourcesAndAppExclusionsVetoReads() throws {
        let f = ClipboardFixture()
        defer { f.cleanup() }
        let store = f.store()
        store.start()
        defer { store.stop() }
        store.excludedApps = "com.example.costs\n com.Example.Private "
        store.enabled = true
        for marker in ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
                       "org.nspasteboard.AutoGeneratedType", "com.apple.is-remote-clipboard"] {
            f.put("sensitive", marker: marker)
            XCTAssertNil(store.readCurrent(sourceBundleID: f.source))
            store.poll()
        }
        for source in ["com.apple.Passwords", "com.apple.keychainaccess", "com.1password.1password",
                       "com.agilebits.onepassword7", "com.bitwarden.desktop", "com.example.costs",
                       "com.example.private.helper", "jp.huntersite.hsshot"] {
            f.put("sensitive", declaration: source)
            XCTAssertNil(store.readCurrent(sourceBundleID: f.source))
            store.poll()
            f.put("sensitive")
            XCTAssertNil(store.readCurrent(sourceBundleID: source))
        }
        f.source = "com.example.private"
        store.poll()
        f.put("switched just after copying")
        f.source = "org.example.editor"
        store.poll()
        XCTAssertNil(store.readCurrent(sourceBundleID: f.source))
        XCTAssertTrue(store.items.isEmpty)
        f.put("declared copy", declaration: f.source)
        XCTAssertEqual(store.readCurrent(sourceBundleID: nil)?.text, "declared copy")
        store.poll()
        XCTAssertEqual(store.items.map(\.text), ["declared copy"])
    }

    @MainActor func testPrivacyMarkerOnAnyEntryBlocksTheWholeCopy() {
        let f = ClipboardFixture()
        defer { f.cleanup() }
        let visible = NSPasteboardItem()
        visible.setString("first", forType: .string)
        let hidden = NSPasteboardItem()
        hidden.setString("second", forType: .string)
        hidden.setString("yes", forType: .init("org.nspasteboard.ConcealedType"))
        f.board.clearContents()
        XCTAssertTrue(f.board.writeObjects([visible, hidden]))
        let store = f.store()
        store.start()
        defer { store.stop() }
        XCTAssertNil(store.readCurrent(sourceBundleID: f.source))
    }

    @MainActor func testUnknownSourceRequiresValidConsistentDeclarationsForEveryEntry() {
        let f = ClipboardFixture()
        defer { f.cleanup() }
        let store = f.store()
        store.start()
        defer { store.stop() }
        for invalid in [".", "org..fake", "example.org/path", "org.example.\n"] {
            f.put("dummy", declaration: invalid)
            XCTAssertNil(store.readCurrent(sourceBundleID: nil))
        }
        for firstSource in [nil, "com.example.original"] {
            let first = NSPasteboardItem()
            first.setString("unknown", forType: .string)
            if let firstSource { first.setString(firstSource, forType: .init("org.nspasteboard.source")) }
            let additional = NSPasteboardItem()
            additional.setString("second", forType: .string)
            additional.setString("com.example.elsewhere", forType: .init("org.nspasteboard.source"))
            f.board.clearContents()
            XCTAssertTrue(f.board.writeObjects([first, additional]))
            XCTAssertNil(store.readCurrent(sourceBundleID: nil))
        }
    }

    @MainActor func testRapidPanelActivationKeepsSafeCopyButSkipsBriefPasswordAppVisit() {
        let f = ClipboardFixture()
        defer { f.cleanup() }
        let store = f.store()
        store.start()
        defer { store.stop() }
        store.enabled = true
        f.put("before panel")
        store.poll()
        store.foregroundChanged(to: "jp.huntersite.hsshot")
        XCTAssertEqual(store.readCurrent(sourceBundleID: nil)?.text, "before panel")
        store.foregroundChanged(to: "com.apple.Passwords")
        f.put("skip this")
        store.foregroundChanged(to: f.source)
        store.poll()
        XCTAssertNil(store.readCurrent(sourceBundleID: f.source))
        f.put("after switch")
        store.poll()
        XCTAssertEqual(store.items.map(\.text), ["after switch", "before panel"])
    }

    @MainActor func testClassificationFullTextFileAndImageReads() throws {
        let f = ClipboardFixture()
        defer { f.cleanup() }
        let store = f.store()
        store.start()
        defer { store.stop() }
        for (text, kind) in [("https://example.org/日本語", ClipKind.url), ("#AbCd", .color),
                             ("rgb(12 24 56)", .color), ("abc", .text),
                             ("https://example.org/ extra", .text), ("  改行\n", .text)] {
            f.put(text)
            let clip = try XCTUnwrap(store.readCurrent(sourceBundleID: f.source))
            XCTAssertEqual(clip.kind, kind)
            XCTAssertEqual(clip.text, text)
        }
        let body = ClipItem(kind: .text, text: String(repeating: "あ", count: 200) + "Hello")
        XCTAssertFalse(body.title.contains("Hello"))
        XCTAssertTrue(body.matches("hello"))
        let files = ["ファイルA", "TEST_DOCUMENT"].map { f.root.appendingPathComponent($0) }
        f.board.clearContents()
        XCTAssertTrue(f.board.writeObjects(files as [NSURL]))
        let fileClip = try XCTUnwrap(store.readCurrent(sourceBundleID: f.source))
        XCTAssertEqual(fileClip.kind, .files)
        XCTAssertEqual(fileClip.files, files)
        XCTAssertTrue(fileClip.matches("test_doc"))

        f.board.clearContents()
        XCTAssertTrue(f.board.setData(try samplePNG(), forType: .png))
        let imageClip = try XCTUnwrap(store.readCurrent(sourceBundleID: f.source))
        XCTAssertEqual(imageClip.kind, .image)
        XCTAssertEqual(NSBitmapImageRep(data: try XCTUnwrap(imageClip.imageData))?.pixelsWide, 24)
        XCTAssertNil(ClipboardPayload.image(Data("invalid".utf8)).decoded())
        XCTAssertTrue(store.items.isEmpty)
    }

    @MainActor func testImageConversionDoesNotBlockLaterCopiesOrReorderTheirTimestamps() async throws {
        let f = ClipboardFixture()
        defer { f.cleanup() }
        let gate = ClipboardImageGate()
        let started = expectation(description: "first conversion in progress")
        let store = ClipboardStore(vault: f.vault, defaults: f.defaults, pasteboard: f.board,
                                   currentSource: { f.source },
                                   decodeImage: { await gate.decode($0, started: started) }, recognize: { _ in "dummy" })
        store.start()
        defer { store.stop() }
        store.enabled = true
        let a = try samplePNG(width: 31), b = try samplePNG(width: 44)
        f.putImage(a)
        store.poll()
        await fulfillment(of: [started], timeout: 3)
        f.put("middle")
        store.poll()
        f.putImage(b)
        store.poll()
        f.put("newest")
        store.poll()
        XCTAssertEqual(store.items.map(\.text), ["newest", "middle"])
        await gate.resume()
        let deadline = ContinuousClock.now + .seconds(3)
        while store.items.count < 4 && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(store.items.map(\.kind), [.text, .image, .text, .image])
        XCTAssertEqual(store.items.compactMap { $0.imageData.flatMap { NSBitmapImageRep(data: $0)?.pixelsWide } }, [44, 31])
    }

    @MainActor func testSourceSwitchAndExclusionDiscardInFlightAndQueuedImages() async throws {
        let f = ClipboardFixture()
        defer { f.cleanup() }
        let gate = ClipboardImageGate()
        let started = expectation(description: "conversion from outgoing source")
        let store = ClipboardStore(vault: f.vault, defaults: f.defaults, pasteboard: f.board,
                                   currentSource: { f.source },
                                   decodeImage: { await gate.decode($0, started: started) }, recognize: { _ in "dummy" })
        store.start()
        defer { store.stop() }
        store.enabled = true
        let original = try XCTUnwrap(f.source)
        let a = try samplePNG(width: 18), b = try samplePNG(width: 23), c = try samplePNG(width: 32)
        f.putImage(a)
        store.poll()
        await fulfillment(of: [started], timeout: 3)
        f.putImage(b)
        f.source = "org.example.target"
        store.foregroundChanged(to: f.source)
        XCTAssertEqual(store.knownSourceBundleID, original)
        store.excludedApps = original
        XCTAssertNil(store.readCurrent(sourceBundleID: f.source))
        f.putImage(c)
        store.poll()
        f.put("allowed after change")
        store.poll()
        await gate.resume()
        let deadline = ContinuousClock.now + .seconds(3)
        while store.items.count < 2 && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(store.items.map(\.text), ["allowed after change", ""])
        XCTAssertEqual(store.items.compactMap { $0.imageData.flatMap { NSBitmapImageRep(data: $0)?.pixelsWide } }, [32])
        store.stop()
        XCTAssertNil(store.readCurrent(sourceBundleID: f.source))
        store.start()
        XCTAssertEqual(store.items.map(\.text), ["allowed after change", ""])
    }

    @MainActor func testForegroundSwitchDuringPasteboardReadDiscardsUncertainResult() {
        let f = ClipboardFixture()
        defer { f.cleanup() }
        var switchOnNextRead = false
        let store = ClipboardStore(vault: f.vault, defaults: f.defaults, pasteboard: f.board,
                                   currentSource: {
            let result = f.source
            if switchOnNextRead { f.source = "com.apple.Passwords" }
            return result
        })
        store.start()
        defer { store.stop() }
        store.enabled = true
        let allowed = f.source
        f.put("first")
        switchOnNextRead = true
        store.foregroundChanged(to: allowed)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertNil(store.readCurrent(sourceBundleID: allowed))
        f.source = allowed
        f.put("second")
        XCTAssertNil(store.readCurrent(sourceBundleID: allowed))
    }

    @MainActor func testQueuedImagesCannotCrossPrivacyBoundariesOrClearActions() async throws {
        let f = ClipboardFixture()
        defer { f.cleanup() }
        let store = f.store()
        store.start()
        defer { store.stop() }
        store.enabled = true
        let png = try samplePNG()
        f.putImage(png)
        store.poll()
        store.clearUnpinned()
        f.putImage(png)
        store.poll()
        store.enabled = false
        store.enabled = true
        store.temporary = true
        f.putImage(png)
        store.poll()
        XCTAssertEqual(store.readCurrent(sourceBundleID: f.source)?.temporary, true)
        store.temporary = false
        f.putImage(png)
        store.poll()
        store.stop()
        store.start()
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: f.root.path), ["history.bin"])
    }

    @MainActor func testPinsDedupeExpiryAndClearAcrossRelaunch() throws {
        let f = ClipboardFixture()
        defer { f.cleanup() }
        let store = f.store()
        store.start()
        defer { store.stop() }
        store.maxCount = 2
        var pin = ClipItem(kind: .text, text: "pin")
        pin.createdAt = Date().addingTimeInterval(-14 * 86_400)
        store.insert(pin)
        store.togglePin(pin.id)
        var old = ClipItem(kind: .text, text: "old")
        old.createdAt = Date().addingTimeInterval(-2 * 86_400)
        store.insert(old)
        store.retentionDays = 1
        XCTAssertEqual(store.items.map(\.id), [pin.id])
        store.insert(ClipItem(kind: .text, text: "a"))
        store.insert(ClipItem(kind: .text, text: "b"))
        store.insert(ClipItem(kind: .text, text: "c"))
        store.insert(ClipItem(kind: .text, text: "b"))
        XCTAssertEqual(store.items.map(\.text), ["pin", "b", "c"])
        store.stop()
        store.start()
        XCTAssertEqual(store.maxCount, 2)
        XCTAssertEqual(store.retentionDays, 1)
        XCTAssertEqual(store.items.map(\.text), ["pin", "b", "c"])
        store.clearUnpinned()
        XCTAssertEqual(store.items.map(\.id), [pin.id])
        store.remove([pin.id])
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: f.root.path), ["history.bin"])
    }

    @MainActor func testTemporaryPinsAreIsolatedAndNeverPersisted() throws {
        let f = ClipboardFixture()
        defer { f.cleanup() }
        let store = f.store()
        store.start()
        defer { store.stop() }
        let normal = ClipItem(kind: .text, text: "normal")
        store.insert(normal)
        store.togglePin(normal.id)
        let before = try Data(contentsOf: f.root.appendingPathComponent("history.bin"))
        store.temporary = true
        XCTAssertTrue(store.items.isEmpty)
        let transient = ClipItem(kind: .text, text: "temporary")
        store.insert(transient)
        store.togglePin(transient.id)
        store.clearUnpinned()
        let temporaryPin = try XCTUnwrap(store.items.first)
        XCTAssertTrue(temporaryPin.temporary)
        XCTAssertTrue(temporaryPin.pinned)
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.root.appendingPathComponent(transient.id.uuidString + ".clip").path))
        XCTAssertEqual(try Data(contentsOf: f.root.appendingPathComponent("history.bin")), before)
        store.stop()
        store.start()
        XCTAssertTrue(store.temporary)
        XCTAssertTrue(store.items.isEmpty)
        store.temporary = false
        store.insert(temporaryPin)
        XCTAssertEqual(store.items.map(\.id), [normal.id])
    }

    @MainActor func testVaultRejectsTamperingWrongKeyAndMismatchedNameWithoutOverwriting() throws {
        let f = ClipboardFixture()
        defer { f.cleanup() }
        let vault = f.vault
        let plaintext = Data("fake-clipboard-payload".utf8)
        try vault.write(plaintext, name: "a.bin")
        let url = f.root.appendingPathComponent("a.bin")
        let encrypted = try Data(contentsOf: url)
        XCTAssertNil(encrypted.range(of: plaintext))
        XCTAssertEqual(try vault.read("a.bin"), plaintext)
        XCTAssertThrowsError(try vault.read("../invalid"))
        try encrypted.write(to: f.root.appendingPathComponent("b.bin"))
        XCTAssertThrowsError(try vault.read("b.bin"))
        var tampered = encrypted
        tampered[16] ^= 1
        try tampered.write(to: url)
        XCTAssertThrowsError(try vault.read("a.bin"))
        let original = f.store()
        original.start()
        original.insert(ClipItem(kind: .text, text: "persisted sample"))
        original.stop()
        let other = ClipboardStore(vault: LocalVault(directory: f.root, key: SymmetricKey(size: .bits256)),
                                   defaults: f.defaults, pasteboard: f.board, currentSource: { f.source })
        other.start()
        XCTAssertNotNil(other.errorMessage)
        other.insert(ClipItem(kind: .text, text: "incorrect key"))
        other.stop()
        original.start()
        XCTAssertEqual(original.items.map(\.text), ["persisted sample"])
        original.stop()
    }

    @MainActor func testOCRPersistsEncryptedAndLateResultsCannotRestoreDeletedContents() async throws {
        let f = ClipboardFixture()
        defer { f.cleanup() }
        let store = f.store()
        store.start()
        defer { store.stop() }
        let image = ClipItem(kind: .image, imageData: try samplePNG())
        store.insert(image)
        let deadline = ContinuousClock.now + .seconds(3)
        while store.items.first?.indexed != true && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(store.items.first?.matches("サンプル ocr") == true)
        for url in try FileManager.default.contentsOfDirectory(at: f.root, includingPropertiesForKeys: nil) {
            let bytes = try Data(contentsOf: url)
            XCTAssertNil(bytes.range(of: Data("サンプル OCR".utf8)))
            XCTAssertNil(bytes.range(of: try XCTUnwrap(image.imageData)))
        }
        store.stop()
        let started = expectation(description: "new image OCR")
        let restored = f.store { _ in
            started.fulfill()
            try await Task.sleep(for: .milliseconds(50))
            return "late"
        }
        restored.start()
        defer { restored.stop() }
        XCTAssertTrue(restored.items.first?.matches("サンプル OCR") == true)
        restored.remove([image.id])
        let fresh = ClipItem(kind: .image, imageData: try samplePNG())
        restored.insert(fresh)
        await fulfillment(of: [started], timeout: 3)
        restored.remove([fresh.id])
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(restored.items.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: f.root.path), ["history.bin"])
    }

    @MainActor func testMissingCatalogAndRedirectedVaultObjectFailClosed() throws {
        let f = ClipboardFixture()
        defer { f.cleanup() }
        let store = f.store()
        store.start()
        let item = ClipItem(kind: .text, text: "recoverable example")
        store.insert(item)
        store.stop()
        let catalog = f.root.appendingPathComponent("history.bin")
        let moved = f.root.appendingPathComponent("saved.bin")
        try FileManager.default.moveItem(at: catalog, to: moved)
        store.start()
        XCTAssertNotNil(store.errorMessage)
        store.insert(ClipItem(kind: .text, text: "blocked"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: catalog.path))
        store.stop()
        try FileManager.default.createSymbolicLink(at: catalog, withDestinationURL: moved)
        XCTAssertThrowsError(try f.vault.read("history.bin"))
        XCTAssertThrowsError(try f.vault.write(Data(), name: "history.bin"))
        try FileManager.default.removeItem(at: catalog)
        try FileManager.default.moveItem(at: moved, to: catalog)
        store.start()
        XCTAssertEqual(store.items.map(\.id), [item.id])
        store.stop()
    }

    private func samplePNG(width: Int = 24) throws -> Data {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 12,
                                                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                    isPlanar: false, colorSpaceName: .deviceRGB,
                                                    bytesPerRow: 0, bitsPerPixel: 0))
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }
}
