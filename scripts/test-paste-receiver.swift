import AppKit

// This process deliberately has no access path to the general pasteboard.
// It consumes only a test run's UUID-named boards using ordinary AppKit APIs.
guard CommandLine.arguments.count == 2, let token = UUID(uuidString: CommandLine.arguments[1]) else { exit(2) }
func fixture(_ kind: String) -> NSPasteboard {
    NSPasteboard(name: .init("jp.huntersite.hsshot.tests." + token.uuidString + "." + kind))
}

_ = NSApplication.shared
let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 180))
editor.isRichText = false
guard editor.readSelection(from: fixture("text"), type: .string),
      editor.string == "東京 🐶 / 東京駅" else { exit(3) }
guard let images = fixture("images").readObjects(forClasses: [NSImage.self]) as? [NSImage],
      images.count == 2, images[0].size.width == 24, images[1].size.width == 48 else { exit(4) }
guard let files = fixture("files").readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
      files.map(\.lastPathComponent) == ["二番目.txt", "first.txt"] else { exit(5) }
guard fixture("text").types?.contains(.init("org.nspasteboard.TransientType")) == true else { exit(6) }
