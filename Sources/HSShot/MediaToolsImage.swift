import Foundation
import ImageIO
import UniformTypeIdentifiers

enum MediaFormat: String, CaseIterable, Sendable {
    case png = "PNG", jpeg = "JPEG", webp = "WebP", avif = "AVIF"

    var fileSuffix: String { self == .jpeg ? "jpg" : rawValue.lowercased() }
    var type: UTType {
        switch self {
        case .png: .png
        case .jpeg: .jpeg
        case .webp: .webP
        case .avif: UTType("public.avif") ?? UTType(filenameExtension: "avif") ?? .image
        }
    }

    var native: Bool {
        (CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []).contains(type.identifier)
    }

    var toolName: String? {
        switch self {
        case .webp: "cwebp"
        case .avif: "avifenc"
        default: nil
        }
    }

    /// Only use an explicitly identified encoder. Do not search the working directory or PATH.
    var localEncoder: URL? {
        guard let toolName else { return nil }
        return ["/opt/homebrew/bin", "/usr/local/bin"]
            .map { URL(fileURLWithPath: $0).appendingPathComponent(toolName) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
}

enum MediaConversionError: LocalizedError {
    case invalidImage, invalidSize, unavailable(MediaFormat), failed(MediaFormat)
    var errorDescription: String? {
        switch self {
        case .invalidImage: L("画像を読み込めません。別の画像を選んでください。")
        case .invalidSize: L("幅と高さは各1〜32,768 px、合計5,000万画素まで指定できます。")
        case .unavailable(let format): L("%@ に変換するには %@ が必要です。", format.rawValue, format.toolName ?? L("対応するエンコーダー"))
        case .failed(let format): L("%@ に変換できませんでした。サイズや形式を変えてください。", format.rawValue)
        }
    }
}

struct MediaSize: Equatable, Sendable {
    var width: Int
    var height: Int
    var valid: Bool { (1...32768).contains(width) && (1...32768).contains(height) && width * height <= 50_000_000 }
    var display: String { "\(width) × \(height) px" }

    func scaled(width newWidth: Int) -> MediaSize {
        let w = min(max(1, newWidth), 32768)
        return MediaSize(width: w, height: max(1, Int((Double(height) * Double(w) / Double(width)).rounded())))
    }
    func scaled(height newHeight: Int) -> MediaSize {
        let h = min(max(1, newHeight), 32768)
        return MediaSize(width: max(1, Int((Double(width) * Double(h) / Double(height)).rounded())), height: h)
    }
}

struct MediaImage: Sendable {
    let data: Data
    let size: MediaSize

    init(_ data: Data) throws {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int else { throw MediaConversionError.invalidImage }
        let rotated = (5...8).contains(props[kCGImagePropertyOrientation] as? Int ?? 1)
        size = rotated ? MediaSize(width: height, height: width) : MediaSize(width: width, height: height)
        guard size.valid else { throw MediaConversionError.invalidSize }
        self.data = data
    }

    func converted(to format: MediaFormat, size output: MediaSize, quality: Int) throws -> MediaImage {
        guard output.valid else { throw MediaConversionError.invalidSize }
        guard format.native || format.localEncoder != nil else { throw MediaConversionError.unavailable(format) }
        let image = try rendered(size: output, whiteBackground: format == .jpeg)
        let quality = min(max(1, quality), 100)
        let bytes: Data
        if format.native {
            bytes = try Self.encode(image, format: format, quality: quality)
        } else {
            let png = try Self.encode(image, format: .png, quality: 100)
            bytes = try Self.encodeLocally(png, format: format, quality: quality)
        }
        // Refuse to label or save output with the wrong format or dimensions.
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              CGImageSourceGetType(source) as String? == format.type.identifier,
              let result = try? MediaImage(bytes), result.size == output else { throw MediaConversionError.failed(format) }
        return result
    }

    func thumbnail(maximum: Int) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let frame = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: min(maximum, max(size.width, size.height))
              ] as CFDictionary) else { throw MediaConversionError.invalidImage }
        return frame
    }

    /// Work from pixels only. Always generate a fresh raster, discarding embedded previews, EXIF and other metadata.
    private func rendered(size output: MediaSize, whiteBackground: Bool) throws -> CGImage {
        let frame = try thumbnail(maximum: max(size.width, size.height))
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: output.width, height: output.height,
                                      bitsPerComponent: 8, bytesPerRow: output.width * 4, space: srgb,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
              else { throw MediaConversionError.invalidImage }
        let bounds = CGRect(x: 0, y: 0, width: output.width, height: output.height)
        if whiteBackground {
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            context.fill(bounds)
        }
        context.interpolationQuality = .high
        context.draw(frame, in: bounds)
        guard let result = context.makeImage() else { throw MediaConversionError.invalidImage }
        return result
    }

    private static func encode(_ image: CGImage, format: MediaFormat, quality: Int) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, format.type.identifier as CFString, 1, nil)
        else { throw MediaConversionError.failed(format) }
        let options: [CFString: Any] = format == .png ? [:] : [kCGImageDestinationLossyCompressionQuality: Double(quality) / 100]
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw MediaConversionError.failed(format) }
        return data as Data
    }

    /// Invoked only by a user-initiated conversion when ImageIO lacks the format.
    static func encodeLocally(_ png: Data, format: MediaFormat, quality: Int) throws -> Data {
        guard let tool = format.localEncoder else { throw MediaConversionError.unavailable(format) }
        let task = Process()
        task.executableURL = tool
        task.standardError = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        task.standardInput = FileHandle.nullDevice
        func run() throws {
            try task.run()
            let timeout = DispatchWorkItem { if task.isRunning { task.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 120, execute: timeout)
            defer { timeout.cancel() }
            task.waitUntilExit()
            guard task.terminationStatus == 0 else { throw MediaConversionError.failed(format) }
        }
        if format == .webp {
            // Anonymous temporary descriptors avoid named plaintext copies, even on a crash.
            guard let input = tmpfile() else { throw MediaConversionError.failed(format) }
            defer { fclose(input) }
            guard let output = tmpfile() else { throw MediaConversionError.failed(format) }
            defer { fclose(output) }
            let source = FileHandle(fileDescriptor: fileno(input), closeOnDealloc: false)
            let destination = FileHandle(fileDescriptor: fileno(output), closeOnDealloc: false)
            try source.write(contentsOf: png)
            try source.seek(toOffset: 0)
            task.standardInput = source
            task.standardOutput = destination
            task.arguments = ["-quiet", "-q", String(quality), "-o", "-", "--", "-"]
            try run()
            try destination.seek(toOffset: 0)
            guard let result = try destination.readToEnd() else { throw MediaConversionError.failed(format) }
            return result
        }
        // Older versions of macOS without AVIF output can use avifenc, which requires named PNGs.
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("HSShot-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: directory) }
        let input = directory.appendingPathComponent("input.png")
        let output = directory.appendingPathComponent("output.avif")
        try png.write(to: input, options: .withoutOverwriting)
        task.arguments = ["-j", "2", "-q", String(quality), input.path, output.path]
        try run()
        return try Data(contentsOf: output)
    }
}
