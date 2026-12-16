import SwiftUI

/// The tutorial and Settings use the same live checks and actions.
struct PrivacyControls: View {
    let access: PrivacyAccess
    @State private var checked = false
    @State private var manualPane: PrivacyPane?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(PrivacyPane.allCases, id: \.self) { pane in
                let allowed = access.granted.contains(pane)
                HStack(spacing: 9) {
                    Label(pane == .accessibility ? L("自動貼り付け") : L("画面収録"),
                          systemImage: pane == .accessibility ? "accessibility" : "rectangle.dashed.badge.record")
                        .font(.system(size: 13, weight: .semibold))
                    Label(allowed ? L("許可済み") : L("未許可"),
                          systemImage: allowed ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(allowed ? Color(red: 0.01, green: 0.46, blue: 0.38) : ShotTheme.muted)
                    Spacer(minLength: 0)
                    Button(L("設定を開く")) {
                        checked = false
                        if !access.open(pane) { manualPane = pane }
                    }
                    .controlSize(.regular)
                    .accessibilityLabel(L("%@の設定を開く", pane.title))
                }
                Text(pane == .accessibility
                    ? L("「%@」で他のアプリの操作を許可します。⌘C の2回押しにも使います。許可せずに ⌘V で貼ることもできます。", pane.title)
                    : L("スクショ・画面の文字認識・録画に使います。「%@」で、画面も収録できる方を選びます。", pane.title))
                    .lineSpacing(2).foregroundStyle(ShotTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                if pane == .accessibility { Divider() }
            }
            HStack(spacing: 10) {
                Button {
                    access.refresh()
                    checked = true
                } label: {
                    Label(L("再確認"), systemImage: "arrow.clockwise")
                }
                Text(checked ? L("許可状況を確認しました。") : L("Wacoに戻ると自動で確認します。"))
                    .font(.system(size: 12)).foregroundStyle(ShotTheme.muted)
            }
        }
        .alert(L("システム設定から開いてください"), isPresented: Binding(
            get: { manualPane != nil },
            set: { if !$0 { manualPane = nil } }
        )) {
            Button(L("閉じる"), role: .cancel) {}
        } message: {
            Text(L("システム設定 → プライバシーとセキュリティ → %@", manualPane?.title ?? ""))
        }
    }
}

struct PrivacySteps: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            step(1, L("「設定を開く」を押すか、システム設定の「プライバシーとセキュリティ」へ。"))
            step(2, L("使う機能の一覧で「Waco」をオンにします。"))
            HStack(spacing: 10) {
                WacoIcon(side: 26)
                Text("Waco").fontWeight(.semibold)
                Spacer()
                Text(L("設定例")).font(.caption).foregroundStyle(ShotTheme.muted)
                Capsule().fill(ShotTheme.accent).frame(width: 33, height: 20)
                    .overlay(alignment: .trailing) { Circle().fill(.white).frame(width: 16).padding(2) }
            }
            .padding(.horizontal, 12).frame(height: 44).background(.white, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(ShotTheme.border))
            .accessibilityHidden(true)
            step(3, L("再起動を求められたら、Wacoを終了して開き直します。"))
            Divider()
            Text(L("一覧にWacoがないとき")).fontWeight(.semibold)
            Text(L("一覧の下の「＋」から、今使っているWacoを追加してください。"))
                .fixedSize(horizontal: false, vertical: true)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
            } label: {
                Label(L("使用中のWacoをFinderで表示"), systemImage: "folder")
            }.buttonStyle(.link)
        }
        .lineSpacing(2)
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Text(String(number)).font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(.white).frame(width: 21, height: 21)
                .background(ShotTheme.accent, in: Circle())
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
