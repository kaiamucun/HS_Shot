import XCTest
@testable import HSShot

final class InstallCommandTests: XCTestCase {
    private func command(_ path: String, version: String? = nil) -> String? {
        InstallCommand(bundle: URL(fileURLWithPath: path), updateVersion: version)?.text
    }

    func testSourceCopyAndCommandUpdateOnlyUseOneQuotedScriptPath() {
        XCTAssertEqual(command("/tmp/Kaia's $(echo example) folder/Waco.app"),
                       #"/bin/zsh -f '/tmp/Kaia'\''s $(echo example) folder/Waco.app/Contents/Resources/install.sh' --local"#)
        XCTAssertEqual(command("/tmp/Kaia's $(echo example) folder/HS Shot.app"),
                       #"/bin/zsh -f '/tmp/Kaia'\''s $(echo example) folder/HS Shot.app/Contents/Resources/install.sh' --local"#)
        XCTAssertEqual(command("/Applications/Waco.app", version: "1.5.2"),
                       "/bin/zsh -f '/Applications/Waco.app/Contents/Resources/install.sh' --version 1.5.2")
        XCTAssertEqual(command("/Applications/HS Shot.app", version: "1.5.2"),
                       "/bin/zsh -f '/Applications/HS Shot.app/Contents/Resources/install.sh' --version 1.5.2")
        XCTAssertEqual(command("/Volumes/Waco 1/Waco.app"),
                       "/bin/zsh -f '/Volumes/Waco 1/Waco.app/Contents/Resources/install.sh' --local")
        XCTAssertEqual(command("/Volumes/HS Shot 1/HS Shot.app"),
                       "/bin/zsh -f '/Volumes/HS Shot 1/HS Shot.app/Contents/Resources/install.sh' --local")
    }

    func testInstalledCopiesOfBothNamesUseTheWacoDiskImage() throws {
        for name in ["Waco.app", "HS Shot.app"] {
            for directory in ["/Applications", "/Users/example/Applications"] {
                let url = URL(fileURLWithPath: directory + "/" + name)
                let local = try XCTUnwrap(InstallCommand(bundle: url, updateVersion: nil))
                XCTAssertEqual(local.text, "/bin/zsh -f '/Volumes/Waco/Waco.app/Contents/Resources/install.sh' --local")
                for command in [local, try XCTUnwrap(InstallCommand(bundle: url, updateVersion: "1.5.2"))] {
                    XCTAssertTrue(command.instruction.contains("Waco"))
                    XCTAssertFalse(command.instruction.contains("HS Shot"))
                }
            }
        }
    }

    func testDoesNotOfferAnInvalidCommand() {
        for version in ["1.2", "v1.0.0", "1.0.0\n", "1.5.0; echo example", "01.2.3", "1.5.0 --help"] {
            XCTAssertNil(command("/Applications/HS Shot.app", version: version))
            XCTAssertNil(command("/Applications/Waco.app", version: version))
        }
        XCTAssertNil(InstallCommand(bundle: URL(string: "https://example.com/Waco.app")!, updateVersion: nil))
        XCTAssertNil(command("/Applications/Another Waco.app"))
        XCTAssertNil(command("/Applications/Example.app"))
        XCTAssertNil(command("/tmp/with\nnewline/HS Shot.app"))
        XCTAssertNil(command("/tmp/with\nnewline/Waco.app"))
    }
}
