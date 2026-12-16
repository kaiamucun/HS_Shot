import AppKit
import SwiftUI
import XCTest
@testable import HSShot

final class TutorialViewTests: XCTestCase {
    @MainActor func testTutorialPagesFitTheirMinimumWindow() throws {
        let language = AppLanguage.shared
        let previous = language.selection
        defer { language.selection = previous }
        language.selection = .japanese
        try verifyPages(prefix: "tutorial-")
        language.selection = .english
        try verifyPages(prefix: "tutorial-en-")
    }

    @MainActor private func verifyPages(prefix: String) throws {
        _ = NSApplication.shared
        let suite = "HSShot.TutorialViewTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            XCTAssertTrue(defaults.persistentDomain(forName: suite)?.isEmpty ?? true)
        }
        let session = TutorialSession(defaults: defaults)
        session.start(isFixture: false, hasLibrary: false, screenPermission: false)

        let size = TutorialView.size
        XCTAssertLessThanOrEqual(size.width, 1020)
        XCTAssertLessThanOrEqual(size.height, 700)
        let window = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                             backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let states = TutorialStep.allCases.map { ($0, $0.rawValue) } + [
            (.permission, "granted"), (.permission, "paste-only"), (.permission, "screen-only"), (.clipboard, "pasted"), (.snippet, "filled"),
            (.capture, "selected"), (.editing, "arrow"), (.editing, "redact"), (.editing, "text"),
            (.clipboard, "opened"), (.clipboard, "cycling"), (.clipboard, "released"),
            (.capture, "armed"), (.capture, "conflict")
        ]
        var rendered = Set<Data>()
        for (step, name) in states {
            session.go(to: step)
            if ["opened", "cycling", "released"].contains(name) {
                session.resetHistory()
                session.pressHistory()
                if name != "opened" { session.pressHistory() }
                if name == "released" { session.changeModifiers([]) }
            }
            if name == "armed" { session.pressCapture("2") }
            if name == "conflict" {
                session.resetCapture()
                session.captureConflicts = ["2"]
            }
            if name == "pasted" {
                for item in session.history.items { session.history.select(item.id, multiple: true) }
                session.history.paste()
            }
            if name == "filled" { session.recipient = .tanaka }
            if name == "selected" { session.captureSelection = TutorialRegion.example }
            session.editTool = TutorialEditTool(rawValue: name)
            let privacy = PrivacyAccess(check: { pane in
                name == "granted" || (pane == .accessibility ? name == "paste-only" : name == "screen-only")
            }, requestScreen: { XCTFail("Rendering must not request permission"); return false },
               openURL: { _ in XCTFail("Rendering must not open macOS settings"); return false })
            let view = TutorialView(step: step, session: session, privacy: privacy,
                                    openPasteSettings: { XCTFail("Rendering must not open settings") })
            let host = NSHostingView(rootView: view)
            host.sizingOptions = []
            window.contentView = host
            window.setContentSize(size)
            host.layoutSubtreeIfNeeded()
            XCTAssertFalse(window.isVisible, name)
            XCTAssertEqual(host.bounds.size, size, name)
            XCTAssertLessThanOrEqual(host.fittingSize.width, size.width + 1, name)
            XCTAssertLessThanOrEqual(host.fittingSize.height, size.height + 1, name)

            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds), name)
            host.cacheDisplay(in: host.bounds, to: bitmap)
            XCTAssertGreaterThanOrEqual(bitmap.pixelsWide, Int(size.width), name)
            XCTAssertGreaterThanOrEqual(bitmap.pixelsHigh, Int(size.height), name)
            let first = try XCTUnwrap(bitmap.colorAt(x: 0, y: 0), name)
            let hasContent = stride(from: 0, to: bitmap.pixelsHigh, by: 16).contains { y in
                stride(from: 0, to: bitmap.pixelsWide, by: 16).contains { x in
                    bitmap.colorAt(x: x, y: y) != first
                }
            }
            XCTAssertTrue(hasContent, "Blank tutorial page: " + name)
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]), name)
            XCTAssertTrue(rendered.insert(png).inserted, "Duplicate tutorial page: " + name)
            if let directory = ProcessInfo.processInfo.environment["HSSHOT_RENDER_TEST_DIR"], !directory.isEmpty {
                let root = URL(fileURLWithPath: directory, isDirectory: true)
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                try png.write(to: root.appendingPathComponent("\(prefix)\(name).png"), options: .atomic)
            }
            window.contentView = nil
        }
    }
}
