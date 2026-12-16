import SwiftUI

struct QuickHistoryRow: View {
    let row: PasteEntry
    let index: Int
    let active: Bool
    let query: String
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            icon.frame(width: 30, height: 30)
                .background(active ? ShotTheme.panel : ShotTheme.background, in: RoundedRectangle(cornerRadius: 7))
                .foregroundStyle(active ? ShotTheme.accent : ShotTheme.muted)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.quickTitle(matching: query))
                    .font(.system(size: 13, weight: active ? .semibold : .regular))
                    .foregroundStyle(ShotTheme.text)
                HStack(spacing: 6) {
                    if row.pinned {
                        Image(systemName: "pin.fill").foregroundStyle(ShotTheme.accent)
                            .accessibilityLabel(L("ピン留め"))
                    }
                    Text(row.label)
                    Text(row.date, format: .dateTime.month(.defaultDigits).day().hour().minute())
                }.font(.system(size: 10.5)).foregroundStyle(ShotTheme.muted)
            }
            .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            if (0..<9).contains(index) {
                Text("⌘\(index + 1)").font(.system(size: 11, weight: .medium, design: .rounded))
                    .monospacedDigit().foregroundStyle(active ? ShotTheme.accent : ShotTheme.muted)
                    .frame(width: 31, height: 20)
                    .background(active ? ShotTheme.panel : ShotTheme.background, in: RoundedRectangle(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(ShotTheme.border))
            }
        }
        .padding(.horizontal, 10).frame(maxWidth: .infinity).frame(height: 46)
        .background(active ? ShotTheme.accentSoft : (hovering ? ShotTheme.background : .clear),
                    in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    @ViewBuilder private var icon: some View {
        if case .clip(let item) = row, item.kind == .image, let data = item.imageData {
            QuickHistoryThumbnail(data: data).id(item.id)
        } else if case .clip(let item) = row, item.kind == .color, let color = MediaColor(item.text) {
            Circle().fill(Color(nsColor: color.nsColor))
                .overlay(Circle().strokeBorder(ShotTheme.border)).padding(5)
        } else {
            Image(systemName: row.symbol).font(.system(size: 15))
        }
    }
}

private struct QuickHistoryThumbnail: View {
    let data: Data
    @State private var bitmap: CGImage?

    var body: some View {
        Group {
            if let bitmap {
                Image(decorative: bitmap, scale: 2).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 4))
            } else {
                Image(systemName: "photo")
            }
        }.task {
            let image = await Self.decode(data)
            if !Task.isCancelled { bitmap = image }
        }
    }

    private nonisolated static func decode(_ data: Data) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        return try? MediaImage(data).thumbnail(maximum: 60)
    }
}

extension PasteEntry {
    // Show the first hit even when it is well beyond the normal title's 96 characters.
    func quickTitle(matching query: String) -> AttributedString {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, case .clip = self else { return AttributedString(title) }
        let source = previewText(query: term, renderedText: { _ in nil })
        guard let hit = source.localizedStandardRange(of: term) else { return AttributedString(title) }
        let before = source[..<hit.lowerBound].suffix(8)
        let after = source[hit.upperBound...].prefix(72)
        func singleLine(_ part: Substring) -> String {
            String(part.map { $0.isWhitespace ? " " : $0 })
        }
        var result = AttributedString((before.startIndex == source.startIndex ? "" : "…") + singleLine(before))
        var match = AttributedString(singleLine(source[hit].prefix(96)))
        match.foregroundColor = ShotTheme.accent
        match.inlinePresentationIntent = .stronglyEmphasized
        result.append(match)
        result.append(AttributedString(singleLine(after)))
        return result
    }
}
