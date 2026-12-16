import SwiftUI

private enum DeskInk {
    static let blue = Color(red: 0.12, green: 0.33, blue: 0.81)
    static let teal = Color(red: 0.01, green: 0.49, blue: 0.44)
    static let plum = Color(red: 0.46, green: 0.27, blue: 0.62)
}

struct WorkspaceNavigation: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: ClipboardStore
    let version: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                ShotMascot(placement: .sidebar)
                Text("Waco").font(.system(size: 23, weight: .bold, design: .rounded)).tracking(-0.6)
            }.padding(.horizontal, 8).frame(height: 84)

            navigation(.home)
            group(L("クリップボード"))
            panelLinks([.history, .snippets, .recent])
            group(L("編集ツール"))
            panelLinks([.editor, .tools])
            group(L("撮影ライブラリ"))
            ForEach([LibrarySection.all, .images, .videos, .favorites], id: \.self) { section in
                navigation(section, detail: String(count(section)))
            }
            Spacer(minLength: 8)
            Divider().padding(.horizontal, 9).padding(.bottom, 8)
            navigation(.settings, detail: "v" + version)
        }
        .padding(.horizontal, 14).padding(.bottom, 13)
        .background(ShotTheme.sidebar)
    }

    private func group(_ title: String) -> some View {
        Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(ShotTheme.muted)
            .padding(.horizontal, 11).padding(.top, 18).padding(.bottom, 6)
    }

    private func navigation(_ section: LibrarySection, detail: String? = nil) -> some View {
        let active = model.section == section
        return Button {
            model.section = section
            if section != .settings {
                model.selectedID = nil
                if section == .home { model.search = "" }
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: section.icon).frame(width: 18)
                Text(section.title).fontWeight(active ? .semibold : .regular)
                    .lineLimit(1).minimumScaleFactor(0.86)
                Spacer()
                if let detail { Text(detail).font(.system(size: 11)).monospacedDigit().foregroundStyle(ShotTheme.muted) }
            }.foregroundStyle(active ? DeskInk.blue : ShotTheme.text)
                .padding(.horizontal, 11).frame(height: 35)
                .background(active ? ShotTheme.accent.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func panelLinks(_ tabs: [PasteTab]) -> some View {
        ForEach(tabs, id: \.self) { tab in
            if !store.temporary || tab.availableInTemporaryMode {
                Button { model.openPastePanel(tab) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: tab.icon).frame(width: 18)
                        Text(tab.title).lineLimit(1).minimumScaleFactor(0.85)
                        Spacer()
                        Image(systemName: "arrow.up.right").font(.system(size: 10)).foregroundStyle(ShotTheme.muted)
                    }.padding(.horizontal, 11).frame(height: 35).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
    }

    private func count(_ section: LibrarySection) -> Int {
        switch section {
        case .home, .all, .settings: return model.library.items.count
        case .images: return model.library.items.filter { $0.kind == .image }.count
        case .videos: return model.library.items.filter { $0.kind == .video }.count
        case .favorites: return model.library.items.filter(\.isFavorite).count
        }
    }
}

struct WorkspaceHome: View {
    @ObservedObject var model: AppModel
    let paste: PastePanelController

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.height < 620
            ScrollView {
                VStack(spacing: compact ? 26 : 34) {
                    WorkspaceClipboard(store: paste.store, shortcuts: paste.shortcuts,
                                       compact: compact, open: model.openPastePanel, privacy: model.privacy, showPrivacyGuide: model.showPrivacyGuide)
                    VStack(spacing: 11) {
                        HStack {
                            Text(L("編集ツール")).font(.system(size: 16, weight: .semibold))
                            Spacer()
                            Button(action: paste.resume) {
                                Label(L("編集を再開"), systemImage: "arrow.counterclockwise")
                            }.buttonStyle(.plain).font(.system(size: 12, weight: .medium)).foregroundStyle(DeskInk.blue)
                        }
                        HStack(spacing: 0) {
                            tool(L("テキスト編集"), L("検索と置換・部分コピー"), "text.cursor", DeskInk.plum) {
                                model.openPastePanel(.editor)
                            }
                            Divider().padding(.vertical, 16)
                            tool(L("画像を読み込む"), L("注釈・切り抜き・モザイク"), "photo.badge.plus", DeskInk.blue) {
                                model.importFiles()
                            }
                            Divider().padding(.vertical, 16)
                            tool(L("スポイト"), L("画面の色を取得・変換"), "eyedropper", DeskInk.teal, action: paste.pickColor)
                        }
                        .frame(height: compact ? 73 : 86)
                        .workspaceSurface()
                    }
                    WorkspaceCapture(model: model, compact: compact)
                }.padding(.horizontal, 28).padding(.vertical, compact ? 27 : 34)
            }
        }
    }

    private func tool(_ title: String, _ subtitle: String, _ icon: String, _ color: Color,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 13) {
                Image(systemName: icon).font(.system(size: 23, weight: .medium)).foregroundStyle(color).frame(width: 28)
                DeskCaption(title: title, subtitle: subtitle)
                Spacer(minLength: 0)
            }.padding(.horizontal, 18).frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
        }.buttonStyle(DeskButton())
    }
}

private struct DeskCaption: View {
    let title: String
    let subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 14, weight: .semibold))
            Text(subtitle).font(.system(size: 11)).foregroundStyle(ShotTheme.muted)
        }.lineLimit(1).minimumScaleFactor(0.88)
    }
}

private struct DeskButton: ButtonStyle {
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(ShotTheme.accent.opacity(configuration.isPressed ? 0.14 : (hover ? 0.06 : 0)))
            .onHover { hover = $0 }
    }
}

private extension View {
    func workspaceSurface() -> some View {
        background(ShotTheme.panel).clipShape(RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(ShotTheme.border))
    }
}

private struct WorkspaceClipboard: View {
    @ObservedObject var store: ClipboardStore
    @ObservedObject var shortcuts: PasteShortcuts
    let compact: Bool
    let open: (PasteTab) -> Void
    let privacy: PrivacyAccess
    let showPrivacyGuide: () -> Void
    @State private var confirm = false

    private var historyKeyMenu: some View {
        let keys = PasteAction.history.bindings
        let choice = shortcuts.choices[.history, default: 0]
        let conflict = shortcuts.conflicts.contains(.history)
        return Menu {
            Text(L("ほかのアプリから履歴を開くキー"))
            Picker(L("コピー履歴"), selection: Binding(
                get: { shortcuts.choices[.history, default: 0] },
                set: { shortcuts.choose($0, for: .history) }
            )) {
                ForEach(keys.indices, id: \.self) { index in
                    Text(keys[index].name).tag(index)
                }
            }.pickerStyle(.inline).labelsHidden()
        } label: {
            if conflict {
                Label(L("競合中"), systemImage: "exclamationmark.triangle")
            } else {
                Text(L("履歴キー　%@", keys[choice].name))
            }
        }
        .menuStyle(.borderlessButton).fixedSize().font(.system(size: 12, weight: .medium))
        .foregroundStyle(conflict ? Color.orange : DeskInk.blue)
        .help(conflict ? L("このキーは登録できませんでした。別の組み合わせを選んでください。") : L("ほかのアプリから履歴を開くキーを設定"))
    }

    var body: some View {
        VStack(spacing: 11) {
            HStack {
                Text(L("クリップボード")).font(.system(size: 16, weight: .semibold))
                Spacer()
                if shortcuts.autoPaste && !privacy.granted.contains(.accessibility) {
                    Button(action: showPrivacyGuide) {
                        Label(L("自動貼り付けを設定…"), systemImage: "lock.open")
                    }.buttonStyle(.plain).font(.system(size: 12, weight: .medium)).foregroundStyle(DeskInk.blue)
                    Divider().frame(height: 14).padding(.horizontal, 4)
                }
                Button { open(.settings) } label: {
                    Label(L("保存とショートカットの設定"), systemImage: "slider.horizontal.3")
                }.buttonStyle(.plain).font(.system(size: 12, weight: .medium)).foregroundStyle(DeskInk.blue)
            }
            HStack(spacing: 16) {
                VStack(spacing: 0) {
                    Button { open(.history) } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 9) {
                                    Text(store.temporary ? L("一時履歴") : L("コピー履歴"))
                                        .font(.system(size: 23, weight: .bold)).lineLimit(1).minimumScaleFactor(0.76)
                                    Image(systemName: "arrow.up.right").font(.system(size: 16, weight: .semibold))
                                }
                                Text(store.temporary ? L("通常の履歴や定型文は非表示です。") : L("文章や画像を検索して貼り付け"))
                                    .font(.system(size: 12)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                            ShotMascot(placement: .library).scaleEffect(compact ? 0.85 : 1)
                                .frame(width: 84, height: compact ? 91 : 110)
                        }.padding(.horizontal, 20).frame(maxWidth: .infinity, maxHeight: .infinity)
                            .foregroundStyle(.white).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    HStack(spacing: 10) {
                        Toggle(L("自動収集"), isOn: Binding(get: { store.enabled }, set: { on in
                            if on { confirm = true } else { store.enabled = false }
                        })).toggleStyle(.switch).controlSize(.small).tint(DeskInk.teal)
                            .help(!store.enabled ? L("オンにすると次のコピーから記録") :
                                (store.temporary ? L("終了時に消去") : L("このMacに暗号化して保存")))
                        Text(store.enabled ? L("オン") : L("オフ")).font(.system(size: 11, weight: .medium))
                        Spacer(minLength: 0)
                        if store.errorMessage != nil {
                            Button(L("保存状態を確認")) { open(.settings) }.buttonStyle(.link)
                        } else {
                            historyKeyMenu
                        }
                    }.padding(.horizontal, 19).frame(height: compact ? 43 : 49)
                        .background(ShotTheme.accentSoft)
                }
                .frame(maxWidth: .infinity)
                .background(DeskInk.blue).clipShape(RoundedRectangle(cornerRadius: 13))
                if store.temporary {
                    VStack(alignment: .leading, spacing: 10) {
                        Label(L("一時履歴を使用中"), systemImage: "eye.slash").font(.headline)
                        Text(L("スニペットと最近のファイルは、一時履歴を終了すると使えます。"))
                            .font(.callout).foregroundStyle(ShotTheme.muted)
                        Button(L("一時履歴の設定を開く")) { open(.settings) }
                    }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).workspaceSurface()
                } else {
                    VStack(spacing: 0) {
                        action(.snippets, L("定型文・プロンプト・画像を登録"), "text.badge.plus", DeskInk.teal)
                        Divider().padding(.horizontal, 19)
                        action(.recent, L("ダウンロードなどの登録先から貼り付け"), "folder.fill", DeskInk.plum)
                    }.frame(maxWidth: .infinity).workspaceSurface()
                }
            }.frame(height: compact ? 162 : 192)
        }.alert(L("コピー履歴の自動収集をオンにしますか？"), isPresented: $confirm) {
            Button(L("キャンセル"), role: .cancel) {}
            Button(L("除外アプリを設定…")) { open(.settings) }
            Button(L("オンにする")) { store.enabled = true }
        } message: {
            Text(store.temporary
                ? L("次のコピーから一時履歴に記録します。一時履歴を終了すると、通常の履歴への自動収集が続きます。")
                : L("次のコピーから文章・画像・ファイルの場所などをこのMacに暗号化して保存します。機密情報を扱うアプリは、先に除外してください。"))
        }
    }

    private func action(_ tab: PasteTab, _ subtitle: String, _ icon: String, _ color: Color) -> some View {
        Button { open(tab) } label: {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.system(size: 21, weight: .medium)).foregroundStyle(color)
                    .frame(width: 43, height: 43).background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                DeskCaption(title: tab.title, subtitle: subtitle)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .medium)).foregroundStyle(ShotTheme.muted)
            }.padding(.horizontal, 19).frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
        }.buttonStyle(DeskButton())
    }
}

struct WorkspaceCapture: View {
    @ObservedObject var model: AppModel
    let compact: Bool

    var body: some View {
        VStack(spacing: 11) {
            HStack {
                Text(L("撮影と録画")).font(.system(size: 16, weight: .semibold))
                if model.isBusy { ProgressView().controlSize(.small) }
                Spacer()
                if !model.privacy.granted.contains(.screenRecording) {
                    Button(action: model.showPrivacyGuide) {
                        Label(L("画面収録の設定"), systemImage: "lock.open")
                    }.buttonStyle(.plain).font(.system(size: 12, weight: .medium)).foregroundStyle(DeskInk.blue)
                    Divider().frame(height: 14).padding(.horizontal, 4)
                }
                if let area = model.lastArea {
                    Button(action: model.recaptureLastArea) {
                        HStack(spacing: 7) {
                            Label(area.title, systemImage: "camera.rotate")
                            Text(area.dimensions).monospacedDigit().foregroundStyle(ShotTheme.muted)
                        }.lineLimit(1).minimumScaleFactor(0.88)
                    }
                    .buttonStyle(.plain).disabled(!model.canCapture)
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(DeskInk.blue)
                    .help(area.forSharing ? L("同じ位置を撮影し、コピーせずに編集画面を開きます") : L("同じ位置を撮影し、新しい画像として保存します"))
                    Divider().frame(height: 15).padding(.horizontal, 6)
                }
                Menu {
                    Button(L("遅延なし")) { model.captureDelay = 0 }
                    ForEach([3, 5, 10], id: \.self) { seconds in
                        Button(L("%@秒後に撮影", String(seconds))) { model.captureDelay = Double(seconds) }
                    }
                } label: {
                    Label(model.captureDelay == 0 ? L("タイマーなし") : L("%@秒タイマー", String(Int(model.captureDelay))), systemImage: "timer")
                }.menuStyle(.borderlessButton).fixedSize().font(.system(size: 12))
            }
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    capture(L("範囲を選択"), "viewfinder", "2") { model.capture(.area) }
                        .help(L("ドラッグで撮影。前回の枠が表示されたときはReturnで同じ範囲を撮影できます"))
                    capture(L("ウィンドウ"), "macwindow", "7") { model.capture(.window) }
                    capture(L("画面全体"), "display", "6") { model.capture(.fullScreen) }
                    capture(L("画面を録画"), "record.circle", "9") { model.startRecording() }
                }.frame(height: compact ? 79 : 94)
                Divider()
                HStack(spacing: 20) {
                    Menu {
                        Button(L("範囲を選択")) { model.capture(.area, purpose: .sharing) }
                        Button(L("ウィンドウ")) { model.capture(.window, purpose: .sharing) }
                        Button(L("画面全体")) { model.capture(.fullScreen, purpose: .sharing) }
                    } label: { Label(L("共有用に撮影"), systemImage: "square.and.arrow.up") }
                        .menuStyle(.borderlessButton).fixedSize()
                        .help(L("撮影時の自動コピーを保留し、編集画面を開きます"))
                    Button { model.capture(.area, purpose: .textRecognition) } label: { Label(L("テキストを認識"), systemImage: "text.viewfinder") }
                    Button { model.startScrolling() } label: { Label(L("スクロール結合"), systemImage: "rectangle.expand.vertical") }
                    Button { model.pasteImage() } label: { Label(L("画像をペースト"), systemImage: "clipboard") }
                }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(ShotTheme.text)
                    .frame(maxWidth: .infinity).frame(height: compact ? 42 : 48)
                    .background(ShotTheme.sidebar.opacity(0.43))
            }.workspaceSurface()
                .disabled(!model.canCapture)
        }
    }

    private func capture(_ title: String, _ icon: String, _ key: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 23, weight: .medium))
                    .foregroundStyle(icon == "record.circle" ? Color.red : DeskInk.blue).frame(width: 30)
                VStack(alignment: .leading, spacing: 7) {
                    Text(title).font(.system(size: 13, weight: .semibold))
                    Text("⌘ ⇧ " + key).font(.system(size: 12, weight: .medium, design: .rounded)).foregroundStyle(ShotTheme.muted)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
        }.buttonStyle(DeskButton())
    }
}
