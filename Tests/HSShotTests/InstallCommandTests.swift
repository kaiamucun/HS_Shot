import XCTest
@testable import HSShot

final class InstallCommandTests: XCTestCase {
    private func command(_ path: String, version: String? = nil) -> String? {
        InstallCommand(bundle: URL(fileURLWithPath: path), updateVersion: version)?.text
    }

    func testSourceCopyAndCommandUpdateOnlyUseOneQuotedScriptPath() {
        XCTAssertEqual(command("/tmp/Kaia's $(echo example) folder/HS Shot.app"),
                       #"/bin/zsh -f '/tmp/Kaia'\''s $(echo example) folder/HS Shot.app/Contents/Resources/install.sh' --local"#)
        XCTAssertEqual(command("/Applications/HS Shot.app", version: "1.5.2"),
                       "/bin/zsh -f '/Applications/HS Shot.app/Contents/Resources/install.sh' --version 1.5.2")
        XCTAssertEqual(command("/Applications/HS Shot.app"),
                       "/bin/zsh -f '/Volumes/HS Shot/HS Shot.app/Contents/Resources/install.sh' --local")
        XCTAssertEqual(command("/Volumes/HS Shot 1/HS Shot.app"),
                       "/bin/zsh -f '/Volumes/HS Shot 1/HS Shot.app/Contents/Resources/install.sh' --local")
    }

    func testDoesNotOfferAnInvalidCommand() {
        for version in ["1.2", "v1.0.0", "1.0.0\n", "1.5.0; echo example", "01.2.3", "1.5.0 --help"] {
            XCTAssertNil(command("/Applications/HS Shot.app", version: version))
        }
        XCTAssertNil(command("/Applications/Example.app"))
        XCTAssertNil(command("/tmp/with\nnewline/HS Shot.app"))
    }
}
