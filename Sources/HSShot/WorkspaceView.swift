import SwiftUI
import AppKit
import AVFoundation
import UniformTypeIdentifiers

struct WorkspaceView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var tutorial: TutorialSession
    let paste: PastePanelController
    var version = AppUpdateController.currentVersion
    @State private var dropTarget = false
    var body: some View {
        workspace
            .background(ShotTheme.background)
            .disabled(tutorial.step != nil)
            .allowsHitTesting(tutorial.step == nil)
            .accessibilityHidden(tutorial.step != nil)
            .overlay {
                if let step = tutorial.step {
                    ZStack {
                        ShotTheme.text.opacity(0.32).ignoresSafeArea()
                        TutorialView(step: step, session: tutorial, privacy: model.privacy,
                                     openPasteSettings: { model.openPastePanel(.settings) })
                    }
                }
            }
            .environment(\.locale, AppLanguage.shared.locale)
    }

    private var workspace: some View {
        HStack(spacing: 0) {
            WorkspaceNavigation(model: model, store: paste.store, version: version).frame(width: 224)
            Rectangle().fill(ShotTheme.border).frame(width: 1)
            VStack(spacing: 0) {
                header
                Rectangle().fill(ShotTheme.border).frame(height: 1)
                if model.section == .settings { SettingsView(model: model, version: version, replayTutorial: tutorial.replay) }
                else {
                    AvailableUpdateBanner(updates: model.updates)
                    if model.section == .home {
                        WorkspaceHome(model: model, paste: paste)
                    } else { content }
                }
                footer
            }
        }
        .background(ShotTheme.background)
        .foregroundStyle(ShotTheme.text)
        .tint(ShotTheme.accent)
        .preferredColorScheme(.light)
        .font(.system(size: 13))
        .overlay(alignment: .bottom) {
            if let toast = model.toast {
                Label(toast, systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(ShotTheme.accent)
                    .padding(.horizontal, 18).padding(.vertical, 12)
                    .background(.regularMaterial, in: Capsule()).padding(.bottom, 44)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: model.toast)
        .onDrop(of: [.fileURL], isTargeted: $dropTarget) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in model.importURLs([url]) }
                }
            }
            return true
        }
        .overlay { if dropTarget { RoundedRectangle(cornerRadius: 12).stroke(ShotTheme.accent, lineWidth: 3).padding(4).allowsHitTesting(false) } }
        .alert(L("操作を完了できませんでした"), isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.issue = nil } })) {
            Button(L("閉じる"), role: .cancel) { model.issue = nil }
            if model.issue?.needsScreenAccess == true {
                Button(L("画面収録の設定")) {
                    model.issue = nil
                    model.showPrivacyGuide()
                    model.privacy.open(.screenRecording, requestIfNeeded: false)
                }
            }
        } message: { Text(model.errorMessage ?? "") }
    }

    private var header: some View {
        HStack(spacing: 18) {
            HStack(spacing: 10) {
                WacoIcon(side: 28)
                Text(model.section.title)
                    .font(.system(size: 22, weight: .bold)).tracking(-0.5)
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer()
            if model.section == .home {
                LanguageMenu()
                Divider().frame(height: 15)
                Button(action: tutorial.replay) { Label(L("使い方を見る"), systemImage: "book") }
                Divider().frame(height: 15)
                Button { model.section = .settings } label: { Label(L("設定"), systemImage: "gearshape") }
            } else if model.section != .settings {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(ShotTheme.muted)
                    TextField(L("名前・画像内の文字で検索"), text: $model.search).textFieldStyle(.plain)
                    if !model.search.isEmpty {
                        Button { model.search = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .accessibilityLabel(L("検索をクリア"))
                    }
                }.padding(9).frame(width: 240).background(ShotTheme.background, in: RoundedRectangle(cornerRadius: 7))
                Button { model.importFiles() } label: { Label(L("読み込む"), systemImage: "square.and.arrow.down") }
            }
        }.buttonStyle(.plain).font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 28).frame(height: 66).background(ShotTheme.panel)
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 25) {
                if model.search.isEmpty && model.section == .all { WorkspaceCapture(model: model, compact: true) }
                HStack {
                    Text(model.search.isEmpty ? L("最近のキャプチャ") : L("検索結果")).font(.system(size: 14, weight: .semibold))
                    Text("\(model.filteredItems.count)").font(.system(size: 10, weight: .medium, design: .monospaced)).foregroundStyle(ShotTheme.muted)
                        .padding(.horizontal, 7).padding(.vertical, 3).background(ShotTheme.panel, in: Capsule())
                    if readingSearchText && !model.filteredItems.isEmpty {
                        ProgressView().controlSize(.small)
                        Text(L("画像の文字を読み取り中…")).font(.system(size: 10)).foregroundStyle(ShotTheme.muted)
                    }
                    Spacer()
                    Image(systemName: "square.grid.2x2.fill").font(.system(size: 11)).foregroundStyle(ShotTheme.accent)
                    Text(L("新しい順")).font(.system(size: 10)).foregroundStyle(ShotTheme.muted)
                }
                if model.filteredItems.isEmpty { emptyState }
                else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 230, maximum: 360), spacing: 17)], spacing: 20) {
                        ForEach(model.filteredItems) { item in
                            CaptureCard(item: item, url: model.library.url(for: item), selected: model.selectedID == item.id)
                                .onTapGesture { model.selectedID = item.id }
                                .onTapGesture(count: 2) { model.edit(item) }
                                .contextMenu { itemMenu(item) }
                                .onDrag {
                                    guard item.isProtectedSource != true else { return NSItemProvider() }
                                    return NSItemProvider(contentsOf: model.library.url(for: item)) ?? NSItemProvider()
                                }
                        }
                    }
                }
                if let item = model.selected { selectedActions(item) }
            }.padding(30)
        }
    }

    private var readingSearchText: Bool {
        !model.search.isEmpty && model.section != .videos && model.textIndex.isIndexing
    }

    private var emptyState: some View {
        VStack(spacing: 15) {
            ShotMascot(placement: .library)
            Text(readingSearchText ? L("画像の文字を読み取り中…") : (model.search.isEmpty ? L("最初の1枚を、ここから。") : L("一致するキャプチャがありません")))
                .font(.system(size: 17, weight: .medium))
            Text(readingSearchText ? L("一致する画像が見つかると、ここに表示されます。") : (model.search.isEmpty ? L("撮影した画像や動画がここに並びます。\n画像ファイルのドラッグ＆ドロップでも追加できます。") : L("別のキーワードを試してください。")))
                .font(.system(size: 11)).lineSpacing(5).foregroundStyle(ShotTheme.muted).multilineTextAlignment(.center)
            if model.search.isEmpty {
                Button { model.capture(.area) } label: {
                    HStack(spacing: 10) { Text(L("範囲を選んで撮影")); Image(systemName: "arrow.up.right") }
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(ShotTheme.accent)
                        .padding(.horizontal, 17).padding(.vertical, 10).background(ShotTheme.accent.opacity(0.07), in: Capsule())
                }.buttonStyle(.plain).padding(.top, 5)
            }
        }.frame(maxWidth: .infinity).frame(minHeight: 270)
            .background(RoundedRectangle(cornerRadius: 12).strokeBorder(ShotTheme.border, style: StrokeStyle(lineWidth: 1, dash: [5, 5])))
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Label(L("撮影ライブラリ  %@", model.totalSize), systemImage: "internaldrive")
            Spacer()
            Text(L("メニューバーからコピー履歴や撮影を開けます"))
        }.font(.system(size: 11)).foregroundStyle(ShotTheme.muted)
            .padding(.horizontal, 28).frame(height: 32)
            .background(ShotTheme.sidebar.opacity(0.55))
            .overlay(alignment: .top) { Divider() }
    }

    private func selectedActions(_ item: CaptureItem) -> some View {
        HStack(spacing: 16) {
            HStack {
                Text(item.title).font(.system(size: 11, weight: .medium)).lineLimit(1)
                if item.isDraft == true {
                    Text(L("自動保存")).font(.system(size: 9, weight: .medium)).foregroundStyle(ShotTheme.accent)
                }
            }
            Spacer()
            if item.kind == .image {
                Button { model.edit(item) } label: { Label(L("編集"), systemImage: "pencil.tip.crop.circle") }
                if item.isProtectedSource != true {
                    Button { model.recognize(item) } label: { Label("OCR", systemImage: "text.viewfinder") }
                    Button { model.pin(item) } label: { Image(systemName: "pin") }.help(L("最前面にピン留め"))
                }
            } else { Button(L("再生")) { model.edit(item) } }
            if item.isProtectedSource != true {
                Button { model.copy(item) } label: { Image(systemName: "doc.on.doc") }.help(L("コピー"))
                Button { model.export(item) } label: { Label(L("書き出す"), systemImage: "square.and.arrow.up") }
            }
            Button { model.favorite(item) } label: { Image(systemName: item.isFavorite ? "star.fill" : "star") }.help(L("お気に入り"))
        }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(ShotTheme.accent)
            .padding(16).background(ShotTheme.panel, in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder private func itemMenu(_ item: CaptureItem) -> some View {
        Button(item.kind == .image ? L("注釈を追加・編集") : L("動画を再生")) { model.edit(item) }
        if item.isProtectedSource != true {
            Button(L("コピー")) { model.copy(item) }
            Button(L("書き出す…")) { model.export(item) }
            if item.kind == .image {
                Button(L("テキストを認識")) { model.recognize(item) }
                Button(L("最前面にピン留め")) { model.pin(item) }
            }
        }
        Divider()
        Button(item.isFavorite ? L("お気に入りから削除") : L("お気に入りに追加")) { model.favorite(item) }
        Button(L("Finderに表示")) { model.reveal(item) }
        Divider()
        Button(L("削除…"), role: .destructive) { model.delete(item) }
    }

}

private struct CaptureCard: View {
    let item: CaptureItem
    let url: URL
    let selected: Bool
    @State private var thumbnail: NSImage?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .bottomTrailing) {
                RoundedRectangle(cornerRadius: 9).fill(ShotTheme.canvas)
                if item.isProtectedSource == true {
                    Label(L("編集画面で確認"), systemImage: "lock.fill").foregroundStyle(ShotTheme.muted)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                else if let thumbnail { Image(nsImage: thumbnail).resizable().scaledToFit().padding(12) }
                else { Image(systemName: item.kind == .video ? "play.rectangle" : "photo").font(.system(size: 30, weight: .light)).foregroundStyle(ShotTheme.muted) }
                if item.isFavorite { Image(systemName: "star.fill").font(.system(size: 11)).foregroundStyle(ShotTheme.accent).padding(10) }
                if item.kind == .video { Image(systemName: "play.circle.fill").font(.system(size: 26)).foregroundStyle(.white).shadow(radius: 4).padding(10) }
            }.frame(height: 160).clipped()
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(selected ? ShotTheme.accent.opacity(0.8) : ShotTheme.border, lineWidth: selected ? 1.5 : 1))
            Text(item.title).font(.system(size: 11, weight: .medium)).lineLimit(1)
            HStack {
                Text(item.createdAt, format: .dateTime.month().day().hour().minute())
                Spacer()
                Text(item.kind == .image ? "\(item.width) × \(item.height)" : "MP4")
            }.font(.system(size: 9)).foregroundStyle(ShotTheme.muted)
        }.contentShape(Rectangle()).task(id: item.filename + (item.isProtectedSource == true ? "-protected" : "")) {
            guard item.isProtectedSource != true else { thumbnail = nil; return }
            thumbnail = await Task.detached(priority: .utility) {
                if item.kind == .image { return NSImage(contentsOf: url) }
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = NSSize(width: 640, height: 400)
                guard let cg = try? generator.copyCGImage(at: .zero, actualTime: nil) else { return nil }
                return NSImage(cgImage: cg, size: .zero)
            }.value
        }
    }
}

struct SettingsView: View {
    @ObservedObject var model: AppModel
    let version: String
    let replayTutorial: () -> Void
    @Bindable private var language = AppLanguage.shared
    var body: some View {
        ScrollViewReader { proxy in
            settings.onChange(of: model.settingsDestination, initial: true) { _, destination in
                guard let destination else { return }
                proxy.scrollTo(destination, anchor: .top)
                model.settingsDestination = nil
            }
        }
    }

    private var settings: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 25) {
                settingsGroup(L("表示言語"), icon: "globe") {
                    Picker(L("表示言語"), selection: $language.selection) {
                        ForEach(AppLanguage.Selection.allCases, id: \.self) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .labelsHidden().pickerStyle(.segmented).controlSize(.regular)
                    .fixedSize()
                }
                settingsGroup(L("プライバシーとセキュリティ"), icon: "lock.shield") {
                    HStack(alignment: .top, spacing: 20) {
                        PrivacyControls(access: model.privacy)
                        PrivacySteps().padding(15).frame(width: 266)
                            .background(ShotTheme.background, in: RoundedRectangle(cornerRadius: 10))
                    }
                    DisclosureGroup(L("オンにしても「未許可」のままのとき")) {
                        Text(L("作業を保存し、⌘Q でWacoを終了して開き直します。更新後も変わらなければ、該当する一覧で古いWacoだけを「−」で外し、「＋」で今のWacoを追加し直してください。"))
                            .lineSpacing(3).foregroundStyle(ShotTheme.muted)
                            .fixedSize(horizontal: false, vertical: true).padding(.top, 6)
                    }
                }.id(SettingsDestination.privacy)
                settingsGroup(L("ソフトウェアアップデート"), icon: "arrow.triangle.2.circlepath") {
                    UpdateSettings(updates: model.updates, version: version) {
                        model.didCopy()
                        model.notify(L("コマンドをコピーしました"))
                    }
                }.id(SettingsDestination.updates)
                settingsGroup(L("チュートリアル"), icon: "book") {
                    HStack {
                        Text(L("%@と一緒に、コピー履歴・定型文・スクショの撮影と編集を練習できます。", ShotMascot.name))
                        Spacer()
                        Button(L("チュートリアルを開く"), action: replayTutorial)
                    }
                }
                settingsGroup(L("撮影と録画"), icon: "viewfinder") {
                    Toggle(L("撮影した画像を自動でコピー"), isOn: model.$autoCopy)
                    Toggle(L("撮影後にクイックアクセスを表示"), isOn: model.$showQuickAccess)
                    Toggle(L("画面録画にシステム音声を含める"), isOn: model.$recordAudio)
                    Picker(L("撮影タイマー"), selection: model.$captureDelay) {
                        Text(L("なし")).tag(0.0); Text(L("3秒")).tag(3.0); Text(L("5秒")).tag(5.0); Text(L("10秒")).tag(10.0)
                    }.frame(maxWidth: 320)
                }
                settingsGroup(L("クリップボードとスニペット"), icon: "clipboard") {
                    Text(L("自動収集は初期設定でオフです。保存期間、除外アプリ、ショートカットを設定できます。"))
                    Button(L("クリップボードの設定を開く…")) { model.openPastePanel(.settings) }
                }
                settingsGroup(L("キーボードショートカット"), icon: "command") {
                    ForEach(TutorialShortcut.all, id: \.digit) { item in
                        shortcut(item.title, "⌘ ⇧ " + item.digit)
                    }
                    Text(L("ショートカットが他のアプリと競合する場合は、メニューバーから操作できます。"))
                        .font(.system(size: 10)).foregroundStyle(ShotTheme.muted)
                }
                settingsGroup(L("保存先"), icon: "internaldrive") {
                    Text(model.library.root.path).font(.system(size: 11, design: .monospaced)).foregroundStyle(ShotTheme.muted).textSelection(.enabled)
                    HStack { Text(LF("%@件", model.library.items.count) + " · " + model.totalSize).font(.system(size: 11)); Spacer(); Button(L("Finderで開く")) { NSWorkspace.shared.open(model.library.root) } }
                    Button(L("履歴を再スキャン")) {
                        do { try model.library.recoverMissingItems() }
                        catch { model.fail(error) }
                    }
                    if let message = model.library.recoveryMessage {
                        Text(message).font(.system(size: 11)).foregroundStyle(ShotTheme.muted)
                    }
                }
                Text(L("Waco %@ · macOS native\n撮影・編集・画像の文字認識は、このMac内で処理します。", version))
                    .font(.system(size: 10)).lineSpacing(5).foregroundStyle(ShotTheme.muted)
            }.padding(30).frame(maxWidth: 850, alignment: .leading)
        }
    }
    private func settingsGroup<Content: View>(_ title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(title, systemImage: icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(ShotTheme.accent)
            content().font(.system(size: 12)).toggleStyle(.switch).controlSize(.small)
        }.padding(22).frame(maxWidth: .infinity, alignment: .leading).background(ShotTheme.panel, in: RoundedRectangle(cornerRadius: 12))
    }
    private func shortcut(_ name: String, _ keys: String) -> some View {
        HStack { Text(name).foregroundStyle(ShotTheme.text); Spacer(); Text(keys).font(.system(size: 11, design: .monospaced)).foregroundStyle(ShotTheme.muted) }.frame(maxWidth: 450)
    }
}

private struct AvailableUpdateBanner: View {
    @ObservedObject var updates: AppUpdateController

    var body: some View {
        if let version = updates.availableVersion {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.title3).foregroundStyle(ShotTheme.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("Waco %@ にアップデートできます", version))
                        .font(.system(size: 12, weight: .semibold))
                    Text(updates.installNotice).font(.caption).foregroundStyle(ShotTheme.muted)
                    if let message = updates.message {
                        Text(message).font(.caption).foregroundStyle(ShotTheme.muted).textSelection(.enabled)
                    }
                }
                Spacer()
                InstallUpdateButton(updates: updates)
            }
            .padding(.horizontal, 30).padding(.vertical, 12)
            .background(ShotTheme.accentSoft)
        }
    }
}

private struct InstallUpdateButton: View {
    @ObservedObject var updates: AppUpdateController

    var body: some View {
        Button(action: updates.installAvailableUpdate) {
            HStack(spacing: 6) {
                if updates.isDownloading { ProgressView().controlSize(.small) }
                if updates.isReadyToInstall {
                    Text(L("終了して更新"))
                } else if updates.isDownloading || updates.isStaging {
                    Text(L("ダウンロード中…"))
                } else {
                    Text(updates.usesDiskImage ? L("DMGをダウンロード…") : L("アップデート…"))
                }
            }
        }
        .buttonStyle(.borderedProminent)
        .disabled(updates.isDownloading || updates.isChecking)
        .help(updates.installNotice)
    }
}

private struct UpdateSettings: View {
    @ObservedObject var updates: AppUpdateController
    let version: String
    let didCopy: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L("現在のバージョン  %@", version))
                Spacer()
                Button(updates.isChecking ? L("確認中…") : L("アップデートを確認"), action: updates.checkManually)
                    .disabled(updates.isChecking || updates.isDownloading)
            }
            if let version = updates.availableVersion {
                HStack {
                    Text(L("バージョン %@ が利用できます", version)).fontWeight(.medium)
                    Spacer()
                    InstallUpdateButton(updates: updates)
                }
                Text(updates.installNotice).font(.caption).foregroundStyle(ShotTheme.muted)
            }
            if let message = updates.message {
                Text(message).foregroundStyle(ShotTheme.muted).textSelection(.enabled)
            }
            Divider()
            Toggle(L("起動時と6時間ごとにアップデートを確認"), isOn: $updates.autoCheck)
            VStack(alignment: .leading, spacing: 5) {
                Toggle(L("正式版を自動でインストール"), isOn: $updates.autoInstall)
                    .disabled(!updates.canAutoInstall || updates.isDownloading)
                Text(updates.canAutoInstall
                     ? L("自動確認もオンになります。署名を確認した更新をWacoの終了時（⌘Q）に適用します。ウインドウを閉じるだけでは更新されません。")
                     : L("自動更新には、書き込み可能な「アプリケーション」フォルダにWaco.appをインストールしてください。"))
                    .font(.caption).foregroundStyle(ShotTheme.muted).fixedSize(horizontal: false, vertical: true)
            }
            Toggle(L("新しいバージョンをmacOSの通知で知らせる"),
                   isOn: Binding(get: { updates.notificationsEnabled }, set: updates.setNotificationsEnabled))
            if let command = InstallCommand(bundle: Bundle.main.bundleURL, updateVersion: updates.commandVersion) {
                Divider()
                InstallCommandView(command: command, copied: didCopy)
            }
        }
    }
}
