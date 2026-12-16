import AppKit
import XCTest
@testable import HSShot

@MainActor private final class FakePasteDestination: PasteRecipient {
    var canPaste = true
    var focus: PasteFocus = .waiting
    var activation: () -> Bool = { true }
    var activations = 0
    var pasted = 0
    func activateForPaste() -> Bool { activations += 1; return activation() }
    func postPaste() -> Bool { pasted += 1; return true }
}

final class PasteDeliveryTests: XCTestCase {
    @MainActor func testAutoPasteStartsOnButRequiresAnEligibleDestinationAndRespectsOptOut() throws {
        let suite = "Waco.AutoPasteTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            XCTAssertTrue(defaults.persistentDomain(forName: suite)?.isEmpty ?? true)
        }
        let destination = FakePasteDestination()
        let settings = PasteShortcuts(defaults: defaults)
        XCTAssertTrue(settings.autoPaste)
        XCTAssertFalse(settings.canAutoPaste(to: nil))
        XCTAssertTrue(settings.canAutoPaste(to: destination))
        destination.canPaste = false
        XCTAssertFalse(settings.canAutoPaste(to: destination))
        XCTAssertTrue(settings.autoPaste)
        destination.canPaste = true
        settings.autoPaste = false
        XCTAssertFalse(settings.canAutoPaste(to: destination))
        let reopened = PasteShortcuts(defaults: defaults)
        reopened.start()
        defer { reopened.stop() }
        XCTAssertFalse(reopened.autoPaste)
        XCTAssertEqual(reopened.choices[.history], 0)
        XCTAssertFalse(reopened.doubleCopy)
        XCTAssertNil(defaults.object(forKey: "clipboard.enabled"))
        reopened.autoPaste = true
        XCTAssertTrue(PasteShortcuts(defaults: defaults).canAutoPaste(to: destination))
    }

    @MainActor func testOnlyOriginalFocusedRecipientReceivesPasteOnce() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("demo", forType: .string)
        let app = FakePasteDestination()
        app.activation = { [weak app] in app?.focus = .destination; return true }
        let result = await PasteDelivery.deliver(to: app, board: board, change: board.changeCount, delay: .zero)
        XCTAssertEqual(result, .posted)
        XCTAssertEqual(app.activations, 1)
        XCTAssertEqual(app.pasted, 1)
    }

    @MainActor func testRejectsReplacementClipboardAndFocusChanges() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("demo", forType: .string)
        let app = FakePasteDestination()
        app.activation = { [weak app] in
            app?.focus = .destination
            board.clearContents()
            board.setString("replaced", forType: .string)
            return true
        }
        let changed = await PasteDelivery.deliver(to: app, board: board, change: board.changeCount, delay: .zero)
        XCTAssertEqual(changed, .cancelled)
        app.focus = .waiting
        app.activation = { [weak app] in app?.focus = .elsewhere; return true }
        let switched = await PasteDelivery.deliver(to: app, board: board, change: board.changeCount, delay: .zero)
        XCTAssertEqual(switched, .cancelled)
        let stale = await PasteDelivery.deliver(to: app, board: board, change: board.changeCount, delay: .zero)
        XCTAssertEqual(stale, .cancelled)
        XCTAssertEqual(app.activations, 2)
        XCTAssertEqual(app.pasted, 0)
    }

    @MainActor func testCancellationTimeoutPermissionAndActivationFailure() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let app = FakePasteDestination()
        let task = Task { @MainActor in
            await PasteDelivery.deliver(to: app, board: board, change: board.changeCount, delay: .zero)
        }
        task.cancel()
        let cancelled = await task.value
        XCTAssertEqual(cancelled, .cancelled)
        app.canPaste = false
        let denied = await PasteDelivery.deliver(to: app, board: board, change: board.changeCount, delay: .zero)
        XCTAssertEqual(denied, .manual)
        XCTAssertEqual(app.activations, 0)
        app.canPaste = true
        let timeout = await PasteDelivery.deliver(to: app, board: board, change: board.changeCount, delay: .zero)
        XCTAssertEqual(timeout, .manual)
        app.activation = { false }
        let failed = await PasteDelivery.deliver(to: app, board: board, change: board.changeCount, delay: .zero)
        XCTAssertEqual(failed, .manual)
        XCTAssertEqual(app.pasted, 0)
    }

    @MainActor func testAnotherProcessReadsPrivateBoardsUsingAppKit() throws {
        let id = UUID()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(id.uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let boards = ["text", "images", "files"].map {
            NSPasteboard(name: .init("jp.huntersite.hsshot.tests." + id.uuidString + "." + $0))
        }
        defer {
            boards.forEach { $0.releaseGlobally() }
            try? FileManager.default.removeItem(at: root)
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        }
        try PasteBatch([ClipItem(kind: .text, text: " 東京 🐶 "), ClipItem(kind: .text, text: " 東京駅 ")],
                       separator: " / ", trim: true).write(to: boards[0], temporary: true)
        let images = try [24, 48].map { width -> ClipItem in
            let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 36,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0))
            return ClipItem(kind: .image, imageData: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])))
        }
        try PasteBatch(images, separator: "", trim: false).write(to: boards[1])
        let files = try ["二番目.txt", "first.txt"].map { name -> ClipItem in
            let url = root.appendingPathComponent(name)
            try Data("fixture".utf8).write(to: url)
            return ClipItem(kind: .files, files: [url])
        }
        try PasteBatch(files, separator: "", trim: false).write(to: boards[2])
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("scripts/test-paste-receiver.swift")
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/swift")
        child.arguments = [script.path, id.uuidString]
        child.environment = ProcessInfo.processInfo.environment.merging(["CFFIXED_USER_HOME": root.path]) { _, v in v }
        try child.run()
        child.waitUntilExit()
        XCTAssertEqual(child.terminationStatus, 0, "Receiver failed: 3=text, 4=images, 5=files, 6=temporary marker")
    }
}
