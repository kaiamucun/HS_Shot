import SwiftUI

private extension TutorialStep {
    var label: String {
        switch self {
        case .welcome: L("はじめに")
        case .clipboard: L("コピー履歴")
        case .snippet: L("定型文")
        case .capture: L("範囲を選択")
        case .editing: L("編集と文字認識")
        case .permission: L("使い始める準備")
        case .shortcuts: L("ショートカット")
        }
    }

    var nextTitle: String {
        switch self {
        case .welcome: L("はじめる")
        case .clipboard: L("定型文を試す")
        case .snippet: L("スクショを試す")
        case .capture: L("編集を試す")
        case .editing: L("設定へ")
        case .permission: L("次へ進む")
        case .shortcuts: L("Wacoを使う")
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    static let size = CGSize(width: 840, height: 520)

    var body: some View {
        ZStack {
            switch step {
            case .welcome: welcome
            case .clipboard: TutorialClipboard(session: session, shortcuts: session.shortcuts)
            case .snippet: TutorialSnippet(recipient: $session.recipient)
            case .capture: TutorialPractice(session: session)
            case .editing: TutorialEditPractice(session: session)
            case .permission: permissions
            case .shortcuts: shortcuts
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: step)
        .background {
            Button(L("キャンセル"), action: session.cancelOrDismiss)
                .keyboardShortcut(.cancelAction).hidden()
        }
        .overlay(alignment: .topLeading) { LanguageMenu().padding(16) }
        .overlay(alignment: .topTrailing) { controls }
        .overlay(alignment: .bottom) { footer }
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

    private var controls: some View {
        HStack(spacing: 10) {
            WacoIcon(side: 24)
            Menu {
                ForEach(TutorialStep.allCases, id: \.self) { page in
                    Button { session.go(to: page) } label: {
                        if session.practiced(page) { Label(page.label, systemImage: "checkmark") }
                        else { Text(page.label) }
                    }
                }
            } label: {
                Text("\(step.number) / \(TutorialStep.allCases.count)").monospacedDigit()
            }.menuStyle(.borderlessButton).fixedSize()
                .accessibilityLabel(L("目次、%@ / %@、%@", String(step.number), String(TutorialStep.allCases.count), step.label))
                .accessibilityFocused($readingTitle)
            Button(action: session.dismiss) {
                Image(systemName: "xmark").fontWeight(.semibold).frame(width: 25, height: 25)
                    .background(ShotTheme.sidebar.opacity(0.8), in: Circle())
            }.buttonStyle(.plain)
                .help(L("ガイドを閉じる")).accessibilityLabel(L("ガイドを閉じる"))
        }.foregroundStyle(ShotTheme.muted).padding(16)
    }

    private var footer: some View {
        HStack(spacing: 16) {
            if step != .welcome {
                Button(action: session.back) {
                    Image(systemName: "chevron.left").font(.system(size: 15, weight: .semibold))
                        .frame(width: 36, height: 36).background(.white.opacity(0.72), in: Circle())
                }.buttonStyle(.plain).keyboardShortcut(.leftArrow, modifiers: [])
                    .accessibilityLabel(L("戻る"))
            }
            Spacer()
            if step == .clipboard && session.history.reply == nil {
                Button(L("スキップ"), action: session.next).buttonStyle(.plain).foregroundStyle(ShotTheme.muted)
                if session.taps == 1 {
                    primary(L("もう一度 V を押す"), icon: "keyboard", action: session.pressHistory)
                } else if session.taps >= 2 {
                    primary(L("指を離して貼る"), icon: "return") { session.changeModifiers([]) }
                } else if session.historyOpen {
                    primary(session.history.selection.order.count > 1 ? L("まとめて貼る") : L("返信欄に貼る"),
                            icon: "return", action: session.pasteExample)
                } else {
                    primary(L("キーを試す"), icon: "keyboard", action: session.pressHistory)
                }
            } else if step == .capture && session.captureSelection == nil {
                Button(L("スキップ"), action: session.next).buttonStyle(.plain).foregroundStyle(ShotTheme.muted)
                if session.captureArmed {
                    primary(L("見本を選択"), icon: "viewfinder") { session.captureSelection = TutorialRegion.example }
                } else {
                    primary(L("キーを試す"), icon: "keyboard") { session.pressCapture("2") }
                }
            } else if step != .welcome && step != .shortcuts {
                primary(step.nextTitle, action: session.next)
            }
        }.padding(.horizontal, 24).padding(.bottom, 20)
    }

    private func primary(_ title: String, icon: String = "arrow.right", wide: Bool = false,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Text(title)
                Image(systemName: icon).font(.system(size: 13, weight: .bold))
            }
            .font(.system(size: wide ? 17 : 14, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 22).frame(minWidth: wide ? 274 : 120, minHeight: wide ? 48 : 40)
            .background(LinearGradient(colors: [Color(red: 0.12, green: 0.56, blue: 1), ShotTheme.accent],
                                       startPoint: .top, endPoint: .bottom), in: Capsule())
            .shadow(color: ShotTheme.accent.opacity(0.19), radius: 6, y: 3)
            .contentShape(Capsule())
        }.buttonStyle(.plain).keyboardShortcut(.defaultAction)
    }

    private var welcome: some View {
        ZStack {
            GuideSky(celebrate: true)
            VStack(spacing: 0) {
                ShotMascot(placement: .library)
                    .scaleEffect(1.2).frame(height: 132)
                    .phaseAnimator(reduceMotion ? [false] : [false, true]) { mascot, up in
                        mascot.offset(y: up ? -7 : 0).rotationEffect(.degrees(up ? -3 : 0), anchor: .bottom)
                    } animation: { _ in .easeInOut(duration: 1.35) }
                Text("Waco").font(.system(size: 56, weight: .heavy, design: .rounded)).tracking(-2)
                    .foregroundStyle(ShotTheme.accent).accessibilityAddTraits(.isHeader)
                Text(L("コピペとスクショを、わんころと一緒に。"))
                    .font(.system(size: 21, weight: .bold)).padding(.top, 14)
                Text(L("設定なしで、すぐに練習できます。"))
                    .font(.system(size: 14)).padding(.top, 10)
                primary(L("はじめる"), wide: true, action: session.next).padding(.top, 35)
                Button(L("スクショから試す")) { session.go(to: .capture) }
                    .buttonStyle(.plain).fontWeight(.medium).padding(.top, 19)
            }
        }
    }

    private var permissions: some View {
        GuidePage(section: L("使い始める準備"), icon: "slider.horizontal.3", title: L("使う機能だけ設定しよう")) {
            VStack(spacing: 20) {
                ShotMascot(placement: .library).scaleEffect(1.25).frame(height: 148)
                Text(L("設定はあとからでも。")).font(.system(size: 17, weight: .bold))
                Text(L("左下の「設定」から変更できます。"))
                    .multilineTextAlignment(.center).lineSpacing(4)
            }
        } instructions: {
            VStack(alignment: .leading, spacing: 16) {
                Label(L("コピー履歴を残す"), systemImage: "clipboard").font(.headline)
                Text(L("除外するアプリを選び、ホームで「自動収集」をオン。"))
                Text(L("自動貼り付けにはアクセシビリティの許可が必要です。"))
                    .foregroundStyle(ShotTheme.muted)
                Button(L("除外アプリとキーの設定…"), action: openPasteSettings)
                Divider().padding(.vertical, 4)
                Label(L("スクショ・文字認識・録画"), systemImage: "viewfinder").font(.headline)
                if screenPermission {
                    Label(L("画面収録は許可済みです。"), systemImage: "checkmark.circle.fill")
                        .foregroundStyle(ShotTheme.accent)
                } else {
                    Text(L("システム設定でWacoの画面収録を許可してください。"))
                    Button(L("画面収録を許可…"), action: requestPermission)
                }
            }.lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var shortcuts: some View {
        ZStack {
            GuideSky(celebrate: true)
            VStack(spacing: 0) {
                HStack(spacing: 7) {
                    WacoIcon(side: 22)
                    Text(L("画面右上のメニューバーで、わんころをクリック"))
                }
                    .font(.system(size: 14, weight: .medium))
                Text(L("コピペも、スクショも、このキーで。"))
                    .font(.system(size: 24, weight: .bold)).padding(.vertical, 26)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 60) {
                    VStack(spacing: 14) {
                        Text(L("コピー履歴")).font(.headline)
                        GuideKeys(modifiers: session.historyBinding.eventModifiers, key: "V") { session.go(to: .clipboard) }
                        Text(historyStatus)
                    }
                    VStack(spacing: 14) {
                        Text(L("範囲を選択")).font(.headline)
                        GuideKeys(key: "2") { session.go(to: .capture) }
                        Text(session.captureConflicts.contains("2") ? L("競合中・メニューから撮影") :
                                screenPermission ? L("囲んで撮影") : L("撮影には画面収録の許可が必要"))
                    }
                }
                HStack(spacing: 20) {
                    ForEach(TutorialShortcut.all.dropFirst(), id: \.digit) { item in
                        Text("⌘⇧\(item.digit)  \(item.title)").font(.system(size: 12, weight: .medium))
                    }
                }.padding(.horizontal, 17).frame(height: 40).background(.white.opacity(0.62), in: Capsule())
                    .padding(.vertical, 25)
                primary(L("Wacoを使う"), icon: "checkmark", wide: true, action: session.next)
                Text(L("練習はホームの「使い方を見る」から。")).padding(.top, 16)
            }
        }
    }

    private var historyStatus: String {
        if session.shortcuts.conflicts.contains(.history) { return L("競合中・ホームから開けます") }
        return session.shortcuts.choices[.history, default: 0] == 0 ? L("キーはオフ・ホームから開けます") : L("押したまま V で選び、離して貼る")
    }
}

struct TutorialShortcut {
    let title: String
    let icon: String
    let digit: String

    static var all: [TutorialShortcut] {
        [
            TutorialShortcut(title: L("範囲を選択"), icon: "viewfinder", digit: "2"),
            TutorialShortcut(title: L("画面全体"), icon: "display", digit: "6"),
            TutorialShortcut(title: L("ウィンドウ"), icon: "macwindow", digit: "7"),
            TutorialShortcut(title: L("テキストを認識"), icon: "text.viewfinder", digit: "8"),
            TutorialShortcut(title: L("録画を開始・停止"), icon: "record.circle", digit: "9")
        ]
    }
}
