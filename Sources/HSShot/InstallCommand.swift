import AppKit
import SwiftUI

struct InstallCommand {
    let text: String
    let instruction: String

    init?(bundle: URL, updateVersion: String?) {
        let path = bundle.standardizedFileURL.path
        guard bundle.isFileURL, path.hasSuffix("/HS Shot.app"),
              path.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        let source: String
        let options: String
        if let updateVersion {
            guard updateVersion.wholeMatch(of: #/(?:0|[1-9][0-9]{0,8})(?:\.(?:0|[1-9][0-9]{0,8})){2}/#) != nil else { return nil }
            source = path
            options = "--version " + updateVersion
            instruction = "HS Shotを終了し、ターミナルで実行すると、公式のZIPを照合してv\(updateVersion)に更新します。"
        } else if path == "/Applications/HS Shot.app" || path.hasSuffix("/Applications/HS Shot.app") {
            source = "/Volumes/HS Shot/HS Shot.app"
            options = "--local"
            instruction = "インストールするDMGを1つだけ開き、HS Shotを終了してからターミナルで実行します。"
        } else {
            source = path
            options = "--local"
            instruction = "このアプリを今の場所に残し、HS Shotを終了してからターミナルで実行します。"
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
        DisclosureGroup("コマンドでインストール・更新", isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 9) {
                Text(command.instruction + " インストール先は /Applications です。")
                    .foregroundStyle(ShotTheme.muted).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    Text(command.text).font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("コマンドをコピー") {
                        let board = NSPasteboard.general
                        board.clearContents()
                        copyFailed = !board.setString(command.text, forType: .string)
                        if !copyFailed { copied() }
                    }
                }.padding(12).background(ShotTheme.background, in: RoundedRectangle(cornerRadius: 8))
                if copyFailed { Text("コピーできませんでした。コマンドを選択してコピーしてください。") }
            }.padding(.top, 6)
        }
    }
}
