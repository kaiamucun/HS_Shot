import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct MediaToolsView: View {
    let imageData: Data?
    let colorText: String
    let onCopy: (ClipItem) -> Void
    let onEditImage: (Data) -> Void

    @State private var showColor = false

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Label(showColor || imageData == nil ? L("カラー変換") : L("リサイズと変換"),
                      systemImage: showColor || imageData == nil ? "paintpalette" : "photo")
                    .font(.headline)
                Spacer()
                if imageData != nil {
                    Button(showColor ? L("画像に戻る") : L("カラー変換")) { showColor.toggle() }
                }
            }
            if let imageData, !showColor {
                MediaImageControls(data: imageData, onCopy: onCopy, onEditImage: onEditImage)
                    .id(imageData)
            } else {
                MediaColorControls(initial: colorText, onCopy: onCopy)
                    .id(colorText)
            }
        }
        .onChange(of: imageData) { _, _ in showColor = false }
        .padding(16)
        .foregroundStyle(ShotTheme.text)
        .tint(ShotTheme.accent)
    }
}

private struct MediaColorControls: View {
    let onCopy: (ClipItem) -> Void
    @State private var text: String

    init(initial: String, onCopy: @escaping (ClipItem) -> Void) {
        _text = State(initialValue: initial.isEmpty ? "#2E6EDD" : initial)
        self.onCopy = onCopy
    }

    private var color: MediaColor? { MediaColor(text) }

    var body: some View {
        HStack(spacing: 24) {
            VStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 10)
                    .fill(color.map { Color(nsColor: $0.nsColor) } ?? ShotTheme.canvas)
                    .overlay { RoundedRectangle(cornerRadius: 10).stroke(ShotTheme.border) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                HStack {
                    ColorPicker(L("調整"), selection: Binding(
                        get: { color.map { Color(nsColor: $0.nsColor) } ?? ShotTheme.accent },
                        set: { if let value = MediaColor(NSColor($0)) { text = value.hex } }
                    ))
                    Spacer()
                    Button { sampleScreenColor { text = $0 } } label: {
                        Label(L("画面から選ぶ"), systemImage: "eyedropper")
                    }
                }
            }
            .frame(width: 234)
            VStack(alignment: .leading, spacing: 12) {
                Text(L("カラーコード")).fontWeight(.medium)
                TextField(L("例  #2E6EDD"), text: $text)
                    .font(.system(.body, design: .monospaced)).textFieldStyle(.roundedBorder)
                Text(L("HEX・RGB・HSL・OKLCH・OKLab を sRGB に変換"))
                    .font(.caption).foregroundStyle(ShotTheme.muted)
                Divider()
                if let color {
                    row("HEX", color.hex)
                    row("RGB", color.rgb)
                    row("HSL", color.hsl)
                    row("OKLCH", color.oklch)
                } else {
                    Text(L("カラーコードを確認してください。")).foregroundStyle(.red)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func row(_ name: String, _ value: String) -> some View {
        HStack {
            Text(name).font(.caption).foregroundStyle(ShotTheme.muted).frame(width: 46, alignment: .leading)
            Text(value).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
            Spacer(minLength: 0)
            Button { onCopy(ClipItem(kind: .color, text: value)) } label: {
                Image(systemName: "doc.on.doc").accessibilityLabel(L("%@をコピー", name))
            }
            .help(L("%@をコピー", name))
        }
    }
}

private struct MediaImageControls: View {
    let data: Data
    let onCopy: (ClipItem) -> Void
    let onEditImage: (Data) -> Void

    @State private var original: MediaImage?
    @State private var result: MediaImage?
    @State private var width = ""
    @State private var height = ""
    @State private var locked = true
    @State private var quality = 82.0
    @State private var format = MediaFormat.png
    @State private var operation: UUID?
    @State private var message: Error?

    private var working: Bool { operation != nil }
    private var size: MediaSize { MediaSize(width: Int(width) ?? 0, height: Int(height) ?? 0) }
    private var canEncode: Bool { format.native || format.localEncoder != nil }

    var body: some View {
        HStack(spacing: 22) {
            if let original {
                preview(original)
                VStack(alignment: .leading, spacing: 12) {
                    dimensions(original.size)
                    Picker(L("形式"), selection: $format) {
                        ForEach(MediaFormat.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    HStack {
                        Text(L("画質"))
                        Slider(value: $quality, in: 1...100, step: 1)
                        Text(format == .png ? L("可逆") : "\(Int(quality))").monospacedDigit().frame(minWidth: 32)
                    }
                    .disabled(format == .png)
                    Text(hint)
                        .font(.caption).foregroundStyle(ShotTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    if let message {
                        Text(message.localizedDescription).font(.caption).foregroundStyle(.red).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    actions(original)
                }
                .frame(width: 345)
                .disabled(working)
                .onChange(of: format) { _, _ in invalidate() }
                .onChange(of: quality) { _, _ in invalidate() }
                .onChange(of: size) { _, _ in invalidate() }
            } else if let message {
                Text(message.localizedDescription).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            guard original == nil else { return }
            do {
                let image = try MediaImage(data)
                original = image
                reset(image.size)
            } catch { message = error }
        }
        // A slow conversion must never copy data or open the editor after the user leaves this item.
        .onDisappear { operation = nil }
    }

    private var hint: String {
        if !size.valid { return MediaConversionError.invalidSize.localizedDescription }
        if !canEncode { return MediaConversionError.unavailable(format).localizedDescription }
        if !format.native, let tool = format.toolName { return L("「変換」でこのMacの %@ を使用します。アニメーションは先頭の1枚のみです。", tool) }
        return format == .jpeg ? L("透明部分は白になります。先頭の1枚を使用します。") : L("アニメーションは先頭の1枚のみです。")
    }

    private func preview(_ original: MediaImage) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(ShotTheme.canvas)
                MediaThumbnail(image: result ?? original)
                    .accessibilityLabel(result == nil ? L("変換前") : L("変換後"))
                if working { ProgressView().padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10)) }
            }
            Text(L("元画像　%@　%@", original.size.display, bytes(original)))
                .font(.caption).foregroundStyle(ShotTheme.muted)
            if let result {
                Text("\(format.rawValue)　\(result.size.display)　\(bytes(result))")
                    .font(.callout.weight(.semibold)).foregroundStyle(ShotTheme.accent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func bytes(_ image: MediaImage) -> String {
        Int64(image.data.count).formatted(.byteCount(style: .file).locale(AppLanguage.shared.locale))
    }

    private func dimensions(_ source: MediaSize) -> some View {
        VStack(spacing: 8) {
            HStack {
                Text(L("幅"))
                TextField(L("幅"), text: Binding(get: { width }, set: {
                    width = $0
                    if locked, let w = Int(width), (1...32768).contains(w) { height = String(source.scaled(width: w).height) }
                }))
                Button {
                    locked.toggle()
                    if locked, size.valid { reset(source.scaled(width: size.width)) }
                } label: {
                    Image(systemName: locked ? "lock.fill" : "lock.open")
                        .accessibilityLabel(locked ? L("縦横比を解除") : L("縦横比を固定"))
                }
                .help(L("縦横比の固定"))
                Text(L("高さ"))
                TextField(L("高さ"), text: Binding(get: { height }, set: {
                    height = $0
                    if locked, let h = Int(height), (1...32768).contains(h) { width = String(source.scaled(height: h).width) }
                }))
                Text("px")
            }
            HStack {
                ForEach([25, 50, 75, 100, 150, 200], id: \.self) { percent in
                    Button("\(percent)%") {
                        reset(MediaSize(width: max(1, source.width * percent / 100),
                                        height: max(1, source.height * percent / 100)))
                    }
                }
            }
            .controlSize(.small)
        }
    }

    private func reset(_ newSize: MediaSize) {
        width = String(newSize.width)
        height = String(newSize.height)
    }

    private func invalidate() { result = nil; message = nil }

    private func actions(_ original: MediaImage) -> some View {
        HStack {
            if let result {
                Button(L("PNGをコピー")) { deliver(result, edit: false) }
                Button(L("編集")) { deliver(result, edit: true) }
                Spacer()
                Button(L("書き出す…")) { save(result) }.buttonStyle(.borderedProminent)
            } else {
                Button(L("元のサイズ")) { reset(original.size) }
                Spacer()
                Button(L("変換")) { convert(original) }
                    .disabled(!size.valid || !canEncode)
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private func convert(_ image: MediaImage) {
        let output = size, format = format, quality = Int(quality)
        process({ try image.converted(to: format, size: output, quality: quality) }) { result = $0 }
    }

    private func deliver(_ image: MediaImage, edit: Bool) {
        let png = format == .png
        process({ png ? image : try image.converted(to: .png, size: image.size, quality: 100) }) { converted in
            if edit { onEditImage(converted.data) }
            else { onCopy(ClipItem(kind: .image, imageData: converted.data)) }
        }
    }

    private func process(_ work: @escaping @Sendable () throws -> MediaImage, completion: @escaping (MediaImage) -> Void) {
        message = nil
        let id = UUID()
        operation = id
        Task { @MainActor in
            let output = await Task.detached(priority: .userInitiated, operation: work).result
            guard operation == id else { return }
            operation = nil
            do { completion(try output.get()) }
            catch { message = error }
        }
    }

    private func save(_ image: MediaImage) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.type]
        panel.nameFieldStringValue = "Waco.\(format.fileSuffix)"
        guard panel.runModal() == .OK, let target = panel.url else { return }
        do { try image.data.write(to: target, options: .atomic) }
        catch { message = error }
    }
}

private struct MediaThumbnail: View {
    let image: MediaImage
    @State private var bitmap: CGImage?

    var body: some View {
        ZStack {
            if let bitmap {
                Image(decorative: bitmap, scale: 1).resizable().scaledToFit().padding(8)
            } else {
                Color.clear
            }
        }
        .task(id: image.data) {
            bitmap = nil
            let preview = await Task.detached { [image] in try? image.thumbnail(maximum: 1024) }.value
            if !Task.isCancelled { bitmap = preview }
        }
    }
}
