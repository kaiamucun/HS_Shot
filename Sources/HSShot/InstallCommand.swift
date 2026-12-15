import AppKit
import SwiftUI

struct InstallCommand {
    let text: String
    let instruction: String

    init?(bundle: URL, updateVersion: String?) {
        let app = bundle.standardizedFileURL
        let path = app.path
        guard bundle.isFileURL, path.hasSuffix("/Waco.app") || path.hasSuffix("/HS Shot.app"),
              path.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        let source: String
        let options: String
        if let updateVersion {
            guard updateVersion.wholeMatch(of: #/(?:0|[1-9][0-9]{0,8})(?:\.(?:0|[1-9][0-9]{0,8})){2}/#) != nil else { return nil }
            source = path
            options = "--version " + updateVersion
            instruction = L("Wacoを終了し、ターミナルで実行すると、公式のZIPを照合してv%@に更新します。", updateVersion)
        } else if app.deletingLastPathComponent().lastPathComponent == "Applications" {
            source = "/Volumes/Waco/Waco.app"
            options = "--local"
            instruction = L("インストールするDMGを1つだけ開き、Wacoを終了してからターミナルで実行します。")
        } else {
            source = path
            options = "--local"
            instruction = L("このアプリを今の場所に残し、Wacoを終了してからターミナルで実行します。")
        }
        let script = (source + "/Contents/Resources/install.sh").replacingOccurrences(of: "'", with: "'\\''")
        text = "/bin/zsh -f '\(script)' " + options
    }
}

struct InstallCommandView: View {
    let command: InstallCommand
    let copied: () -> Void
    @State private var expanded = false
    @State private var copyFailed = false

    var body: some View {
        DisclosureGroup(L("コマンドでインストール・更新"), isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 9) {
                Text(command.instruction + L(" インストール先は /Applications です。"))
                    .foregroundStyle(ShotTheme.muted).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    Text(command.text).font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button(L("コマンドをコピー")) {
                        let board = NSPasteboard.general
                        board.clearContents()
                        copyFailed = !board.setString(command.text, forType: .string)
                        if !copyFailed { copied() }
                    }
                }.padding(12).background(ShotTheme.background, in: RoundedRectangle(cornerRadius: 8))
                if copyFailed { Text(L("コピーできませんでした。コマンドを選択してコピーしてください。")) }
            }.padding(.top, 6)
        }
    }
}
