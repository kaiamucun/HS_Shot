import AppKit
import CryptoKit
import SwiftUI
import XCTest
@testable import HSShot

final class WorkspaceHomeTests: XCTestCase {
    @MainActor private func withHome(_ body: (AppModel, TutorialSession, PastePanelController) throws -> Void) throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let board = NSPasteboard.withUniqueName()
        let suite = "HSShot.HomeTests." + UUID().uuidString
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
        let model = AppModel(library: library, recognizeForSearch: { _ in "" })
        model.section = .home
        let store = ClipboardStore(vault: vault("Clips"), defaults: defaults, pasteboard: board,
                                   currentSource: { "org.example.fixture" }, recognize: { _ in "" })
        let panel = PastePanelController(model: model, store: store, snippets: SnippetStore(vault: vault("Snippets")),
                                         shortcuts: PasteShortcuts(defaults: defaults), board: { board })
        store.start()
        defer { panel.stop() }
        let change = board.changeCount
        try body(model, TutorialSession(defaults: defaults), panel)
        XCTAssertEqual(board.changeCount, change)
    }

    @MainActor func testHomeRendersWithoutCollectingAndFitsBothWindowSizes() throws {
        try withHome { model, tutorial, paste in
            // XCTest's bundle carries the Xcode build number. Use the version shipped in the app.
            let plist = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/Info.plist")
            let values = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil)
            let version = try XCTUnwrap((values as? [String: Any])?["CFBundleShortVersionString"] as? String)
            let workspace = WorkspaceView(model: model, tutorial: tutorial, paste: paste, version: version)
            for size in [NSSize(width: 1020, height: 700), NSSize(width: 1180, height: 800)] {
                try render(workspace, size: size, file: "home-\(Int(size.width))")
            }
            XCTAssertFalse(paste.store.enabled)
            XCTAssertTrue(paste.store.items.isEmpty)
            let minimum = NSSize(width: 1020, height: 700)
            paste.store.enabled = true
            paste.store.temporary = true
            try render(workspace, size: minimum, file: "home-temporary")
            XCTAssertTrue(paste.store.enabled)
            XCTAssertTrue(paste.store.temporary)
            model.section = .all
            try render(workspace, size: minimum, file: "library")
            model.section = .settings
            try render(workspace, size: minimum, file: "settings")
            tutorial.replay()
            try render(workspace, size: minimum, file: "tutorial")
            XCTAssertEqual(tutorial.step, .welcome)
        }
    }

    @MainActor func testLanguageSwitchUpdatesTheOpenWorkspaceWithoutResettingState() throws {
        let language = AppLanguage.shared
        let original = language.selection
        defer { language.selection = original }
        language.selection = .japanese
        try withHome { model, tutorial, paste in
            model.section = .settings
            model.search = "検索中 50% %@"
            try model.library.recoverMissingItems()

            let size = NSSize(width: 1020, height: 700)
            let window = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                                 backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let host = NSHostingView(rootView: WorkspaceView(model: model, tutorial: tutorial, paste: paste))
            host.sizingOptions = []
            window.contentView = host
            @MainActor func snapshot() throws -> Data {
                host.layoutSubtreeIfNeeded()
                let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: image)
                return try XCTUnwrap(image.representation(using: .png, properties: [:]))
            }
            let japanese = try snapshot()
            @MainActor func languagePicker(in view: NSView) -> NSSegmentedControl? {
                if let picker = view as? NSSegmentedControl, picker.segmentCount == 3 { return picker }
                for child in view.subviews {
                    if let picker = languagePicker(in: child) { return picker }
                }
                return nil
            }
            let picker = try XCTUnwrap(languagePicker(in: host))
            let english = try XCTUnwrap((0..<picker.segmentCount).first { picker.label(forSegment: $0) == "English" })
            picker.selectedSegment = english
            XCTAssertTrue(picker.sendAction(picker.action, to: picker.target))
            XCTAssertEqual(language.selection, .english)
            XCTAssertNotEqual(try snapshot(), japanese)
            XCTAssertEqual(model.library.recoveryMessage, "No more items to restore.")
            XCTAssertEqual(model.section, .settings)
            XCTAssertEqual(model.search, "検索中 50% %@")
            XCTAssertFalse(paste.store.enabled)
            language.selection = .japanese
            XCTAssertEqual(model.library.recoveryMessage, "追加で復元できる項目はありません。")
            XCTAssertFalse(window.isVisible)
        }
    }

    @MainActor func testHomeHidesCaptureResultsUntilLibraryIsOpenedAndPasteImportsStillSelect() throws {
        try withHome { model, _, _ in
            let image = try XCTUnwrap(ShotMascot.artwork)
            let data = try XCTUnwrap(image.tiffRepresentation)
            _ = try model.library.add(image: image, title: "既存の画像")
            XCTAssertTrue(model.filteredItems.isEmpty)
            model.readImageToImport = { data }
            model.pasteImage()
            XCTAssertEqual(model.section, .all)
            XCTAssertEqual(model.filteredItems.count, 2)
            XCTAssertEqual(model.selected?.title, L("ペーストした画像"))
            model.section = .home
            XCTAssertTrue(model.filteredItems.isEmpty)
            model.section = .images
            model.search = "既存"
            XCTAssertEqual(model.filteredItems.map(\.title), ["既存の画像"])
        }
    }

    @MainActor private func render(_ content: WorkspaceView, size: NSSize, file: String) throws {
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                            backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        panel.contentView = host
        panel.setContentSize(size)
        host.layoutSubtreeIfNeeded()
        XCTAssertLessThanOrEqual(host.fittingSize.width, size.width + 1, file)
        XCTAssertLessThanOrEqual(host.fittingSize.height, size.height + 1, file)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        XCTAssertGreaterThanOrEqual(bitmap.pixelsWide, Int(size.width))
        if let directory = ProcessInfo.processInfo.environment["HSSHOT_HOME_RENDER_DIR"] {
            let url = URL(fileURLWithPath: directory).appendingPathComponent(file + ".png")
            try bitmap.representation(using: .png, properties: [:])?.write(to: url)
        }
        panel.contentView = nil
    }
}
