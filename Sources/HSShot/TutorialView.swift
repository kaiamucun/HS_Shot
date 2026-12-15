import SwiftUI

private extension TutorialStep {
    var label: String {
        switch self {
        case .welcome: "はじめに"
        case .permission: "画面収録の許可"
        case .capture: "撮影と録画"
        case .editing: "編集と文字認識"
        case .clipboard: "コピーと定型文"
        case .shortcuts: "ショートカット"
        }
    }

    var title: String {
        switch self {
        case .welcome: "HS Shotへようこそ"
        case .permission: "画面の撮影を許可する"
        case .capture: "撮りたい範囲を囲んでみよう"
        case .editing: "画像に書き込む、文字を取り出す"
        case .clipboard: "よく使う言葉をすぐに貼り付ける"
        case .shortcuts: "覚えておくと便利なキー"
        }
    }
}

struct TutorialView: View {
    let step: TutorialStep
    let session: TutorialSession
    let screenPermission: Bool
    let requestPermission: () -> Void
    @AccessibilityFocusState private var readingTitle: Bool

    var body: some View {
        HStack(spacing: 0) {
            navigation
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(step.title).font(.system(size: 23, weight: .bold)).tracking(-0.6)
                        .accessibilityAddTraits(.isHeader).accessibilityFocused($readingTitle)
                    Spacer()
                    Text("\(step.number) / \(TutorialStep.allCases.count)")
                        .font(.system(size: 13, weight: .medium, design: .rounded)).foregroundStyle(ShotTheme.muted)
                }.padding(.bottom, 14)
                VStack(alignment: .leading, spacing: 16) {
                    switch step {
                    case .welcome: welcome
                    case .permission: permissions
                    case .capture: capture
                    case .editing: editing
                    case .clipboard: clipboard
                    case .shortcuts: shortcuts
                    }
                }
                .id(step)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .lineSpacing(4)
                .padding(.bottom, 18)
                Divider()
                HStack(spacing: 18) {
                    if step != .welcome {
                        Button(action: session.back) {
                            Label("戻る", systemImage: "chevron.left")
                        }.buttonStyle(.plain).keyboardShortcut(.leftArrow, modifiers: [])
                    }
                    Spacer()
                    Button(action: session.next) {
                        HStack(spacing: 7) {
                            Text(nextTitle)
                            Image(systemName: step == .shortcuts ? "checkmark" : "arrow.right")
                                .font(.system(size: 12, weight: .semibold))
                        }.frame(minWidth: 88, minHeight: 20)
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                }.padding(.top, 18)
            }.padding(.horizontal, 32).padding(.top, 32).padding(.bottom, 22)
        }
        .frame(width: 792, height: 488)
        .font(.system(size: 13))
        .foregroundStyle(ShotTheme.text)
        .background(ShotTheme.panel)
        .tint(ShotTheme.accent)
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .shadow(color: ShotTheme.text.opacity(0.2), radius: 26, y: 10)
        .environment(\.colorScheme, .light)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .onChange(of: step, initial: true) { _, _ in readingTitle = true }
    }

    private var nextTitle: String {
        switch step {
        case .welcome: "はじめる"
        case .permission where !screenPermission: "あとで設定"
        case .shortcuts: "完了"
        default: "次へ"
        }
    }

    private var navigation: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 9) {
                ShotMascot(placement: .sidebar)
                VStack(alignment: .leading, spacing: 2) {
                    Text("HS Shot").font(.system(size: 19, weight: .bold, design: .rounded))
                    Text("チュートリアル").font(.system(size: 11)).foregroundStyle(ShotTheme.muted)
                }
            }.padding(.leading, 6).padding(.top, 24).padding(.bottom, 20)
            ForEach(TutorialStep.allCases, id: \.self) { page in
                let selected = page == step
                Button { session.go(to: page) } label: {
                    HStack(spacing: 11) {
                        Text("\(page.number)").font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(selected ? .white : ShotTheme.muted)
                            .frame(width: 23, height: 23)
                            .background(selected ? ShotTheme.accent : .white, in: Circle())
                        Text(page.label).fontWeight(selected ? .semibold : .regular)
                        Spacer()
                    }.padding(.horizontal, 10).frame(height: 42)
                        .foregroundStyle(selected ? ShotTheme.accent : ShotTheme.text)
                        .background(selected ? ShotTheme.accent.opacity(0.1) : Color.clear, in: RoundedRectangle(cornerRadius: 9))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer()
            Button(action: session.dismiss) {
                Label(step == .shortcuts ? "閉じる" : "スキップ", systemImage: "xmark")
                    .foregroundStyle(ShotTheme.muted)
            }.buttonStyle(.plain).keyboardShortcut(.cancelAction)
                .padding(.leading, 12).padding(.bottom, 32)
        }
        .padding(.horizontal, 14).frame(width: 210)
        .background(ShotTheme.background)
    }

    private var welcome: some View {
        Group {
            Text("こんにちは、\(ShotMascot.name)です！ 撮影や編集、コピー履歴の使い方をご案内します。")
            TutorialPractice(interactive: false)
            hint("左の目次から気になる項目に移れます。スキップしても「設定」からいつでも見直せます。")
        }
    }

    private var permissions: some View {
        Group {
            Text("スクリーンショット、録画、画面上の文字認識には、macOSの「画面収録」の許可が必要です。")
            HStack(spacing: 14) {
                Image(systemName: screenPermission ? "checkmark.shield.fill" : "lock.shield")
                    .font(.system(size: 27)).foregroundStyle(screenPermission ? Color.green : ShotTheme.accent)
                Text(screenPermission ? "画面の撮影は許可されています" : "画面の撮影は未許可です").fontWeight(.semibold)
                Spacer()
                if !screenPermission {
                    Button("アクセスを許可…", action: requestPermission).controlSize(.large)
                }
            }.padding(18).background(ShotTheme.accentSoft, in: RoundedRectangle(cornerRadius: 12))
            if screenPermission {
                row("viewfinder", "撮影の準備ができました", "「次へ」を押すと、サンプル画像で範囲選択を試せます。")
            } else {
                row("gearshape", "「アクセスを許可」をクリック",
                    "システム設定の「プライバシーとセキュリティ」から「画面収録」または「画面とシステムオーディオの収録」を開きます。")
                row("arrow.clockwise", "HS Shotをオンにして、アプリを再起動", "初回の案内は再起動後も続きから見られます。")
            }
            Spacer(minLength: 0)
            hint("許可は後からでも設定できます。手元の画像は「読み込む」から編集できます。")
        }
    }

    private var capture: some View {
        Group {
            Text("\(ShotMascot.name)を囲むように、点線の左上から右下までドラッグしてみましょう。")
            TutorialPractice(interactive: true)
            row("viewfinder", "スクリーンショット　⌘⇧2", "実際の画面でも同じようにドラッグします。取り消すときはEscです。")
            row("record.circle", "画面を録画　⌘⇧9", "ポインタのある画面を録画します。もう一度押すと停止して保存します。")
        }
    }

    private var editing: some View {
        Group {
            Text("撮影後に左下のプレビューをクリックするか、ライブラリの画像をダブルクリックすると編集できます。")
            row("pencil.tip", "矢印や文字を追加", "「矢印」を選んでドラッグします。「テキスト」は画像をクリックして入力し、Returnで確定。「完了」で保存します。")
            row("lock.fill", "隠してから共有", "「共有用に撮影」なら撮影直後の自動コピーを保留します。「塗りつぶし秘匿」で隠して「編集済みをコピーして完了」を押します。")
            row("text.viewfinder", "文字を取り出す　⌘⇧8", "文字のある範囲を囲むと、認識した文章が開きます。読み間違いを直し、必要な部分を選んで「選択をコピー」を押します。")
            Spacer(minLength: 0)
            hint("編集途中の画像は自動保存されます。再編集用の元画像もMacに残ります。")
        }
    }

    private var clipboard: some View {
        Group {
            Text("左のサイドバーにある「コピー履歴」と「スニペット」を使います。")
            row("clipboard", "コピーしたものを後で使う", "「コピー履歴」→「今のコピーを追加」で保存。検索して選び、コピーしたら貼り付け先で⌘Vを押します。自動収集は初期設定でオフです。")
            row("text.badge.plus", "定型文を登録する", "「スニペット」→「新規」で定型文を作り、「保存」を押します。日付や宛名の入力欄も差し込めます。")
            TutorialSnippetExample()
            Spacer(minLength: 0)
            hint("自動収集を使う場合は、先に履歴の設定で除外するアプリを選びましょう。")
        }
    }

    private var shortcuts: some View {
        Group {
            Text("⌘ はCommand、⇧ はShiftです。2つを押したまま数字キーを押します。")
            VStack(spacing: 0) {
                ForEach(TutorialShortcut.all, id: \.digit) { shortcut in
                    HStack {
                        Label(shortcut.title, systemImage: shortcut.icon)
                        Spacer()
                        ForEach(["⌘", "⇧", shortcut.digit], id: \.self) { key in
                            Text(key).font(.system(size: 15, weight: .medium, design: .rounded))
                                .frame(width: 32, height: 27)
                                .background(ShotTheme.panel, in: RoundedRectangle(cornerRadius: 6))
                                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(ShotTheme.border))
                        }
                    }.frame(height: 43).accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(shortcut.title)、Command Shift \(shortcut.digit)")
                }
            }.padding(.horizontal, 16).padding(.vertical, 8)
                .background(ShotTheme.background, in: RoundedRectangle(cornerRadius: 12))
            hint("ほかのアプリとキーが重なるときは、MacのメニューバーにあるHS Shotからも操作できます。")
        }
    }

    private func row(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.system(size: 16)).foregroundStyle(ShotTheme.accent)
                .frame(width: 32, height: 32).background(ShotTheme.accentSoft, in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(detail).font(.system(size: 12)).foregroundStyle(ShotTheme.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func hint(_ message: String) -> some View {
        Label(message, systemImage: "lightbulb")
            .font(.system(size: 12)).foregroundStyle(ShotTheme.muted)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct TutorialShortcut {
    let title: String
    let icon: String
    let digit: String

    static let all = [
        TutorialShortcut(title: "範囲を選択", icon: "viewfinder", digit: "2"),
        TutorialShortcut(title: "画面全体", icon: "display", digit: "6"),
        TutorialShortcut(title: "ウィンドウ", icon: "macwindow", digit: "7"),
        TutorialShortcut(title: "テキストを認識", icon: "text.viewfinder", digit: "8"),
        TutorialShortcut(title: "録画を開始・停止", icon: "record.circle", digit: "9")
    ]
}

private struct TutorialSnippetExample: View {
    @State private var preview: String?
    private let sample = "{{date}} の作業報告です。"
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 8) {
                Text("定型文の例").font(.caption).foregroundStyle(ShotTheme.muted)
                Text(preview ?? sample).fontWeight(.medium)
            }
            Spacer()
            Button(preview == nil ? "今日の日付を差し込む" : "例を元に戻す") {
                preview = preview == nil ? try? SnippetTemplate(sample).render() : nil
            }
        }.padding(16).background(ShotTheme.accentSoft, in: RoundedRectangle(cornerRadius: 12))
    }
}
