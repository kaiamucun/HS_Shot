import AppKit
import SwiftUI
import XCTest
@testable import HSShot

final class TutorialViewTests: XCTestCase {
    @MainActor func testTutorialPagesFitTheirMinimumWindow() throws {
        _ = NSApplication.shared
        let suite = "HSShot.TutorialViewTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            XCTAssertTrue(defaults.persistentDomain(forName: suite)?.isEmpty ?? true)
        }
        let session = TutorialSession(defaults: defaults)
        session.start(isFixture: false, hasLibrary: false, screenPermission: false)

        let size = NSSize(width: 792, height: 488)
        let window = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                             backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let states: [(TutorialStep, Bool)] = [
            (.welcome, false), (.permission, false), (.permission, true),
            (.capture, false), (.editing, false), (.clipboard, false), (.shortcuts, false)
        ]
        XCTAssertEqual(states.filter { !$0.1 }.map { $0.0 }, TutorialStep.allCases)
        var rendered = Set<Data>()
        for (step, granted) in states {
            let name = granted ? "granted" : step.rawValue
            session.go(to: step)
            let view = TutorialView(step: step, session: session, screenPermission: granted,
                                    requestPermission: { XCTFail("Rendering must not request permission") })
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
                try png.write(to: root.appendingPathComponent("tutorial-\(name).png"), options: .atomic)
            }
            window.contentView = nil
        }
    }
}
