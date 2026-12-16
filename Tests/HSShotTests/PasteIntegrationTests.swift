import AppKit
import Carbon
import CryptoKit
import SwiftUI
import XCTest
@testable import HSShot

final class PasteIntegrationTests: XCTestCase {
    @MainActor private func withPanel(_ test: (PastePanelController, NSPasteboard) throws -> Void) throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let board = NSPasteboard.withUniqueName()
        let suite = "HSShot.PasteTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        }
        func vault(_ name: String) -> LocalVault {
            LocalVault(directory: root.appendingPathComponent(name), key: SymmetricKey(size: .bits256))
        }
        let library = try LibraryStore(root: root.appendingPathComponent("Library"))
        let model = AppModel(library: library, recognizeForSearch: { _ in "検索用ダミー" })
        let store = ClipboardStore(vault: vault("Clips"), defaults: defaults, pasteboard: board,
                                   currentSource: { "org.example.fake" }, recognize: { _ in "ダミー" })
        let snippets = SnippetStore(vault: vault("Snippets"))
        let panel = PastePanelController(model: model, store: store, snippets: snippets,
                                         shortcuts: PasteShortcuts(defaults: defaults), board: { board })
        // Never start the controller's real application/key monitors.
        store.start()
        snippets.start()
        defer { panel.stop() }
        try test(panel, board)
    }

    private func fixture() throws -> Data {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 96, pixelsHigh: 72,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        if let pixels = bitmap.bitmapData { memset(pixels, 255, bitmap.bytesPerRow * bitmap.pixelsHigh) }
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }

    @MainActor func testTextOrderTrimSearchPinAndManualFallback() throws {
        try withPanel { panel, board in
            let first = ClipItem(kind: .text, text: "  東京  ")
            let second = ClipItem(kind: .url, text: "https://example.com/tokyo")
            let third = ClipItem(kind: .color, text: "#f0c")
            [first, second, third].forEach(panel.store.insert)
            panel.store.togglePin(first.id)
            XCTAssertEqual(panel.rows.first?.id, first.id)
            panel.kind = .url
            panel.query = "ToKyO"
            XCTAssertEqual(panel.rows.map(\.id), [second.id])
            panel.query = ""
            panel.kind = nil
            panel.selection.toggle(first.id)
            panel.selection.toggle(second.id)
            panel.selection.move(second.id, by: -1)
            panel.trim = true
            panel.separator = .custom
            panel.custom = " / "
            panel.sendSelected(paste: true)
            XCTAssertEqual(board.string(forType: .string), "https://example.com/tokyo / 東京")
            XCTAssertTrue(panel.message?.contains("⌘V") == true)
            XCTAssertNil(panel.previous())
            XCTAssertEqual(panel.previousForSnippet()?.text, "https://example.com/tokyo / 東京")
            board.clearContents()
            board.setString("unknown source", forType: .string)
            XCTAssertNil(panel.previousForSnippet())
            panel.selection.reconcile([first.id])
            XCTAssertEqual(panel.selection.order, [first.id])
            panel.selection.step(1, ids: [first.id, third.id], extending: true)
            XCTAssertEqual(panel.selection.order, [first.id, third.id])
        }
    }

    @MainActor func testOrderedImagesFilesInvalidBatchAndTransientTypes() throws {
        try withPanel { panel, board in
            let data = try fixture()
            let image = ClipItem(kind: .image, imageData: data)
            panel.send([image, image], paste: false)
            XCTAssertEqual(board.pasteboardItems?.compactMap { $0.data(forType: .png) }, [data, data])
            let count = board.changeCount
            panel.send([image, ClipItem(kind: .text, text: "mixed")], paste: false)
            XCTAssertEqual(board.changeCount, count)
            panel.send([ClipItem(kind: .image)], paste: false)
            XCTAssertEqual(board.changeCount, count)
            let root = panel.model.library.root
            let urls = ["two.txt", "one.txt"].map { root.appendingPathComponent($0) }
            for url in urls { try Data("fixture".utf8).write(to: url) }
            panel.store.temporary = true
            panel.send(urls.map { ClipItem(kind: .files, files: [$0]) }, paste: false)
            XCTAssertEqual(board.pasteboardItems?.compactMap { $0.string(forType: .fileURL) }, urls.map(\.absoluteString))
            XCTAssertTrue(board.pasteboardItems?.allSatisfy { $0.types.contains(.init("org.nspasteboard.TransientType")) } == true)
            XCTAssertNil(ClipboardPrivacy(excludedApps: "").read(board, source: "org.example.browser"))
            panel.send(Array(repeating: image, count: 101), paste: false)
            XCTAssertTrue(panel.message?.contains("100") == true)
        }
    }

    @MainActor func testProtectedCaptureHiddenAcrossRestartRescanAndStaleReferences() throws {
        try withPanel { panel, _ in
            let library = panel.model.library
            let image = try XCTUnwrap(NSImage(data: fixture()))
            let raw = try library.add(image: image, title: "secret", protectedSource: true)
            let normal = try library.add(image: image, title: "normal")
            var legacy = normal
            legacy.isProtectedSource = nil
            XCTAssertFalse(legacy.availableToPastePanel)
            XCTAssertTrue(panel.rows.isEmpty)
            panel.includeCaptures = true
            XCTAssertEqual(panel.rows.map(\.id), [normal.id])
            XCTAssertThrowsError(try PasteEntry.capture(raw).resolve(in: library))
            var forged = raw
            forged.isProtectedSource = false
            XCTAssertThrowsError(try PasteEntry.capture(forged).resolve(in: library))
            let reopened = try LibraryStore(root: library.root)
            XCTAssertTrue(reopened.items.first { $0.id == raw.id }?.isProtectedSource == true)
            let recovered = try LibraryRecovery(root: library.root).supplement([], backup: nil)
            XCTAssertTrue(recovered.items.first { $0.id == raw.id }?.isProtectedSource == true)
            let row = try XCTUnwrap(panel.rows.first)
            try library.delete(normal.id)
            XCTAssertThrowsError(try row.resolve(in: library))
            XCTAssertTrue(panel.rows.isEmpty)
        }
    }

    @MainActor func testCopiedImageInMemoryThenProtectedDraftAndRedactedOutput() throws {
        try withPanel { panel, board in
            let model = panel.model
            try model.editCopiedImage(fixture())
            let preview = try XCTUnwrap(model.activeEditorPreviews.values.first)
            let document = try XCTUnwrap(preview.document)
            let window = try XCTUnwrap(NSApp.windows.first { $0.title == L("コピーした画像") + " — Waco" })
            defer { window.close() }
            XCTAssertTrue(model.library.items.isEmpty)
            XCTAssertTrue(model.resumeEditor())
            XCTAssertEqual(model.activeEditorPreviews.count, 1)
            document.add(EditorAnnotation(tool: .redact, points: [CGPoint(x: 7, y: 7), CGPoint(x: 88, y: 66)],
                                          color: .clear, width: 3))
            try EditorWindow.flushAutosaves()
            XCTAssertEqual(preview.item.isProtectedSource, true)
            XCTAssertEqual(preview.item.isDraft, true)
            panel.includeCaptures = true
            XCTAssertTrue(panel.rows.isEmpty)
            let edited = try XCTUnwrap(document.exportedImage())
            let final = try model.saveEditedImage(edited, original: preview.originalItem, document: document, updating: preview)
            XCTAssertEqual(panel.rows.map(\.id), [final.id])
            panel.sendSelected(paste: false)
            let png = try XCTUnwrap(board.data(forType: .png))
            let pixel = try XCTUnwrap(NSBitmapImageRep(data: png)?.colorAt(x: 48, y: 36)?.usingColorSpace(.deviceRGB))
            XCTAssertEqual(pixel.redComponent, 0, accuracy: 0.01)
            XCTAssertEqual(pixel.alphaComponent, 1, accuracy: 0.01)
            XCTAssertNil(board.data(forType: .fileURL))
            XCTAssertNotNil(try model.library.editableProject(for: final))
        }
    }

    @MainActor func testTemporarySwitchClearsEditsAndRemovesLibraryAndSnippetPaths() throws {
        try withPanel { panel, board in
            let image = try XCTUnwrap(NSImage(data: fixture()))
            try panel.model.library.add(image: image, title: "normal")
            var clip = ClipItem(kind: .image, imageData: try fixture())
            clip.ocr = "ダミー🎉東京"
            panel.recognize(clip)
            XCTAssertEqual(panel.tab, .editor)
            panel.selectionRange = (panel.text as NSString).range(of: "🎉東京")
            XCTAssertEqual(panel.selectedText, "🎉東京")
            panel.send([ClipItem(kind: .text, text: try XCTUnwrap(panel.selectedText))], paste: false)
            XCTAssertEqual(board.string(forType: .string), "🎉東京")
            panel.media = clip
            panel.store.temporary = true
            panel.resetPrivateState()
            XCTAssertNil(panel.media)
            XCTAssertTrue(panel.text.isEmpty)
            panel.includeCaptures = true
            XCTAssertTrue(panel.rows.isEmpty)
            panel.registerSnippet(clip)
            XCTAssertNil(panel.snippets.draft)
        }
    }

    @MainActor func testPanelSearchUsesRenderedOCRButNeverScansSharingOriginal() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try LibraryStore(root: root)
        let image = try XCTUnwrap(NSImage(data: fixture()))
        let raw = try library.add(image: image, title: "private", protectedSource: true)
        let safe = try library.add(image: image, title: "safe")
        let model = AppModel(library: library) { url in
            XCTAssertNotEqual(url.lastPathComponent, raw.filename)
            return "受付番号 583"
        }
        for _ in 0..<100 where model.textIndex.isIndexing { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(model.textIndex.isIndexing)
        var copy = ClipItem(kind: .image, imageData: try fixture())
        copy.ocr = "控え 583"
        let rows = PasteEntry.results(clips: [copy], library: library, index: model.textIndex,
                                      query: "583", kind: .image, includeCaptures: true, temporary: false)
        XCTAssertEqual(Set(rows.map(\.id)), [safe.id, copy.id])
    }

    @MainActor func testOriginShortcutDefaultsGestureAndMultiscreenPlacement() throws {
        var origin = ManualCopyOrigin(foreground: "com.apple.Passwords", count: 5)
        origin.observe("org.example.browser", count: 6)
        origin.observe("jp.huntersite.hsshot", count: 6)
        XCTAssertEqual(origin.source, "com.apple.Passwords")
        XCTAssertFalse(ClipboardPrivacy(excludedApps: "").allows(origin.source))
        var gesture = DoubleCopyGesture()
        XCTAssertFalse(gesture.press(time: 0, app: "app.a"))
        XCTAssertFalse(gesture.press(time: 0.1, app: "app.b"))
        XCTAssertTrue(gesture.press(time: 0.3, app: "app.b"))
        XCTAssertFalse(gesture.press(time: 0.4, app: "app.b"))
        gesture.cancel()
        XCTAssertFalse(gesture.press(time: 0.5, app: "app.b"))
        let desktop = CGRect(x: -1440, y: -200, width: 1440, height: 900)
        let size = CGSize(width: 850, height: 540)
        for point in [CGPoint(x: -1440, y: 699), CGPoint(x: -1, y: -199)] {
            let origin = PastePanelController.origin(pointer: point, visible: desktop, size: size)
            XCTAssertTrue(desktop.contains(CGRect(origin: origin, size: size)))
        }
        try withPanel { panel, _ in
            panel.shortcuts.start()
            XCTAssertFalse(panel.shortcuts.doubleCopy)
            XCTAssertEqual(panel.shortcuts.choices[.commands], 1)
            for action in [PasteAction.history, .resume, .sampler] {
                XCTAssertEqual(panel.shortcuts.choices[action], 0)
            }
            panel.shortcuts.choose(0, for: .commands)
            XCTAssertEqual(panel.shortcuts.choices[.commands], 0)
        }
    }
}

extension PasteIntegrationTests {
    @MainActor func testQuickHistoryStartsWithRecentCopiesOnlyAndKeepsTheChosenItemInDetails() throws {
        try withPanel { panel, board in
            let change = board.changeCount
            var old = ClipItem(kind: .text, text: "東京 1")
            old.createdAt.addTimeInterval(-120)
            let latest = ClipItem(kind: .url, text: "https://example.org")
            let image = try XCTUnwrap(NSImage(data: fixture()))
            _ = try panel.model.library.add(image: image, title: "画面")
            [old, latest].forEach(panel.store.insert)
            panel.store.togglePin(old.id)
            panel.kind = .image
            panel.includeCaptures = true
            panel.lengthFilter = PasteLengthFilter(minimum: 100)
            panel.query = "古い検索"
            panel.selection.toggle(old.id)
            let window = panel.preparePanel(quick: true)
            XCTAssertTrue(window.styleMask.contains(.nonactivatingPanel))
            XCTAssertTrue(window.canBecomeKey)
            XCTAssertFalse(window.isVisible)
            XCTAssertLessThan(window.frame.width, 500)
            XCTAssertEqual(panel.rows.map(\.id), [latest.id, old.id])
            XCTAssertTrue(panel.selection.order.isEmpty)
            _ = panel.preparePanel(quick: false)
            XCTAssertEqual(panel.rows.first?.id, old.id)
            XCTAssertEqual(panel.selectedEntries(in: panel.rows).first?.id, latest.id)
            _ = panel.preparePanel(quick: true)
            panel.quickPinnedOnly = true
            XCTAssertEqual(panel.rows.map(\.id), [old.id])
            panel.quickPinnedOnly = false
            panel.query = "example"
            panel.selection.focus(latest.id)
            let details = panel.preparePanel(quick: false)
            XCTAssertFalse(details.styleMask.contains(.nonactivatingPanel))
            XCTAssertEqual(panel.query, "example")
            XCTAssertEqual(panel.selectedEntries(in: panel.rows).first?.id, latest.id)
            panel.query = ""
            XCTAssertEqual(panel.rows.map(\.id), [old.id, latest.id])
            XCTAssertEqual(board.changeCount, change)
        }
    }

    @MainActor func testEmptyPinnedViewAndModifiedClicksCannotActOnUnrelatedItems() throws {
        try withPanel { panel, board in
            let clip = ClipItem(kind: .text, text: "検索対象")
            panel.store.insert(clip)
            let initial = board.changeCount
            _ = panel.preparePanel(quick: true)
            panel.chooseQuickHistory(clip.id, modifiers: .control)
            panel.chooseQuickHistory(clip.id, modifiers: [.option, .command])
            panel.quickPinnedOnly = true
            XCTAssertTrue(panel.rows.isEmpty)
            XCTAssertTrue(panel.handleHistoryKey(kVK_Delete, flags: .command, textSelected: false, repeated: false))
            XCTAssertNil(panel.deletion)
            XCTAssertTrue(panel.isQuickHistory)
            panel.chooseQuickHistory(clip.id, modifiers: .command)
            XCTAssertTrue(panel.selection.order.isEmpty)
            XCTAssertEqual(board.changeCount, initial)
        }
    }

    @MainActor func testQuickHistoryCyclesChronologicallyAndNeverPastesAStaleClick() throws {
        try withPanel { panel, board in
            var old = ClipItem(kind: .text, text: "ピン")
            old.createdAt.addTimeInterval(-120)
            var previous = ClipItem(kind: .text, text: "ひとつ前")
            previous.createdAt.addTimeInterval(-60)
            let latest = ClipItem(kind: .text, text: "最新")
            [old, previous, latest].forEach(panel.store.insert)
            panel.store.togglePin(old.id)
            _ = panel.preparePanel(quick: true)
            let initial = board.changeCount
            panel.recordHistoryPress([.command, .shift])
            panel.historyModifiersChanged([])
            XCTAssertEqual(board.changeCount, initial)
            panel.recordHistoryPress([.command, .shift])
            panel.recordHistoryPress([.command, .shift])
            panel.historyModifiersChanged([])
            XCTAssertEqual(board.string(forType: .string), previous.text)
            _ = panel.preparePanel(quick: true)
            panel.query = "最新"
            let count = board.changeCount
            panel.chooseQuickHistory(old.id)
            panel.store.remove([latest.id])
            panel.chooseQuickHistory(latest.id)
            XCTAssertEqual(board.changeCount, count)
            panel.query = ""
            panel.chooseQuickHistory(old.id)
            XCTAssertEqual(board.string(forType: .string), old.text)
        }
    }

    @MainActor func testAutoPasteOffStillCopiesAQuickSelectionAndDoesNotChangeCollection() throws {
        try withPanel { panel, board in
            panel.shortcuts.autoPaste = false
            panel.store.insert(ClipItem(kind: .text, text: "手動で貼り付け"))
            _ = panel.preparePanel(quick: true)
            XCTAssertFalse(panel.canPasteDirectly)
            XCTAssertTrue(panel.handleHistoryKey(kVK_Return, flags: [], textSelected: false, repeated: false))
            XCTAssertEqual(board.string(forType: .string), "手動で貼り付け")
            XCTAssertTrue(panel.message?.contains("⌘V") == true)
            XCTAssertFalse(panel.store.enabled)
        }
    }

    @MainActor func testQuickSearchAndNumberKeysUseOnlyVisibleTemporaryClips() throws {
        try withPanel { panel, board in
            let saved = ClipItem(kind: .text, text: "東京 通常")
            panel.store.insert(saved)
            panel.store.temporary = true
            var image = ClipItem(kind: .image, imageData: try fixture())
            image.ocr = "東京 写真"
            image.indexed = true
            panel.store.insert(image)
            panel.store.insert(ClipItem(kind: .text, text: "神戸"))
            _ = panel.preparePanel(quick: true)
            panel.query = "東京"
            XCTAssertEqual(panel.rows.map(\.id), [image.id])
            let initial = board.changeCount
            panel.chooseQuickHistory(saved.id)
            XCTAssertEqual(board.changeCount, initial)
            XCTAssertTrue(panel.handleHistoryKey(kVK_ANSI_1, flags: .command, textSelected: false, repeated: false))
            XCTAssertEqual(board.data(forType: .png), image.imageData)
            XCTAssertTrue(board.types?.contains(.init("org.nspasteboard.TransientType")) == true)
        }
    }

    @MainActor func testQuickHistoryRendersInBothLanguagesWithoutWritingToTheBoard() throws {
        let language = AppLanguage.shared
        let original = language.selection
        defer { language.selection = original }
        for choice in [AppLanguage.Selection.japanese, .english] {
            language.selection = choice
            try withPanel { panel, board in
                let change = board.changeCount
                let window = panel.preparePanel(quick: true)
                let host = try XCTUnwrap(window.contentView)
                @MainActor func snapshot(_ name: String) throws {
                    host.layoutSubtreeIfNeeded()
                    XCTAssertLessThanOrEqual(host.fittingSize.width, window.frame.width + 1)
                    XCTAssertLessThanOrEqual(host.fittingSize.height, window.frame.height + 1)
                    let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: rep)
                    if let directory = ProcessInfo.processInfo.environment["HSSHOT_RENDER_TEST_DIR"] {
                        let path = URL(fileURLWithPath: directory).appendingPathComponent("quick-\(choice.rawValue)-\(name).png")
                        try rep.representation(using: .png, properties: [:])?.write(to: path)
                    }
                }
                try snapshot("empty")
                let clips = [
                    ClipItem(kind: .text, text: "明日の打ち合わせは 14 時からです。"),
                    ClipItem(kind: .url, text: "https://example.org/design/clipboard"),
                    ClipItem(kind: .color, text: "#2E6EDD"),
                    ClipItem(kind: .files, files: [URL(fileURLWithPath: "/tmp/新規提案書.pdf")]),
                    ClipItem(kind: .text, text: String(repeating: "長い文章の例。", count: 40) + "東京オフィスに集合"),
                    ClipItem(kind: .text, text: "東京駅からのアクセス"),
                    ClipItem(kind: .text, text: "Follow up on the design review"),
                    ClipItem(kind: .text, text: "サンプル")
                ]
                for (offset, var clip) in clips.enumerated() {
                    clip.createdAt.addTimeInterval(Double(-60 * offset))
                    panel.store.insert(clip)
                }
                panel.store.togglePin(clips[3].id)
                try snapshot("list")
                panel.query = "東京"
                try snapshot("search")
                XCTAssertEqual(board.changeCount, change)
                XCTAssertFalse(window.isVisible)
            }
        }
    }

    @MainActor func testSpaceExpandsHistoryWithoutTakingSpacesFromSearchOrEditing() throws {
        try withPanel { panel, board in
            panel.store.insert(ClipItem(kind: .text, text: "さんぽ 犬"))
            let change = board.changeCount
            @MainActor func space(_ flags: NSEvent.ModifierFlags = [], repeatKey: Bool = false) -> Bool {
                panel.handleHistoryKey(kVK_Space, flags: flags, textSelected: false, repeated: repeatKey)
            }
            XCTAssertTrue(space())
            XCTAssertTrue(panel.expanded)
            XCTAssertTrue(space(repeatKey: true))
            XCTAssertTrue(panel.expanded)
            XCTAssertFalse(space(.command))
            panel.query = "さんぽ"
            XCTAssertFalse(space())
            panel.query = ""
            XCTAssertTrue(space())
            XCTAssertFalse(panel.expanded)
            panel.toggleExpanded()
            panel.tab = .editor
            XCTAssertFalse(panel.expanded)
            XCTAssertEqual(board.changeCount, change)
        }
    }

    func testLargePanelStaysInsideSecondaryDisplayAndNeverShrinksOnExpansion() {
        let screen = CGRect(x: -1440, y: -210, width: 1440, height: 865)
        let start = CGRect(x: -870, y: -200, width: 850, height: 548)
        let frame = PastePanelController.expandedFrame(start, visible: screen)
        XCTAssertTrue(screen.contains(frame))
        XCTAssertGreaterThan(frame.height, start.height)
        XCTAssertGreaterThan(frame.width, start.width)
        XCTAssertEqual(PastePanelController.expandedFrame(screen, visible: screen), screen)
    }

    @MainActor func testRepeatedHistoryKeyPastesOnlyTheCycledItemOnRelease() throws {
        try withPanel { panel, board in
            let first = ClipItem(kind: .text, text: "first")
            let second = ClipItem(kind: .text, text: "second")
            panel.store.insert(second)
            panel.store.insert(first)
            panel.store.togglePin(first.id)
            let initial = board.changeCount
            let keys: NSEvent.ModifierFlags = [.shift, .command]
            panel.recordHistoryPress(keys)
            panel.historyModifiersChanged([])
            XCTAssertEqual(board.changeCount, initial)
            panel.recordHistoryPress(keys)
            panel.recordHistoryPress(keys)
            XCTAssertEqual(panel.selection.cursor, second.id)
            panel.historyModifiersChanged(.command)
            XCTAssertEqual(board.changeCount, initial)
            panel.historyModifiersChanged([])
            XCTAssertEqual(board.string(forType: .string), "second")
            let after = board.changeCount
            panel.historyModifiersChanged([])
            XCTAssertEqual(board.changeCount, after)
            panel.recordHistoryPress(keys)
            panel.recordHistoryPress(keys)
            XCTAssertEqual(panel.selection.cursor, first.id)
            panel.historyModifiersChanged([])
            XCTAssertEqual(board.string(forType: .string), "first")
        }
    }

    @MainActor func testHistoryNeedsDistinctVPressesAndRejectsOutOfOrderEvents() throws {
        try withPanel { panel, board in
            let first = ClipItem(kind: .text, text: "先頭")
            let next = ClipItem(kind: .text, text: "次")
            panel.store.insert(first)
            panel.store.insert(next)
            panel.store.togglePin(first.id)
            let initial = board.changeCount
            var gesture = HistoryKeyGesture()
            @MainActor func key(_ pressed: Bool, _ time: TimeInterval) {
                if gesture.receive(pressed: pressed, at: time) {
                    panel.recordHistoryPress([.command, .shift], at: time)
                }
            }
            key(true, 1)
            key(true, 1.1)
            key(false, 0.9)
            key(true, 1.2)
            XCTAssertFalse(panel.pastingOnRelease)
            key(false, 1.3)
            key(true, 1.4)
            key(true, 1.5)
            key(false, 1.6)
            XCTAssertEqual(panel.selection.cursor, next.id)
            XCTAssertTrue(panel.pastingOnRelease)
            XCTAssertEqual(board.changeCount, initial)
            panel.historyModifiersChanged(.shift, at: 1.7)
            panel.historyModifiersChanged([], at: 1.8)
            XCTAssertEqual(board.string(forType: .string), next.text)
        }
    }

    @MainActor func testRepressingModifierOrReceivingStaleReleaseCancelsPaste() throws {
        try withPanel { panel, board in
            panel.store.insert(ClipItem(kind: .text, text: "候補"))
            let original = board.changeCount
            let chord: NSEvent.ModifierFlags = [.option, .control, .command]
            @MainActor func arm() {
                panel.recordHistoryPress(chord, at: 10)
                panel.recordHistoryPress(chord, at: 11)
                XCTAssertTrue(panel.pastingOnRelease)
            }
            arm()
            panel.historyModifiersChanged([.option, .command], at: 12)
            panel.historyModifiersChanged(chord, at: 13)
            XCTAssertFalse(panel.pastingOnRelease)
            panel.historyModifiersChanged([], at: 14)
            arm()
            panel.historyModifiersChanged([], at: 10.5)
            XCTAssertFalse(panel.pastingOnRelease)
            panel.historyModifiersChanged([], at: 12)
            arm()
            panel.historyModifiersChanged(.option, at: 13)
            panel.historyModifiersChanged([], at: 12)
            XCTAssertFalse(panel.pastingOnRelease)
            XCTAssertEqual(board.changeCount, original)
        }
    }

    @MainActor func testCyclingCannotPasteStaleOrReplacedItems() throws {
        try withPanel { panel, board in
            let first = ClipItem(kind: .text, text: "1")
            let second = ClipItem(kind: .text, text: "2")
            panel.store.insert(second)
            panel.store.insert(first)
            panel.store.togglePin(first.id)
            @MainActor func cycle() {
                panel.selection = PasteSelection(cursor: first.id)
                for _ in 0..<2 { panel.recordHistoryPress([.option, .command]) }
            }
            cycle()
            board.clearContents()
            board.setString("new", forType: .string)
            let change = board.changeCount
            panel.historyModifiersChanged([])
            cycle()
            panel.historyModifiersChanged([.control, .command])
            panel.historyModifiersChanged([])
            cycle()
            panel.hide()
            panel.historyModifiersChanged([])
            cycle()
            panel.selection.toggle(first.id)
            panel.historyModifiersChanged([])
            cycle()
            panel.store.remove([second.id])
            panel.historyModifiersChanged([])
            XCTAssertEqual(board.changeCount, change)
            XCTAssertEqual(board.string(forType: .string), "new")
        }
    }

    @MainActor func testLengthFilterComposesWithSearchAndResetsForPrivateHistory() throws {
        try withPanel { panel, _ in
            let short = ClipItem(kind: .text, text: "散歩🐕")
            let long = ClipItem(kind: .text, text: "散歩に行こう")
            let image = try panel.model.library.add(image: XCTUnwrap(NSImage(data: fixture())), title: "散歩")
            [short, long].forEach(panel.store.insert)
            panel.includeCaptures = true
            panel.query = "散歩"
            XCTAssertTrue(panel.rows.contains { $0.id == image.id })
            panel.selection.toggle(short.id)
            panel.lengthFilter = PasteLengthFilter(minimum: 4)
            XCTAssertEqual(panel.rows.map(\.id), [long.id])
            XCTAssertEqual(panel.selectedEntries(in: panel.rows).map(\.id), [short.id])
            panel.kind = .url
            XCTAssertTrue(panel.rows.isEmpty)
            panel.resetPrivateState()
            XCTAssertFalse(panel.lengthFilter.isActive)
            XCTAssertEqual(panel.rows.count, 2)
        }
    }

    @MainActor func testLanguageSwitchKeepsClipboardContentsAndOpenDraft() throws {
        let language = AppLanguage.shared
        let initial = language.selection
        defer { language.selection = initial }
        language.selection = .japanese
        try withPanel { panel, board in
            let clip = ClipItem(kind: .text, text: "テキスト")
            panel.store.insert(clip)
            panel.edit(clip)
            panel.text += " 日本語"
            panel.selectionRange = NSRange(location: 0, length: 4)
            let session = panel.editorSession
            XCTAssertFalse(panel.copy([]))
            XCTAssertEqual(panel.message, "コピーする内容がありません。")
            let revision = board.changeCount
            let files = ClipItem(kind: .files, files: [URL(fileURLWithPath: "/tmp/100%@.txt"),
                                                       URL(fileURLWithPath: "/tmp/東京.txt")])
            XCTAssertEqual(panel.draftTitle, "テキスト")
            XCTAssertEqual(PasteTab.history.title, "コピー履歴")

            language.selection = .english
            XCTAssertEqual(panel.draftTitle, "Text")
            XCTAssertEqual(panel.message, "Nothing to copy.")
            XCTAssertEqual(PasteTab.history.title, "Clipboard History")
            XCTAssertEqual(PasteSeparator.line.title, "New Line")
            XCTAssertEqual(PasteSeparator.line.value(""), "\n")
            XCTAssertEqual(files.title, "100%@.txt and 1 more")
            XCTAssertEqual(LF("%@文字", 1), "1 character")
            XCTAssertEqual(LF("%@文字", 2), "2 characters")
            XCTAssertEqual(panel.text, "テキスト 日本語")
            XCTAssertEqual(panel.selectedText, "テキスト")
            XCTAssertEqual(panel.rows.first?.title, "テキスト")

            language.selection = .japanese
            XCTAssertEqual(panel.draftTitle, "テキスト")
            XCTAssertEqual(files.title, "100%@.txt ほか1件")
            XCTAssertEqual(panel.editorSession, session)
            XCTAssertEqual(board.changeCount, revision)
        }
    }

    @MainActor func testPanelTabsFitTheirMinimumWindow() throws {
        let language = AppLanguage.shared
        let initial = language.selection
        defer { language.selection = initial }
        for choice in [AppLanguage.Selection.japanese, .english] {
            language.selection = choice
            try checkPanelLayout(prefix: choice == .english ? "en-" : "")
        }
    }

    @MainActor private func checkPanelLayout(prefix: String) throws {
        try withPanel { panel, _ in
            let text = ClipItem(kind: .text, text: "プロジェクトの進捗\n本日の作業内容をまとめました。\nご確認をお願いいたします。")
            panel.store.insert(ClipItem(kind: .url, text: "https://example.com/review"))
            panel.store.insert(ClipItem(kind: .color, text: "#2E6EDD"))
            panel.store.insert(text)
            panel.store.togglePin(text.id)
            panel.beginText(text.text, title: L("画像の認識結果"))
            try panel.snippets.save(Snippet(kind: .text, title: "日報", body: "本日の記録 {{date}}"))
            let size = NSSize(width: 780, height: 460)
            let frame = NSRect(origin: .zero, size: size)
            let window = NSPanel(contentRect: frame, styleMask: [.titled, .closable, .resizable],
                                 backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let extra = PasteTab.allCases.count
            for (i, tab) in (PasteTab.allCases + [.tools, .history, .editor, .history, .history]).enumerated() {
                panel.tab = tab
                if i == extra { panel.media = ClipItem(kind: .image, imageData: try fixture()) }
                if i == extra + 1 {
                    panel.selection.toggle(text.id)
                    panel.selection.toggle(panel.store.items.last!.id)
                    panel.separator = .custom
                }
                if i == extra + 2 {
                    panel.findInEditor = true
                    panel.selectionRange = NSRange(location: 0, length: 3)
                }
                if i == extra + 3 {
                    panel.selection = PasteSelection()
                    panel.toggleExpanded()
                    panel.lengthFilter = PasteLengthFilter(minimum: 5)
                }
                if i == extra + 4 {
                    panel.toggleExpanded()
                    panel.lengthFilter = PasteLengthFilter()
                    panel.kind = .url
                }
                let host = NSHostingView(rootView: PastePanelView(controller: panel))
                host.sizingOptions = []
                window.contentView = host
                window.setContentSize(size)
                host.layoutSubtreeIfNeeded()
                XCTAssertLessThanOrEqual(host.fittingSize.width, size.width + 1, tab.rawValue)
                XCTAssertLessThanOrEqual(host.fittingSize.height, size.height + 1, tab.rawValue)
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                XCTAssertGreaterThanOrEqual(bitmap.pixelsWide, Int(size.width))
                if let directory = ProcessInfo.processInfo.environment["HSSHOT_RENDER_TEST_DIR"] {
                    let url = URL(fileURLWithPath: directory).appendingPathComponent(prefix + "\(i)-\(tab).png")
                    try bitmap.representation(using: .png, properties: [:])?.write(to: url)
                }
                window.contentView = nil
            }
        }
    }
}

extension PasteIntegrationTests {
    @MainActor func testSelectionSurvivesFilterAndCombinesOnlyStillAvailableClips() throws {
        try withPanel { panel, board in
            let red = ClipItem(kind: .text, text: "  赤  ")
            let green = ClipItem(kind: .text, text: "緑")
            let blue = ClipItem(kind: .text, text: "青")
            [blue, green, red].forEach(panel.store.insert)
            panel.selection.toggle(red.id)
            panel.query = "青"
            panel.selection.reconcile(panel.rows.map(\.id), available: Set(panel.availableEntries.map(\.id)))
            panel.selection.toggle(blue.id)
            panel.query = "一致なし"
            XCTAssertTrue(panel.rows.isEmpty)
            panel.selection.reconcile([], available: Set(panel.availableEntries.map(\.id)))
            panel.selection.move(blue.id, to: red.id)
            panel.separator = .blank
            panel.trim = true
            panel.editCombined()
            XCTAssertEqual(panel.tab, .editor)
            XCTAssertEqual(panel.text, "青\n\n赤")
            panel.tab = .history
            panel.sendSelected(paste: false)
            XCTAssertEqual(board.string(forType: .string), panel.text)
            let previous = board.changeCount
            panel.store.remove([red.id])
            panel.sendSelected(paste: false)
            XCTAssertEqual(board.changeCount, previous)
            panel.selection.reconcile([], available: Set(panel.availableEntries.map(\.id)))
            XCTAssertEqual(panel.selection.order, [blue.id])
            panel.requestDeletion()
            panel.selection.toggle(green.id)
            XCTAssertEqual(panel.deletion, [blue.id])
        }
    }

    @MainActor func testLocalShortcutsRespectSelectedTextAndIgnoreRepeat() throws {
        try withPanel { panel, board in
            let first = ClipItem(kind: .text, text: "first")
            let second = ClipItem(kind: .text, text: "second")
            panel.store.insert(first)
            panel.store.insert(second)
            panel.store.togglePin(first.id)
            let previous = board.changeCount
            @MainActor func key(_ code: Int, selected: Bool = false, repeated: Bool = false) -> Bool {
                panel.handleHistoryKey(code, flags: .command, textSelected: selected, repeated: repeated)
            }
            XCTAssertFalse(key(kVK_ANSI_C, selected: true))
            XCTAssertTrue(key(kVK_ANSI_2, repeated: true))
            XCTAssertTrue(key(kVK_ANSI_9))
            XCTAssertEqual(board.changeCount, previous)
            XCTAssertTrue(key(kVK_ANSI_2))
            XCTAssertEqual(board.string(forType: .string), "second")
            XCTAssertEqual(panel.selection.cursor, second.id)
            XCTAssertTrue(key(kVK_UpArrow))
            XCTAssertTrue(key(kVK_ANSI_C))
            XCTAssertEqual(board.string(forType: .string), "first")
            panel.query = "first"
            XCTAssertFalse(key(kVK_Delete))
            XCTAssertNil(panel.deletion)
            panel.query = ""
            XCTAssertTrue(key(kVK_Delete))
            XCTAssertEqual(panel.deletion, [first.id])
            XCTAssertEqual(panel.store.items.count, 2)
        }
    }

    func testExtendingReversingAndDraggingPreservesManualChoices() {
        let ids = (0..<6).map { _ in UUID() }
        var selection = PasteSelection()
        selection.toggle(ids[5])
        selection.focus(ids[2])
        selection.extend(to: ids[4], ids: ids)
        XCTAssertEqual(selection.order, [ids[5], ids[2], ids[3], ids[4]])
        selection.step(-1, ids: ids, extending: true)
        XCTAssertEqual(selection.order, [ids[5], ids[2], ids[3]])
        selection.extend(to: ids[0], ids: ids)
        XCTAssertEqual(selection.order, [ids[5], ids[2], ids[1], ids[0]])
        selection.move(ids[5], to: ids[0])
        XCTAssertEqual(selection.order, [ids[2], ids[1], ids[0], ids[5]])
        selection.move(UUID(), to: ids[1])
        XCTAssertEqual(selection.order.count, 4)
    }

    @MainActor func testEditorFindReplaceWithUnicodeUndoAndStaleInput() throws {
        _ = NSApplication.shared
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 230))
        let window = NSWindow(contentRect: view.bounds, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        let original = "🐶 東京・大阪・東京"
        view.isRichText = false
        view.allowsUndo = true
        view.string = original
        let search = PasteEditorSearch()
        search.editor = view
        search.term = "東京"
        search.replacement = "京都"
        let hits = PastePreviewMatches(text: view.string, query: search.term)
        search.apply(hits)
        XCTAssertEqual(view.selectedRange(), hits.ranges.first)
        search.advance(-1)
        XCTAssertEqual(view.selectedRange(), hits.ranges.last)
        try search.replace(all: false)
        XCTAssertEqual(view.string, "🐶 東京・大阪・京都")
        XCTAssertFalse(search.hasMatch)
        search.apply(hits)
        try search.replace(all: true)
        XCTAssertEqual(view.string, "🐶 東京・大阪・京都")
        view.string = original
        search.apply(hits)
        view.undoManager?.removeAllActions()
        try search.replace(all: true)
        XCTAssertEqual(view.string, "🐶 京都・大阪・京都")
        view.undoManager?.undo()
        XCTAssertEqual(view.string, original)
        search.apply(PastePreviewMatches(text: view.string, query: search.term, limit: 1))
        XCTAssertThrowsError(try search.replace(all: true))
        XCTAssertEqual(view.string, original)
        search.clear()
        XCTAssertFalse(search.hasMatch)
        XCTAssertTrue(search.term.isEmpty)
        XCTAssertTrue(search.replacement.isEmpty)
    }
}

extension PasteIntegrationTests {
    @MainActor func testTemporaryEditorUsesMarkedPrivateBoardForKeyboardCopyAndCut() throws {
        try withPanel { panel, board in
            panel.store.temporary = true
            panel.beginText("🐶 東京駅に集合", title: "編集")
            let host = NSHostingView(rootView: PasteTextEditor(controller: panel, store: panel.store))
            let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 780, height: 380),
                                 styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.close() }
            host.layoutSubtreeIfNeeded()
            @MainActor func findEditor(_ view: NSView) -> NSTextView? {
                if let editor = view as? NSTextView, editor.isEditable, !editor.isFieldEditor { return editor }
                for child in view.subviews { if let editor = findEditor(child) { return editor } }
                return nil
            }
            let view = try XCTUnwrap(findEditor(host))
            let range = (view.string as NSString).range(of: "東京駅")
            view.setSelectedRange(range)
            view.copy(nil)
            XCTAssertEqual(board.string(forType: .string), "東京駅")
            XCTAssertTrue(board.types?.contains(.init("org.nspasteboard.TransientType")) == true)
            XCTAssertEqual(view.string, "🐶 東京駅に集合")
            view.cut(nil)
            XCTAssertEqual(view.string, "🐶 に集合")
            XCTAssertEqual(panel.text, "🐶 に集合")
            XCTAssertTrue(board.types?.contains(.init("org.nspasteboard.TransientType")) == true)
            let manager = try XCTUnwrap(view.undoManager)
            XCTAssertTrue(manager.canUndo)
            manager.undo()
            XCTAssertEqual(view.string, "🐶 東京駅に集合")
            XCTAssertEqual(panel.text, "🐶 東京駅に集合")
            manager.redo()
            XCTAssertEqual(view.string, "🐶 に集合")
            XCTAssertEqual(panel.text, "🐶 に集合")
            panel.send([ClipItem(kind: .text, text: panel.text)], paste: false)
            XCTAssertEqual(board.string(forType: .string), view.string)
            XCTAssertTrue(panel.store.items.isEmpty)
        }
    }
}
