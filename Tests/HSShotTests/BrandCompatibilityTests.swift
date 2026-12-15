import CryptoKit
import XCTest
@testable import HSShot

final class BrandCompatibilityTests: XCTestCase {
    func testWacoKeepsTheExistingPreferenceAndUpdateIdentity() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let info = try Data(contentsOf: root.appendingPathComponent("Resources/Info.plist"))
        let values = try XCTUnwrap(PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any])
        XCTAssertEqual(values["CFBundleName"] as? String, "Waco")
        XCTAssertEqual(values["CFBundleDisplayName"] as? String, "Waco")
        XCTAssertEqual(values["CFBundleIdentifier"] as? String, "jp.huntersite.hsshot")
        XCTAssertEqual(values["CFBundleExecutable"] as? String, "HSShot")
    }

    func testFilesEncryptedBeforeTheRenameStillOpen() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            try? manager.removeItem(at: root)
            XCTAssertFalse(manager.fileExists(atPath: root.path))
        }
        for collection in ["Clipboard", "Snippets"] {
            let directory = root.appendingPathComponent(collection)
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            let key = SymmetricKey(size: .bits256)
            let content = Data("既存のサンプル".utf8)
            let name = "sample.bin"
            let context = Data("HS Shot/v1/\(collection)/\(name)".utf8)
            let bytes = try XCTUnwrap(AES.GCM.seal(content, using: key, authenticating: context).combined)
            try bytes.write(to: directory.appendingPathComponent(name))
            let vault = LocalVault(directory: directory, key: key)
            XCTAssertEqual(try vault.read(name), content)
        }
    }
}
