import AppKit
import SwiftUI
import Carbon
import Combine
import UserNotifications

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    private(set) var model: AppModel!
    private var mainWindow: NSWindow!
    private lazy var statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private var historyMenuItem: NSMenuItem?
    private var menuSubscriptions = Set<AnyCancellable>()
    private var quickPanels: [(panel: NSPanel, preview: QuickAccessPreviewState)] = []
    private var pins: [NSWindow] = []
    private var activityPanel: NSPanel?
    private var captureHiddenWindows: [NSWindow] = []
    private var hotKeys: [EventHotKeyRef] = []
    private var hotKeyHandler: EventHandlerRef?
    private var pastePanel: PastePanelController?
    private let tutorial = TutorialSession()
    private var tutorialInput = TutorialInput()
    private var tutorialMonitor: Any?
    private var subscriptions = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .aqua)
        if let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let icon = NSImage(contentsOf: iconURL) { NSApp.applicationIconImage = icon }
        do {
            let root = ProcessInfo.processInfo.environment["HSSHOT_LIBRARY_PATH"].map { URL(fileURLWithPath: $0) }
            model = AppModel(library: try LibraryStore(root: root))
            model.section = .home
        } catch {
            let alert = NSAlert(error: error); alert.runModal(); NSApp.terminate(nil); return
        }
        model.showWorkspace = { [weak self] in self?.showMainWindow() }
        model.hideWorkspace = { [weak self] in self?.hideForCapture() }
        model.restoreAfterCapture = { [weak self] includeWorkspace in self?.restoreAfterCapture(includeWorkspace: includeWorkspace) }
        model.showQuickPanel = { [weak self] in self?.showQuickAccess($0, retake: $1) }
        model.previewForEditing = { [weak self] item in
            guard let self else { return QuickAccessPreviewState(item: item) }
            if let preview = self.quickPanels.first(where: { $0.preview.canResume(item) })?.preview { return preview }
            return self.showQuickAccess(item, retake: self.model.retake(for: item))
        }
        model.refreshQuickPanels = { [weak self] in self?.refreshQuickPanels() }
        model.closeQuickPanelsForItem = { [weak self] id in
            guard let self else { return }
            let removed = self.quickPanels.filter { $0.preview.item.id == id }
            self.quickPanels.removeAll { $0.preview.item.id == id }
            removed.forEach { $0.panel.close() }
        }
        model.showPin = { [weak self] in self?.pin($0) }
        model.showRecordingPanel = { [weak self] in self?.showActivity(recording: true) }
        model.showScrollPanel = { [weak self] in self?.showActivity(recording: false) }
        model.closeActivityPanels = { [weak self] in self?.activityPanel?.close(); self?.activityPanel = nil }
        NotificationCenter.default.publisher(for: NSWindow.willCloseNotification).sink { [weak self] notification in
            guard let window = notification.object as? NSWindow else { return }
            self?.captureHiddenWindows.removeAll { $0 === window }
        }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)
            .merge(with: NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification))
            .sink { [weak self] notification in
                guard let self, let window = notification.object as? NSWindow,
                      window.windowController is EditorWindowController else { return }
                let focused = notification.name == NSWindow.didBecomeKeyNotification
                for (panel, _) in self.quickPanels where panel.isVisible {
                    self.orderQuickPanel(panel, behind: focused ? window : nil)
                }
            }.store(in: &subscriptions)
        model.recorder.$lastError.compactMap { $0 }.sink { [weak self] message in
            guard let self else { return }
            self.restoreAfterCapture(includeWorkspace: true)
            self.activityPanel?.close(); self.activityPanel = nil
            self.model.issue = WorkspaceIssue(message: message); self.showMainWindow()
        }.store(in: &subscriptions)

        let pastePanel = PastePanelController(model: model, store: ClipboardStore(),
            snippets: SnippetStore(), shortcuts: tutorial.shortcuts)
        self.pastePanel = pastePanel
        model.showPrivacyGuide = { [weak self] in self?.showPrivacyGuide() }
        model.openPastePanel = { [weak pastePanel] tab in pastePanel?.show(tab) }
        model.showRecognizedText = { [weak pastePanel] text in
            pastePanel?.show(.editor)
            pastePanel?.beginText(text, title: L("画像の認識結果"))
        }
        model.didCopy = { [weak pastePanel] in pastePanel?.store.ignoreCurrentChange() }
        model.readImageToImport = { [weak pastePanel] in
            guard let pastePanel, !pastePanel.store.temporary else { return nil }
            return pastePanel.previous()?.imageData
        }
        buildMainMenu()
        buildStatusMenu()
        NotificationCenter.default.publisher(for: AppLanguage.didChange, object: AppLanguage.shared)
            .sink { [weak self] _ in
                guard let self else { return }
                self.buildMainMenu()
                self.buildStatusMenu()
                self.pins.forEach { $0.title = L("ピン留め · Waco") }
            }.store(in: &subscriptions)
        registerHotKeys()
        // Fixture builds must not initialize the user's clipboard, Keychain
        // collections, cloud synchronization or keyboard observation.
        let isFixture = ProcessInfo.processInfo.environment["HSSHOT_LIBRARY_PATH"] != nil ||
            ProcessInfo.processInfo.environment["HSSHOT_IMPORT_FIXTURE"] != nil
        if !isFixture {
            pastePanel.start()
            model.privacy.accessibilityChanged = { [weak pastePanel] allowed in
                pastePanel?.shortcuts.accessibilityChanged(allowed)
            }
        }
        tutorial.start(isFixture: isFixture, hasLibrary: model.library.hasCatalog,
                       screenPermission: model.privacy.granted.contains(.screenRecording))
        mainWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        mainWindow.title = "Waco"
        mainWindow.titlebarAppearsTransparent = true
        mainWindow.titleVisibility = .hidden
        mainWindow.toolbarStyle = .unified
        mainWindow.minSize = NSSize(width: 1020, height: 700)
        mainWindow.backgroundColor = NSColor(ShotTheme.background)
        mainWindow.appearance = NSAppearance(named: .aqua)
        let workspace = NSHostingView(rootView: WorkspaceView(model: model, tutorial: tutorial, paste: pastePanel))
        // A language change must not replace the window's minimum size with the current content's fitting size.
        workspace.sizingOptions = []
        mainWindow.contentView = workspace
        mainWindow.isReleasedWhenClosed = false
        mainWindow.delegate = self
        tutorial.$step.map { $0 != nil }.removeDuplicates().sink { [weak self] visible in
            self?.observeTutorialKeys(visible)
        }.store(in: &subscriptions)
        mainWindow.center()
        mainWindow.setFrameAutosaveName("HSShotWorkspace")
        showMainWindow()
        if Bundle.main.bundleURL.pathExtension == "app" {
            UNUserNotificationCenter.current().delegate = self
        }
        model.updates.prepareToInstall = { [weak self] in
            guard let self else { throw UpdateInstallError.installerUnavailable }
            try self.checkCaptureBeforeUpdate()
        }
        model.updates.openInstaller = { [weak self] package in
            guard let self else { throw UpdateInstallError.installerUnavailable }
            try await self.launchUpdateInstaller(package)
        }
        if !isFixture { model.updates.start() }

        // A deterministic fixture is opt-in and always uses an isolated library.
        if let fixture = ProcessInfo.processInfo.environment["HSSHOT_IMPORT_FIXTURE"] {
            model.importURLs([URL(fileURLWithPath: fixture)])
            if let item = model.library.items.first { showQuickAccess(item) }
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        model?.privacy.refresh()
    }

    func applicationDidResignActive(_ notification: Notification) {
        tutorial.cancelHeldKeys()
        pastePanel?.resignActive()
    }

    func windowDidResignKey(_ notification: Notification) {
        if notification.object as? NSWindow === mainWindow { tutorial.cancelHeldKeys() }
    }

    private func checkCaptureBeforeUpdate() throws {
        guard !model.isBusy, !model.recorder.isRecording, !model.recorder.isFinishing, !model.scrollingActive else {
            throw UpdateInstallError.captureInProgress
        }
    }
    private func launchUpdateInstaller(_ package: URL) async throws {
        try checkCaptureBeforeUpdate()
        model.isBusy = true
        defer { model.isBusy = false }
        try EditorWindow.flushAutosaves()
        if package.pathExtension == "dmg" {
            _ = try await NSWorkspace.shared.open(package, configuration: NSWorkspace.OpenConfiguration())
        } else {
            let installer = URL(fileURLWithPath: "/System/Library/CoreServices/Installer.app")
            _ = try await NSWorkspace.shared.open([package], withApplicationAt: installer,
                                                  configuration: NSWorkspace.OpenConfiguration())
        }
        // The normal quit path also flushes changes made while Installer was opening.
        NSApp.terminate(nil)
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard model?.isBusy != true else { return false }
        showMainWindow()
        return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) {
        model?.updates.installOnTermination()
        observeTutorialKeys(false)
        pastePanel?.stop()
        hotKeys.forEach { UnregisterEventHotKey($0) }
        if let hotKeyHandler { RemoveEventHandler(hotKeyHandler) }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if model.recorder.isRecording || model.recorder.isFinishing {
            let alert = NSAlert()
            alert.messageText = L("録画を保存してから終了してください")
            alert.informativeText = L("メニューバーまたは録画パネルの停止ボタンで、録画を保存できます。")
            alert.addButton(withTitle: L("戻る")); alert.runModal()
            return .terminateCancel
        }
        do { try EditorWindow.flushAutosaves() }
        catch {
            let alert = NSAlert(error: error)
            alert.messageText = L("編集内容を保存できないため、終了を中止しました")
            alert.informativeText = L("編集内容は開いた画面に残っています。\n%@\n空き容量や保存先を確認してから、もう一度終了してください。", error.localizedDescription)
            alert.runModal()
            return .terminateCancel
        }
        return .terminateNow
    }

    func showMainWindow() {
        guard mainWindow != nil else { return }
        NSApp.unhide(nil); NSApp.activate(ignoringOtherApps: true)
        mainWindow.makeKeyAndOrderFront(nil)
        refreshQuickPanels()
    }
    private func hideForCapture() {
        pastePanel?.prepareForCapture()
        // Editors and floating pins are independent AppKit windows. Capture every
        // visible app window, keeping its order so they can be restored afterward.
        let ordered = NSApp.orderedWindows.filter(\.isVisible)
        let visible = ordered + NSApp.windows.filter { window in
            window.isVisible && !ordered.contains(where: { $0 === window })
        }
        for window in visible where !captureHiddenWindows.contains(where: { $0 === window }) {
            captureHiddenWindows.append(window)
        }
        NSApp.windows.filter(\.isVisible).forEach { $0.orderOut(nil) }
    }

    private func restoreAfterCapture(includeWorkspace: Bool) {
        let windows = captureHiddenWindows
        captureHiddenWindows = []
        for window in windows.reversed() {
            guard includeWorkspace || window !== mainWindow,
                  NSApp.windows.contains(where: { $0 === window }) else { continue }
            window.orderFrontRegardless()
        }
    }

    private func buildMainMenu() {
        let menu = NSMenu()
        let app = NSMenuItem(); menu.addItem(app)
        let appMenu = NSMenu(title: "Waco"); app.submenu = appMenu
        appMenu.addItem(withTitle: L("Wacoについて"), action: #selector(about), keyEquivalent: "")
        appMenu.addItem(withTitle: L("設定…"), action: #selector(settings), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L("Wacoを隠す"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: L("Wacoを終了"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = NSMenuItem(); menu.addItem(file); file.submenu = NSMenu(title: L("ファイル"))
        file.submenu?.addItem(withTitle: L("画像・動画を読み込む…"), action: #selector(importFile), keyEquivalent: "o")
        file.submenu?.addItem(withTitle: L("ライブラリを表示"), action: #selector(openLibrary), keyEquivalent: "1")
        if let submenu = file.submenu {
            submenu.addItem(.separator())
            historyMenuItem = submenu.addItem(withTitle: L("コピー履歴"), action: #selector(openQuickHistory), keyEquivalent: "")
            historyMenuItem?.target = self
            addPasteItems(to: submenu)
        }
        let edit = NSMenuItem(); menu.addItem(edit); edit.submenu = NSMenu(title: L("編集"))
        edit.submenu?.addItem(withTitle: L("取り消す"), action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.submenu?.addItem(withTitle: L("やり直す"), action: Selector(("redo:")), keyEquivalent: "z"); redo?.keyEquivalentModifierMask = [.command, .shift]
        edit.submenu?.addItem(.separator())
        edit.submenu?.addItem(withTitle: L("カット"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.submenu?.addItem(withTitle: L("コピー"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.submenu?.addItem(withTitle: L("ペースト"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.submenu?.addItem(withTitle: L("すべてを選択"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let window = NSMenuItem(); menu.addItem(window); let windowMenu = NSMenu(title: L("ウィンドウ")); window.submenu = windowMenu
        windowMenu.addItem(withTitle: L("最小化"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: L("閉じる"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        NSApp.windowsMenu = windowMenu
        let help = NSMenuItem()
        menu.addItem(help)
        let helpMenu = NSMenu(title: L("ヘルプ"))
        help.submenu = helpMenu
        helpMenu.addItem(withTitle: L("チュートリアルを開く"), action: #selector(showTutorial), keyEquivalent: "").target = self
        helpMenu.addItem(withTitle: L("プライバシーとセキュリティ"), action: #selector(showPrivacyGuide), keyEquivalent: "").target = self
        NSApp.helpMenu = helpMenu
        NSApp.mainMenu = menu
    }

    private func buildStatusMenu() {
        menuSubscriptions.removeAll()
        let menu = NSMenu()
        menu.addItem(withTitle: "Waco", action: #selector(openLibrary), keyEquivalent: "")
        let history = menu.addItem(withTitle: L("コピー履歴"), action: #selector(openQuickHistory), keyEquivalent: "")
        history.target = self
        tutorial.shortcuts.$choices.combineLatest(tutorial.shortcuts.$conflicts)
            .sink { [weak self] choices, conflicts in
                let key = choices[.history, default: 0]
                let binding = key > 0 && !conflicts.contains(.history) ? PasteAction.history.bindings[key] : nil
                history.title = L("コピー履歴") + (binding.map { "  " + $0.name } ?? "")
                // Key events delivered directly to Waco can bypass the global
                // Carbon handler. The menu only opens history, never commits it.
                self?.historyMenuItem?.keyEquivalent = binding == nil ? "" : "v"
                self?.historyMenuItem?.keyEquivalentModifierMask = binding?.eventModifiers ?? []
            }.store(in: &menuSubscriptions)
        menu.addItem(.separator())
        for (title, action) in [(L("範囲を選択  ⌘⇧2"), #selector(captureArea)), (L("ウィンドウ  ⌘⇧7"), #selector(captureWindow)), (L("画面全体  ⌘⇧6"), #selector(captureScreen)), (L("テキストを認識  ⌘⇧8"), #selector(captureText)), (L("スクロール結合…"), #selector(scrollCapture)), (L("録画を開始・停止  ⌘⇧9"), #selector(toggleRecording))] {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: ""); item.target = self
            if action == #selector(captureArea) {
                let repeatItem = menu.addItem(withTitle: L("前回の範囲を撮影"), action: #selector(recaptureArea), keyEquivalent: "")
                repeatItem.target = self
                model.$lastArea.sink { area in
                    repeatItem.title = area.map { "\($0.title)  \($0.dimensions)" } ?? L("前回の範囲を撮影")
                }.store(in: &menuSubscriptions)
            }
        }
        menu.addItem(.separator())
        let share = menu.addItem(withTitle: L("共有用に撮影"), action: nil, keyEquivalent: "")
        let shareMenu = NSMenu(title: L("共有用に撮影"))
        for (mode, title) in [(CaptureMode.area, L("範囲を選択")), (.window, L("ウィンドウ")), (.fullScreen, L("画面全体"))] {
            let item = shareMenu.addItem(withTitle: title, action: #selector(captureForSharing(_:)), keyEquivalent: "")
            item.representedObject = mode.rawValue
            item.target = self
        }
        share.submenu = shareMenu
        menu.addItem(.separator())
        addPasteItems(to: menu)
        menu.addItem(.separator())
        menu.addItem(withTitle: L("ライブラリを表示"), action: #selector(openLibrary), keyEquivalent: "")
        menu.addItem(withTitle: L("設定…"), action: #selector(settings), keyEquivalent: "")
        menu.addItem(.separator())
        let checkUpdate = menu.addItem(withTitle: L("アップデートを確認…"), action: #selector(checkForUpdates), keyEquivalent: "")
        checkUpdate.target = self
        let installUpdate = menu.addItem(withTitle: L("アップデート…"), action: #selector(installUpdateFromMenu), keyEquivalent: "")
        installUpdate.target = self
        Publishers.CombineLatest3(model.updates.$availableVersion, model.updates.$isChecking, model.updates.$isDownloading)
            .sink { [weak self] version, checking, downloading in
                guard let self else { return }
                checkUpdate.title = checking ? L("アップデートを確認中…") : L("アップデートを確認…")
                installUpdate.isHidden = version == nil
                if let version {
                    installUpdate.title = downloading ? L("ダウンロード中…") : L("Wacoを終了して %@ にアップデート…", version)
                }
                let description = version.map { L("Waco · バージョン %@ にアップデートできます", $0) } ?? "Waco"
                self.statusItem.button?.image = WacoIcon.image(side: 18, hasUpdate: version != nil)
                self.statusItem.button?.setAccessibilityLabel(description)
                self.statusItem.button?.toolTip = description
            }.store(in: &menuSubscriptions)
        menu.addItem(.separator())
        menu.addItem(withTitle: L("終了"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
    }

    private func addPasteItems(to menu: NSMenu) {
        for (title, action) in [(L("スニペット"), #selector(openSnippets)),
                                (L("編集を再開"), #selector(resumeEdit)), (L("スポイト"), #selector(sampleColor))] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
    }

    @objc private func openQuickHistory() {
        if let event = NSApp.currentEvent, event.type == .keyDown {
            guard !event.isARepeat, !tutorialHasFocus, pastePanel?.historyVisible != true,
                  (event.window?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return }
        }
        pastePanel?.showQuickHistory()
    }
    @objc private func openSnippets() { pastePanel?.show(.snippets) }
    @objc private func resumeEdit() { pastePanel?.resume() }
    @objc private func sampleColor() { pastePanel?.pickColor() }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(recaptureArea): return model.canCapture && model.lastArea != nil
        case #selector(checkForUpdates): return !model.updates.isChecking && !model.updates.isDownloading
        case #selector(installUpdateFromMenu):
            return model.updates.availableVersion != nil && !model.updates.isChecking && !model.updates.isDownloading
        default: return true
        }
    }

    @objc private func checkForUpdates() {
        showUpdateSettings()
        model.updates.checkManually()
    }

    @objc private func installUpdateFromMenu() {
        showUpdateSettings()
        model.updates.installAvailableUpdate()
    }

    private var tutorialHasFocus: Bool {
        guard tutorial.step != nil, let mainWindow else { return false }
        return NSApp.isActive && NSApp.keyWindow === mainWindow &&
            mainWindow.attachedSheet == nil && NSApp.modalWindow == nil
    }

    private func observeTutorialKeys(_ visible: Bool) {
        if let tutorialMonitor { NSEvent.removeMonitor(tutorialMonitor) }
        tutorialMonitor = nil
        guard visible else { return }
        tutorialMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self, self.tutorialHasFocus else { return event }
            if event.type == .flagsChanged {
                // Modifier events can be windowless, including after a Carbon chord.
                if event.window == nil || event.window === self.mainWindow {
                    self.tutorial.changeModifiers(event.modifierFlags.intersection(TutorialInput.modifiers))
                }
                return event
            }
            guard event.window === self.mainWindow,
                  (self.mainWindow.firstResponder as? NSTextView)?.hasMarkedText() != true else { return event }
            let keys = self.tutorial.shortcuts
            let registered = (keys.choices[.history] ?? 0) > 0 && !keys.conflicts.contains(.history)
            let action = TutorialInput.local(code: Int(event.keyCode), flags: event.modifierFlags,
                repeated: event.isARepeat, history: self.tutorial.historyBinding, historyRegistered: registered,
                captureConflicts: self.tutorial.captureConflicts, recording: self.model.recorder.isRecording)
            guard action != .pass else {
                if self.tutorial.taps > 0 { self.tutorial.cancelHeldKeys() }
                return event
            }
            self.performTutorialAction(action)
            return nil
        }
    }

    private func performTutorialAction(_ action: TutorialInput.Action) {
        switch action {
        case .history: tutorial.pressHistory()
        case .capture(let digit): tutorial.pressCapture(digit)
        case .stopRecording: model.stopRecording()
        case .pass, .consume: break
        }
    }

    private func routeHotKey(_ id: UInt32, pressed: Bool, at timestamp: TimeInterval) {
        let focused = tutorialHasFocus
        let action = tutorialInput.carbon(id: id, pressed: pressed, focused: focused, recording: model.recorder.isRecording)
        if action != .pass {
            if action == .history, tutorial.shortcuts.historyPress(pressed: true, at: timestamp) == false { return }
            performTutorialAction(action)
        } else if id == PasteAction.history.rawValue {
            pastePanel?.handleShortcut(.history, pressed: pressed, at: timestamp)
        } else if pressed {
            Task { @MainActor in self.handleHotKey(id) }
        }
    }

    private func registerHotKeys() {
        var handler: EventHandlerRef?
        var events = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        let pointer = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
            guard status == noErr else { return status }
            guard key.signature == 0x48535348 else { return OSStatus(eventNotHandledErr) }
            let delegate = Unmanaged<AppDelegate>.fromOpaque(context).takeUnretainedValue()
            let id = key.id
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            // Route while the original window is still key, before AppKit
            // delivers the modifier release. Carbon owns registered chords.
            let timestamp = GetEventTime(event)
            MainActor.assumeIsolated {
                delegate.routeHotKey(id, pressed: pressed, at: timestamp)
            }
            return noErr
        }, events.count, &events, pointer, &handler)
        hotKeyHandler = handler
        var unavailable: [String] = []
        for (id, key, digit) in TutorialInput.captures {
            var ref: EventHotKeyRef?
            let result = RegisterEventHotKey(UInt32(key), UInt32(cmdKey | shiftKey), EventHotKeyID(signature: 0x48535348, id: id), GetApplicationEventTarget(), 0, &ref)
            if result == noErr, let ref { hotKeys.append(ref) } else { unavailable.append(digit) }
        }
        tutorial.captureConflicts = Set(unavailable)
        if !unavailable.isEmpty {
            let labels = unavailable.map { "⌘⇧" + $0 }.joined(separator: ", ")
            model.notify(L("ショートカット競合: %@。メニューバーから操作できます。", labels))
        }
    }
    private func handleHotKey(_ id: UInt32) {
        if let action = PasteAction(rawValue: id) { pastePanel?.handleShortcut(action); return }
        switch id {
        case 1: captureArea()
        case 2: captureScreen()
        case 3: captureWindow()
        case 4: captureText()
        case 5: toggleRecording()
        default: break
        }
    }

    // Keep the editor's tool rail accessible without moving the other previews.
    private func orderQuickPanel(_ panel: NSPanel, behind editor: NSWindow?) {
        if let editor {
            panel.level = .normal
            panel.order(.below, relativeTo: editor.windowNumber)
        } else {
            panel.level = .floating
            panel.orderFrontRegardless()
        }
    }

    private func refreshQuickPanels() {
        let editor = NSApp.keyWindow.flatMap { $0.windowController is EditorWindowController ? $0 : nil }
        for (panel, preview) in quickPanels {
            if preview.isEditing { panel.orderOut(nil) }
            else { orderQuickPanel(panel, behind: editor) }
        }
    }

    @discardableResult
    private func showQuickAccess(_ item: CaptureItem, retake: AreaRetake? = nil) -> QuickAccessPreviewState {
        // Reserve the position of an editing preview until it returns or is evicted.
        if quickPanels.count >= QuickAccessGeometry.capacity { quickPanels.removeFirst().panel.close() }
        let size = QuickAccessGeometry.panelSize(for: CGSize(width: item.width, height: item.height))
        let panel = makePanel(width: size.width, height: size.height)
        panel.isMovableByWindowBackground = true
        let preview = QuickAccessPreviewState(item: item, retake: retake)
        panel.contentView = NSHostingView(rootView: QuickAccessView(model: model, preview: preview, size: size) { [weak self, weak panel] in
            guard let panel else { return }; panel.close(); self?.quickPanels.removeAll { $0.panel === panel }
        })
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let position = QuickAccessGeometry.nextOrigin(in: visible, occupied: quickPanels.map { $0.panel.frame.origin })
        panel.setFrameOrigin(position)
        quickPanels.append((panel, preview))
        refreshQuickPanels()
        return preview
    }

    private func showActivity(recording: Bool) {
        activityPanel?.close()
        let scrollHeight: CGFloat = 150 + (model.scrollingSeam == nil ? 0 : 96) + (model.scrollingError == nil ? 0 : 74)
        let panel = makePanel(width: recording ? 292 : 440, height: recording ? 72 : scrollHeight)
        if recording { panel.contentView = NSHostingView(rootView: RecordingPanelView(model: model)) }
        else { panel.contentView = NSHostingView(rootView: ScrollPanelView(model: model)) }
        let visible = NSScreen.main?.visibleFrame ?? .zero
        panel.setFrameOrigin(NSPoint(x: visible.midX - panel.frame.width / 2, y: visible.minY + 30))
        panel.isMovableByWindowBackground = true
        activityPanel = panel; panel.orderFrontRegardless()
    }

    private func makePanel(width: CGFloat, height: CGFloat) -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true; panel.level = .floating; panel.hidesOnDeactivate = false
        panel.appearance = NSAppearance(named: .aqua)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        return panel
    }

    private func pin(_ image: NSImage) {
        let size = image.size
        let width: CGFloat = min(560, max(220, size.width))
        let height = max(160, min(600, width * size.height / max(size.width, 1)))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height + 38), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = L("ピン留め · Waco")
        window.appearance = NSAppearance(named: .aqua)
        window.level = .floating; window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isReleasedWhenClosed = false; window.delegate = self
        window.contentView = NSHostingView(rootView: PinnedImageView(image: image, opacityChanged: { [weak window] value in window?.alphaValue = value }))
        window.center(); pins.append(window); window.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ notification: Notification) {
        if let window = notification.object as? NSWindow { pins.removeAll { $0 === window } }
    }

    @objc private func captureArea() { model.capture(.area) }
    @objc private func recaptureArea() { model.recaptureLastArea() }
    @objc private func captureWindow() { model.capture(.window) }
    @objc private func captureScreen() { model.capture(.fullScreen) }
    @objc private func captureText() { model.capture(.area, purpose: .textRecognition) }
    @objc private func captureForSharing(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String, let mode = CaptureMode(rawValue: value) else { return }
        model.capture(mode, purpose: .sharing)
    }
    @objc private func scrollCapture() { model.startScrolling() }
    @objc private func toggleRecording() { if model.recorder.isRecording { model.stopRecording() } else { model.startRecording() } }
    @objc private func openLibrary() { showMainWindow() }
    @objc private func importFile() { model.importFiles() }
    @objc private func settings() { tutorial.dismiss(); model.section = .settings; showMainWindow() }
    private func showUpdateSettings() {
        model.settingsDestination = .updates
        settings()
    }
    @objc private func showPrivacyGuide() {
        pastePanel?.hide()
        if tutorial.step != nil { tutorial.go(to: .permission) }
        else {
            model.settingsDestination = .privacy
            model.section = .settings
        }
        model.privacy.refresh()
        showMainWindow()
    }
    @objc private func showTutorial() {
        guard !model.isBusy else { return }
        showMainWindow()
        tutorial.replay()
    }
    @objc private func about() {
        NSApp.orderFrontStandardAboutPanel(options: [.applicationName: "Waco", .credits: NSAttributedString(string: L("コピー履歴・定型文・画面の撮影と編集を、ひとつのホームで。"))])
    }
}

private struct QuickAccessView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var preview: QuickAccessPreviewState
    private var item: CaptureItem { preview.item }
    let size: CGSize
    let close: () -> Void
    @State private var hovering = false
    var body: some View {
        ZStack {
            ShotTheme.canvas
            Button(action: edit) {
                Group {
                    if let image = NSImage(contentsOf: model.library.url(for: item)) {
                        Image(nsImage: image).resizable().scaledToFit()
                    } else {
                        Image(systemName: "photo").foregroundStyle(ShotTheme.muted)
                    }
                }.frame(width: size.width, height: size.height)
                    .blur(radius: hovering ? 6 : 0)
                    .overlay { if hovering { Color.gray.opacity(0.28).allowsHitTesting(false) } }
                    .contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityLabel(L("キャプチャを編集"))
                .help(L("クリックして注釈エディタを開く"))
                .onDrag { NSItemProvider(contentsOf: model.library.url(for: item)) ?? NSItemProvider() }
            if hovering {
                VStack(spacing: 8) {
                    pillButton(L("コピー")) { model.copy(item) }
                    pillButton(L("保存"), action: save)
                }
            }
        }.frame(width: size.width, height: size.height)
            .foregroundStyle(ShotTheme.text)
            .overlay(alignment: .topLeading) {
                if hovering { cornerButton(L("プレビューを閉じる"), "xmark", action: close).padding(6) }
            }
            .overlay(alignment: .topTrailing) {
                if hovering { cornerButton(L("ピン留め"), "pin.fill") { model.pin(item) }.padding(6) }
            }
            .overlay(alignment: .bottomLeading) {
                if hovering { cornerButton(L("編集"), "pencil.tip", action: edit).padding(6) }
            }
            .overlay(alignment: .bottomTrailing) {
                if hovering, let retake = preview.retake {
                    Button { model.recapture(preview) } label: {
                        Label(preview.retakeTitle, systemImage: "camera.rotate")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(ShotTheme.onAccent)
                            .padding(.horizontal, 9).frame(height: 24)
                            .background(ShotTheme.accent, in: Capsule())
                    }.buttonStyle(.plain).disabled(!model.canCapture)
                        .help(L("%@ の範囲を撮影し、新しい画像として保存します", retake.dimensions))
                        .padding(6)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.9), lineWidth: 1))
            .onHover { hovering = $0 }
            .contextMenu {
                Button(L("編集"), systemImage: "pencil.tip", action: edit)
                Button(L("コピー"), systemImage: "doc.on.doc") { model.copy(item) }
                Button(L("保存"), systemImage: "square.and.arrow.down", action: save)
                Button(L("ピン留め"), systemImage: "pin") { model.pin(item) }
                if let retake = preview.retake {
                    Divider()
                    Button("\(preview.retakeTitle)  \(retake.dimensions)", systemImage: "camera.rotate") {
                        model.recapture(preview)
                    }.disabled(!model.canCapture)
                }
                Divider()
                Button(L("プレビューを閉じる"), systemImage: "xmark", action: close)
            }
            .preferredColorScheme(.light)
    }
    private func cornerButton(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 11, weight: .semibold))
                .frame(width: 22, height: 22).background(ShotTheme.panel.opacity(0.92), in: Circle())
        }.buttonStyle(.plain).accessibilityLabel(title).help(title)
    }
    private func pillButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 13, weight: .semibold))
                .frame(width: 66, height: 24).background(ShotTheme.panel.opacity(0.92), in: Capsule())
        }.buttonStyle(.plain).accessibilityLabel(title).help(title)
    }
    private func edit() {
        NSApp.activate(ignoringOtherApps: true)
        model.edit(item)
    }
    private func save() {
        NSApp.activate(ignoringOtherApps: true)
        model.export(item)
    }
}

private struct RecordingPanelView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        HStack(spacing: 14) {
            Circle().fill(.red).frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 4) {
                Text(model.recorder.isFinishing ? L("録画を保存中…") : L("画面を録画中")).font(.system(size: 11, weight: .semibold))
                Text(String(format: "%02d:%02d", Int(model.recorder.elapsed) / 60, Int(model.recorder.elapsed) % 60)).font(.system(size: 14, weight: .medium, design: .monospaced)).foregroundStyle(ShotTheme.muted)
            }
            Spacer()
            Button { model.stopRecording() } label: { Image(systemName: "stop.fill").foregroundStyle(.white).frame(width: 36, height: 36).background(.red, in: RoundedRectangle(cornerRadius: 8)) }
                .buttonStyle(.plain).disabled(model.recorder.isFinishing).help(L("録画を停止して保存"))
        }.padding(17).foregroundStyle(ShotTheme.text).background(ShotTheme.panel, in: RoundedRectangle(cornerRadius: 13)).preferredColorScheme(.light)
    }
}

private struct ScrollPanelView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { Label(L("スクロール結合"), systemImage: "rectangle.expand.vertical").font(.system(size: 13, weight: .semibold)); Spacer(); Text(LF("%@枚", model.scrollingFrames.count)).font(.system(size: 11, design: .monospaced)).foregroundStyle(ShotTheme.accent) }
            Text(model.scrollingFrames.isEmpty ? L("最初に、スクロールする部分をドラッグして選びます。") : L("前の画面が1/3ほど残るように下へスクロールし、「同じ範囲を追加」を押してください。"))
                .font(.system(size: 11)).lineSpacing(3).foregroundStyle(ShotTheme.muted)
            if let seam = model.scrollingSeam {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("直近の継ぎ目 · 重なり %@ px", String(seam.overlap))).font(.caption).foregroundStyle(ShotTheme.muted)
                    Image(nsImage: seam.preview).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 68)
                        .accessibilityLabel(L("上下の画像を結合した継ぎ目のプレビュー"))
                }
            }
            if let error = model.scrollingError {
                HStack(alignment: .top, spacing: 8) {
                    ScrollView {
                        if error.needsScreenAccess {
                            Button(L("画面収録の設定")) {
                                if !model.privacy.open(.screenRecording, requestIfNeeded: false) { model.showPrivacyGuide() }
                            }
                        }
                        Text(error.message).font(.system(size: 11)).foregroundStyle(.red.opacity(0.9))
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 94)
                    Button { model.scrollingError = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(ShotTheme.muted).help(L("エラーを閉じる"))
                }
            }
            HStack {
                Button(L("キャンセル")) { model.cancelScrolling() }.buttonStyle(.plain).foregroundStyle(ShotTheme.muted).disabled(model.isBusy)
                Spacer()
                if !model.scrollingFrames.isEmpty {
                    Button(L("直前を撮り直す")) { model.addScrollFrame(replacingLast: true) }.disabled(model.isBusy)
                }
                Button(model.scrollingFrames.isEmpty ? L("範囲を選ぶ") : L("同じ範囲を追加")) { model.addScrollFrame() }.disabled(model.isBusy)
                Button(L("結合して編集")) { model.finishScrolling() }.tint(ShotTheme.accent).disabled(model.scrollingFrames.isEmpty || model.isBusy)
            }.font(.system(size: 11))
            if model.isBusy { ProgressView().controlSize(.small) }
        }.padding(18).foregroundStyle(ShotTheme.text).background(ShotTheme.panel, in: RoundedRectangle(cornerRadius: 13)).preferredColorScheme(.light)
    }
}

private struct PinnedImageView: View {
    let image: NSImage
    let opacityChanged: (Double) -> Void
    @State private var opacity = 1.0
    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack { Image(systemName: "circle.lefthalf.filled"); Slider(value: $opacity, in: 0.2...1).onChange(of: opacity) { _, value in opacityChanged(value) }; Button(L("コピー")) { NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects([image]) } }.font(.system(size: 10)).padding(9)
        }.foregroundStyle(ShotTheme.text).background(ShotTheme.background).preferredColorScheme(.light)
    }
}

extension AppDelegate: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        Task { @MainActor in
            if response.notification.request.identifier == "hs-shot-update" {
                showUpdateSettings()
            }
            completionHandler()
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }
}
