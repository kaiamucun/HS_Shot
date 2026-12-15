import SwiftUI

struct GuideSky: View {
    var celebrate = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        ZStack {
            LinearGradient(colors: [.init(red: 0.89, green: 0.96, blue: 1),
                                    .init(red: 0.64, green: 0.85, blue: 1),
                                    .init(red: 0.94, green: 0.98, blue: 1)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [.white.opacity(0.67), .clear], center: .bottomLeading,
                           startRadius: 0, endRadius: 360)
            if celebrate {
                TimelineView(.animation(minimumInterval: 1 / 24, paused: reduceMotion)) { tick in
                    let t = reduceMotion ? 0 : tick.date.timeIntervalSinceReferenceDate
                    Canvas { context, size in
                        let colors: [Color] = [.orange, .blue, .mint, .pink, .purple]
                        for index in 0..<34 {
                            let x = CGFloat((index * 37 + 6) % 100) * size.width / 100
                            let y = CGFloat((index * 61 + 12) % 100) * size.height / 100
                            guard x < size.width * 0.2 || x > size.width * 0.8 || y < 44 || y > size.height - 40 else { continue }
                            guard (x > 125 && x < size.width - 150) || y > 74 else { continue }
                            let phase = t * (0.7 + Double(index % 4) * 0.16) + Double(index)
                            let side = CGFloat(6 + index % 8)
                            let rect = CGRect(x: x + sin(phase) * 8, y: y + cos(phase) * 12, width: side, height: side)
                            context.fill(Path(ellipseIn: rect), with: .color(colors[index % 5].opacity(0.4)))
                        }
                    }
                }
            }
        }.accessibilityHidden(true)
    }
}

struct GuidePage<Preview: View, Instructions: View>: View {
    let section: String
    let icon: String
    let title: String
    @ViewBuilder let preview: () -> Preview
    @ViewBuilder let instructions: () -> Instructions

    var body: some View {
        HStack(spacing: 0) {
            preview()
                .padding(.horizontal, 24)
                .frame(width: 358, height: TutorialView.size.height - 60)
                .padding(.bottom, 60)
                .background(GuideSky())
            VStack(alignment: .leading, spacing: 0) {
                Label(section, systemImage: icon).font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(ShotTheme.accent)
                Text(title).font(.system(size: 23, weight: .bold)).tracking(-0.5)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 12).padding(.bottom, 16)
                instructions()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, 34).padding(.top, 42).padding(.bottom, 78)
        }
    }
}

struct GuideKeys: View {
    var modifiers: NSEvent.ModifierFlags = [.command, .shift]
    let key: String
    var held: NSEvent.ModifierFlags = []
    var pressed = false
    var taps = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let action: () -> Void

    private var keys: [(NSEvent.ModifierFlags, String, String)] {
        [(.control, "⌃", "control"), (.option, "⌥", "option"),
         (.shift, "⇧", "shift"), (.command, "⌘", "command")].filter { modifiers.contains($0.0) }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                ForEach(keys, id: \.1) { flag, symbol, name in
                    cap(symbol, name, held.contains(flag))
                }
                cap(key, "", pressed)
                    .keyframeAnimator(initialValue: 1.0, trigger: reduceMotion ? 0 : taps) { view, scale in
                        view.scaleEffect(scale)
                    } keyframes: { _ in
                        LinearKeyframe(0.87, duration: 0.08)
                        SpringKeyframe(1.0, duration: 0.24, spring: .bouncy)
                    }
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityLabel((keys.map(\.2) + [key]).joined(separator: " "))
    }

    private func cap(_ symbol: String, _ name: String, _ down: Bool) -> some View {
        let side: CGFloat = 57
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return VStack(spacing: 10) {
            Text(symbol).font(.system(size: 27, weight: .semibold, design: .rounded))
                .frame(width: side, height: side)
                .foregroundStyle(down ? .white : ShotTheme.text)
                .background(down ? ShotTheme.accent : Color.white, in: shape)
                .background(shape.fill(ShotTheme.text.opacity(0.17)).offset(y: down ? 1 : 4))
                .shadow(color: ShotTheme.text.opacity(0.09), radius: 4, y: 3)
                .scaleEffect(down ? 0.94 : 1)
                .offset(y: down ? 4 : 0)
                .animation(reduceMotion ? nil : .spring(duration: 0.2, bounce: 0.22), value: down)
            Text(name).font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(ShotTheme.text.opacity(0.76)).frame(height: 13)
        }
    }
}

struct GuideSteps: View {
    let labels: [String]
    let current: Int
    @Namespace private var highlight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        VStack(spacing: 4) {
            ForEach(labels.indices, id: \.self) { i in
                let active = current == i
                let done = current > i
                HStack(spacing: 12) {
                    ZStack {
                        Circle().fill(done ? Color.teal : active ? ShotTheme.accent : ShotTheme.sidebar)
                        if done { Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).transition(.scale) }
                        else { Text(String(i + 1)).font(.system(size: 14, weight: .bold, design: .rounded)) }
                    }
                    .foregroundStyle(done || active ? Color.white : ShotTheme.muted).frame(width: 25, height: 25)
                    Text(labels[i]).font(.system(size: 15, weight: active ? .bold : .medium))
                        .foregroundStyle(active ? ShotTheme.text : ShotTheme.muted)
                    Spacer()
                }
                .padding(.horizontal, 12).frame(height: 44)
                .background {
                    if active {
                        RoundedRectangle(cornerRadius: 12).fill(ShotTheme.accentSoft)
                            .matchedGeometryEffect(id: "next", in: highlight)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(done ? L("%@、%@、完了", String(i + 1), labels[i])
                                     : L("%@、%@", String(i + 1), labels[i]))
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }.padding(.horizontal, -10)
            .animation(reduceMotion ? nil : .spring(duration: 0.34, bounce: 0.18), value: current)
    }
}

extension View {
    func guideDescription() -> some View {
        font(.system(size: 15, weight: .medium)).lineSpacing(5)
            .foregroundStyle(ShotTheme.muted).fixedSize(horizontal: false, vertical: true)
    }

    func sampleWindow() -> some View {
        background(.white.opacity(0.96), in: RoundedRectangle(cornerRadius: 16))
            .shadow(color: ShotTheme.text.opacity(0.15), radius: 14, y: 10)
    }
}

struct GuideWindowBar: View {
    let title: String
    var body: some View {
        Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(ShotTheme.muted)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .leading) {
                HStack(spacing: 5) {
                    ForEach([Color.red, .orange, .green], id: \.self) { color in
                        Circle().fill(color.opacity(0.78)).frame(width: 9, height: 9)
                    }
                }
            }.padding(.horizontal, 14).frame(height: 32)
    }
}
