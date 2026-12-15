import SwiftUI

struct PasteLengthFilter: Equatable {
    let minimum: Int
    let maximum: Int?

    init(minimum: Int = 0, maximum: Int? = nil) {
        self.minimum = minimum
        self.maximum = maximum
    }

    var isActive: Bool { minimum > 0 || maximum != nil }

    func includes(_ item: ClipItem) -> Bool {
        guard isActive else { return true }
        switch item.kind {
        case .image, .files: return false
        case .text, .url, .color:
            return item.textCount >= minimum && item.textCount <= (maximum ?? Int.max)
        }
    }

    var summary: String {
        guard isActive else { return L("文字数") }
        guard let maximum else { return L("%@字以上", String(minimum)) }
        if minimum == maximum { return LF("%@字", minimum) }
        return minimum == 0 ? L("%@字以下", String(maximum)) : L("%@〜%@字", String(minimum), String(maximum))
    }

    // Each history item is limited to 16 MiB, including manually saved edits.
    static let limit = 16 * 1024 * 1024

    init?(minimumText: String, maximumText: String) {
        func parse(_ text: String) -> Int? {
            let digits = text.trimmingCharacters(in: .whitespacesAndNewlines)
                .folding(options: .widthInsensitive, locale: nil)
            guard !digits.isEmpty, digits.allSatisfy(\.isNumber),
                  let value = Int(digits), (0...Self.limit).contains(value) else { return nil }
            return value
        }
        guard let lower = minimumText.isEmpty ? 0 : parse(minimumText),
              let upper = maximumText.isEmpty ? Self.limit : parse(maximumText),
              lower <= upper else { return nil }
        self.init(minimum: lower, maximum: maximumText.isEmpty ? nil : upper)
    }
}

struct PasteLengthButton: View {
    @Binding var filter: PasteLengthFilter
    @State private var showing = false

    var body: some View {
        Button { showing.toggle() } label: {
            HStack(spacing: 4) {
                Image(systemName: filter.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                ViewThatFits(in: .horizontal) {
                    Text(filter.summary).monospacedDigit().fixedSize()
                    Text(L("文字数"))
                }
            }.frame(width: 68)
                .foregroundStyle(filter.isActive ? ShotTheme.accent : ShotTheme.text)
        }
        .controlSize(.small)
        .accessibilityLabel(L("文字数で絞り込む"))
        .accessibilityValue(filter.isActive ? filter.summary : L("指定なし"))
        .help(filter.isActive ? L("文字数を変更・解除（%@）", filter.summary) : L("文字数で絞り込む"))
        .popover(isPresented: $showing) { PasteLengthControls(filter: $filter) }
    }
}

private struct PasteLengthControls: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var filter: PasteLengthFilter
    @State private var minimum: String
    @State private var maximum: String

    init(filter: Binding<PasteLengthFilter>) {
        _filter = filter
        _minimum = State(initialValue: filter.wrappedValue.minimum == 0 ? "" : String(filter.wrappedValue.minimum))
        _maximum = State(initialValue: filter.wrappedValue.maximum.map(String.init) ?? "")
    }

    var body: some View {
        let draft = PasteLengthFilter(minimumText: minimum, maximumText: maximum)
        VStack(alignment: .leading, spacing: 12) {
            Text(L("文字数で絞り込む")).font(.headline)
            row(L("最小"), text: $minimum, upper: false)
            row(L("最大"), text: $maximum, upper: true)
            if draft == nil {
                Text(L("0〜16,777,216の整数で、最小を最大以下にしてください。"))
                    .font(.caption).foregroundStyle(.red)
            } else {
                Text(L("テキスト・URL・色が対象です。空白や改行も数えます。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button(L("クリア")) {
                    filter = PasteLengthFilter()
                    dismiss()
                }
                Spacer()
                Button(L("完了")) { dismiss() }.disabled(draft == nil).keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 308).padding(16)
        .onChange(of: draft) { _, value in
            if let value { filter = value }
        }
    }

    private func row(_ label: String, text: Binding<String>, upper: Bool) -> some View {
        // A logarithmic scale keeps short strings easy to target. Numeric
        // fields allow an exact boundary anywhere in the full range.
        let end = log1p(Double(PasteLengthFilter.limit))
        let count = upper ? (filter.maximum ?? PasteLengthFilter.limit) : filter.minimum
        let position = Binding<Double>(get: { log1p(Double(count)) }, set: { value in
            let length = Int(expm1(value).rounded())
            if upper {
                maximum = length == PasteLengthFilter.limit ? "" : String(max(length, filter.minimum))
            } else {
                minimum = String(min(length, filter.maximum ?? PasteLengthFilter.limit))
            }
        })
        return HStack {
            Text(label)
            Slider(value: position, in: 0...end)
                .accessibilityLabel(L("%@文字数", label))
                .accessibilityValue(upper && filter.maximum == nil ? L("上限なし") : LF("%@文字", count))
            TextField(upper ? L("上限なし") : "0", text: text)
                .accessibilityLabel(L("%@文字数の入力", label))
                .monospacedDigit().multilineTextAlignment(.trailing).frame(width: 86)
            Text(L("字")).foregroundStyle(.secondary)
        }
    }
}
