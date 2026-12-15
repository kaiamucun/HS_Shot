import SwiftUI

private extension TutorialStep {
    var label: String {
        switch self {
        case .welcome: "はじめに"
        case .clipboard: "コピー履歴"
        case .snippet: "定型文"
        case .capture: "スクリーンショット"
        case .editing: "編集と文字認識"
        case .permission: "使い始める準備"
        case .shortcuts: "ショートカット"
        }
    }

    var title: String {
        switch self {
        case .welcome: "Wacoへようこそ！"
        case .clipboard: "前のコピーを貼り付けてみよう"
        case .snippet: "いつもの文章に宛名と日付を入れよう"
        case .capture: "わんころを撮ってみよう"
        case .editing: "スクショにひと工夫"
        case .permission: "使いたい機能だけ設定しよう"
        case .shortcuts: "覚えておくと便利なキー"
        }
    }

    var nextTitle: String {
        switch self {
        case .welcome: "コピペを試す"
        case .clipboard: "定型文を試す"
        case .snippet: "スクショを試す"
        case .capture: "編集を試す"
        case .editing: "使い始める準備へ"
        case .permission: "ショートカットを見る"
        case .shortcuts: "ガイドを終える"
        }
    }
}

struct TutorialView: View {
    let step: TutorialStep
    @ObservedObject var session: TutorialSession
    let screenPermission: Bool
    let requestPermission: () -> Void
    let openPasteSettings: () -> Void
    @AccessibilityFocusState private var readingTitle: Bool
    static let size = CGSize(width: 840, height: 520)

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
                }.padding(.bottom, 17)

                page.id(step)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.bottom, 16)
                Divider()
                footer.padding(.top, 16)
            }.padding(.horizontal, 32).padding(.top, 28).padding(.bottom, 21)
        }
        .frame(width: Self.size.width, height: Self.size.height)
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

    @ViewBuilder private var page: some View {
        switch step {
        case .welcome: welcome
        case .clipboard: TutorialClipboard(history: $session.history)
        case .snippet: TutorialSnippet(recipient: $session.recipient)
        case .capture: TutorialPractice(selection: $session.captureSelection)
        case .editing: TutorialEditPractice(tool: $session.editTool)
        case .permission: permissions
        case .shortcuts: shortcuts
        }
    }

    private var footer: some View {
        HStack(spacing: 18) {
            if step != .welcome {
                Button(action: session.back) {
                    Label("戻る", systemImage: "chevron.left")
                }.buttonStyle(.plain).keyboardShortcut(.leftArrow, modifiers: [])
            }
            Spacer()
            if step == .clipboard && session.history.reply == nil {
                Button("この練習を飛ばす", action: session.next).buttonStyle(.plain)
                    .foregroundStyle(ShotTheme.muted)
                primary(session.history.selection.order.count > 1
                        ? "\(session.history.selection.order.count)件をまとめ貼り" : "返信欄に貼り付ける",
                        icon: "return") { session.history.paste() }
            } else {
                primary(step.nextTitle, icon: step == .shortcuts ? "checkmark" : "arrow.right", action: session.next)
            }
        }
    }

    private func primary(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title)
                Image(systemName: icon).font(.system(size: 12, weight: .semibold))
            }.frame(minWidth: 100, minHeight: 20)
        }
        .buttonStyle(.borderedProminent).controlSize(.large)
        .keyboardShortcut(.defaultAction)
    }

    private var navigation: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 11) {
                ShotMascot(placement: .sidebar)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Waco").font(.system(size: 21, weight: .bold, design: .rounded))
                    Text("はじめてガイド").font(.system(size: 12)).foregroundStyle(ShotTheme.muted)
                }
            }.padding(.leading, 8).padding(.top, 25).padding(.bottom, 20)
            ForEach(TutorialStep.allCases, id: \.self) { page in
                let active = page == step
                let done = session.practiced(page)
                Button { session.go(to: page) } label: {
                    HStack(spacing: 11) {
                        Group {
                            if done {
                                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                            } else {
                                Text("\(page.number)").font(.system(size: 12, weight: .semibold, design: .rounded))
                            }
                        }.foregroundStyle(active || done ? .white : ShotTheme.muted)
                            .frame(width: 23, height: 23)
                            .background(done ? Color.teal : active ? ShotTheme.accent : .white, in: Circle())
                        Text(page.label).fontWeight(active ? .semibold : .regular)
                        Spacer()
                    }.padding(.horizontal, 11).frame(height: 42)
                        .foregroundStyle(active ? ShotTheme.accent : ShotTheme.text)
                        .background(active ? ShotTheme.accent.opacity(0.1) : Color.clear, in: RoundedRectangle(cornerRadius: 9))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
                    .accessibilityLabel(page.label + (done ? "、練習済み" : ""))
            }
            Spacer()
            Button(action: session.dismiss) {
                Label(step == .shortcuts ? "閉じる" : "ガイドをスキップ", systemImage: "xmark")
                    .foregroundStyle(ShotTheme.muted)
            }.buttonStyle(.plain).keyboardShortcut(.cancelAction)
                .padding(.leading, 12).padding(.bottom, 31)
        }
        .padding(.horizontal, 14).frame(width: 236)
        .background(ShotTheme.background)
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 20) {
                ShotMascot(placement: .library).scaleEffect(1.4).frame(width: 148)
                VStack(alignment: .leading, spacing: 8) {
                    Text("こんにちは、わんころです！").font(.system(size: 17, weight: .bold))
                    Text("コピペとスクショのコツを、\n一緒に試してみましょう。").lineSpacing(4)
                }.padding(.horizontal, 19).padding(.vertical, 17)
                    .background(ShotTheme.panel, in: RoundedRectangle(cornerRadius: 18))
                    .shadow(color: ShotTheme.text.opacity(0.08), radius: 6, y: 4)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(PracticeSky()).clipShape(RoundedRectangle(cornerRadius: 15))
            HStack(spacing: 14) {
                startAt(.clipboard, title: "コピペの練習", detail: "前のコピー・定型文", icon: "clipboard")
                startAt(.capture, title: "スクショの練習", detail: "範囲選択・画像編集", icon: "viewfinder")
            }
            hint("練習はすべてサンプルです。コピー履歴の自動収集や画面収録の許可は不要です。")
        }
    }

    private func startAt(_ destination: TutorialStep, title: String, detail: String, icon: String) -> some View {
        Button { session.go(to: destination) } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 21)).foregroundStyle(ShotTheme.accent)
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.system(size: 15, weight: .semibold))
                    Text(detail).font(.system(size: 12)).foregroundStyle(ShotTheme.muted)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(ShotTheme.muted)
            }
            .padding(16).background(ShotTheme.background, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 17) {
            Text("どちらも任意です。今は何も変えずに先へ進めます。")
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Label("コピー履歴を残す", systemImage: "clipboard").fontWeight(.semibold)
                    Spacer()
                    Button("除外アプリとキーの設定…", action: openPasteSettings)
                }
                Text("先に記録しないアプリを選び、ホームで「自動収集」をオンにすると、次のコピーから記録します。オフのままでも「今のコピーを追加」で保存できます。")
                Text("ホームから開いたときは、コピーして貼り付け先で ⌘V。ほかのアプリに自動で貼り付けるには、アクセシビリティの許可が必要です。")
                    .font(.system(size: 12)).foregroundStyle(ShotTheme.muted)
            }.padding(16).background(ShotTheme.background, in: RoundedRectangle(cornerRadius: 12))

            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Label("スクショ・録画・画面の文字認識", systemImage: "viewfinder").fontWeight(.semibold)
                    Spacer()
                    if screenPermission {
                        Label("許可済み", systemImage: "checkmark.circle.fill").foregroundStyle(ShotTheme.accent)
                    } else {
                        Button("画面収録を許可…", action: requestPermission)
                    }
                }
                if screenPermission {
                    Text("準備ができました。ホームの「範囲を選択」から撮影できます。")
                } else {
                    Text("システム設定の「プライバシーとセキュリティ」で「画面収録」または「画面とシステムオーディオの収録」を開き、Wacoをオンにします。")
                    Text("再起動を求められたら、Wacoを開き直してください。")
                        .font(.system(size: 12)).foregroundStyle(ShotTheme.muted)
                }
            }.padding(16).background(ShotTheme.background, in: RoundedRectangle(cornerRadius: 12))
            hint("後から変更するときは、Wacoの左下にある「設定」を開きます。")
        }.lineSpacing(3)
    }

    private var shortcuts: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("⌘ は Command、⇧ は Shift です。下のキーを押すと実際に撮影や録画が始まります。")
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
                    }.frame(height: 38).accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(shortcut.title)、Command Shift \(shortcut.digit)")
                }
            }.padding(.horizontal, 16).padding(.vertical, 7)
                .background(ShotTheme.background, in: RoundedRectangle(cornerRadius: 12))
            Text("コピー履歴はホームから開けます。「保存とショートカットの設定」で ⌘⇧V などを選ぶと、ほかのアプリからも呼び出せます。").lineSpacing(3)
            hint("このガイドは、ホームの「使い方を見る」からいつでも開けます。")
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
