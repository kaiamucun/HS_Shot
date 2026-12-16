import AppKit
import CoreGraphics
import ImageIO

enum CaptureMode: String, CaseIterable {
    case area, window, fullScreen

    func backend(for purpose: CapturePurpose) -> CaptureBackend {
        switch self {
        case .area: return .areaSelection
        case .window:
            // Interactive screencapture sends raw pixels to the clipboard on Control-click.
            return purpose == .sharing ? .sharingWindow : .systemCommand(["-i", "-w"])
        case .fullScreen: return .systemCommand(["-m"])
        }
    }
}

enum CaptureBackend: Equatable {
    case areaSelection, sharingWindow, systemCommand([String])
}

/// A suggested rectangle still needs confirmation. A fixed target must never
/// fall back to a different display, a freshly selected area or a full screen.
enum AreaTarget: Equatable {
    case select(previous: CaptureRegion?)
    case fixed(CaptureRegion)
}

@MainActor
protocol ScreenshotCapturing {
    func captureFile(_ mode: CaptureMode, delay: Double, target: AreaTarget,
                     purpose: CapturePurpose) async throws -> CaptureService.CapturedFile?
}

enum CaptureError: LocalizedError {
    case invalidDelay
    case alreadyCapturing
    case permissionDenied
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .invalidDelay:
            return L("撮影までの待ち時間は0〜3,600秒で指定してください。")
        case .alreadyCapturing:
            return L("別の撮影が進行中です。選択を完了するか、Escキーでキャンセルしてください。")
        case .permissionDenied:
            return L("画面収録の許可が必要です。「画面収録とシステムオーディオ録音」でWacoをオンにします。音声のみの許可では撮影できません。一覧にない場合は「＋」で追加し、求められたらWacoを開き直してください。")
        case .failed(let detail):
            return L("スクリーンショットを保存できませんでした。%@", detail)
        }
    }
}

/// Capture owns the selectors used by shared screenshots so the OS cannot redirect them to the clipboard.
/// The caller is responsible for hiding its own windows before starting capture.
@MainActor
final class CaptureService: ScreenshotCapturing {
    private var isCapturing = false

    struct CapturedFile {
        let url: URL
        let region: CaptureRegion?
    }

    func capture(_ mode: CaptureMode, delay: Double = 0, purpose: CapturePurpose = .standard) async throws -> URL? {
        try await captureFile(mode, delay: delay, purpose: purpose)?.url
    }

    func captureFile(_ mode: CaptureMode, delay: Double = 0, target: AreaTarget = .select(previous: nil),
                     purpose: CapturePurpose = .standard) async throws -> CapturedFile? {
        guard !isCapturing else { throw CaptureError.alreadyCapturing }
        guard !Task.isCancelled else { return nil }
        isCapturing = true
        defer { isCapturing = false }

        do {
            try await CaptureCountdown.wait(seconds: delay)
            // Let the window server remove the workspace and any timer before freezing.
            try await Task.sleep(for: .milliseconds(280))
        } catch is CancellationError {
            return nil
        }
        guard !Task.isCancelled else { return nil }
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            throw CaptureError.permissionDenied
        }

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("HSShot-Captures", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("capture-\(UUID().uuidString).png")
        let arguments: [String]
        do {
            switch mode.backend(for: purpose) {
            case .areaSelection:
                let selection: SelectedArea
                switch target {
                case .fixed(let region):
                    let snapshots = try await AreaSelectionSession.freezeDisplays(only: region.displayID)
                    guard !Task.isCancelled, let snapshot = snapshots.first else { return nil }
                    selection = SelectedArea(image: try region.crop(from: snapshot), region: region)
                case .select(let previous):
                    let snapshots = try await AreaSelectionSession.freezeDisplays()
                    let selector = AreaSelectionSession(snapshots: snapshots, previousRegion: previous)
                    guard let selected = await selector.select(), !Task.isCancelled else { return nil }
                    selection = selected
                }
                try writePNG(selection.image, to: url)
                return CapturedFile(url: url, region: selection.region)
            case .sharingWindow:
                guard let image = try await SharingWindowCapture.selectAndCapture(), !Task.isCancelled else { return nil }
                try writePNG(image, to: url)
                return CapturedFile(url: url, region: nil)
            case .systemCommand(let options):
                arguments = ["-x", "-t", "png"] + options + [url.path]
            }
        } catch {
            try? FileManager.default.removeItem(at: url)
            if Task.isCancelled || error is CancellationError { return nil }
            if !CGPreflightScreenCaptureAccess() { throw CaptureError.permissionDenied }
            if let captureError = error as? CaptureError { throw captureError }
            throw CaptureError.failed(error.localizedDescription)
        }

        let process = CaptureProcess(arguments: arguments)
        let result: CaptureProcess.Result
        do {
            result = try await withTaskCancellationHandler {
                try await process.run()
            } onCancel: {
                process.cancel()
            }
        } catch {
            try? FileManager.default.removeItem(at: url)
            if Task.isCancelled { return nil }
            throw CaptureError.failed(error.localizedDescription)
        }

        guard !Task.isCancelled else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        if result.status == 0, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           CGImageSourceCreateImageAtIndex(source, 0, nil) != nil {
            return CapturedFile(url: url, region: nil)
        }
        try? FileManager.default.removeItem(at: url)
        if !CGPreflightScreenCaptureAccess() { throw CaptureError.permissionDenied }
        let detail = result.error.trimmingCharacters(in: .whitespacesAndNewlines)
        // Esc and a zero-area selection exit without an image. Do not create history entries.
        if mode != .fullScreen, result.status == 1,
           detail.isEmpty || detail.localizedCaseInsensitiveContains("cancel") {
            return nil
        }
        throw CaptureError.failed(detail.isEmpty ? L("撮影をやり直してください。") : String(detail.prefix(300)))
    }

    private func writePNG(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
            throw CaptureError.failed(L("画像ファイルを作成できませんでした。"))
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw CaptureError.failed(L("画像ファイルへの書き込みに失敗しました。"))
        }
    }
}

/// Process and cancellation state are protected because a Task cancellation handler may
/// run on a different executor while the native selection interface is active.
private final class CaptureProcess: @unchecked Sendable {
    struct Result { let status: Int32; let error: String }
    private let process = Process()
    private let lock = NSLock()
    private var cancelled = false

    init(arguments: [String]) {
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
    }

    func run() async throws -> Result {
        try await withCheckedThrowingContinuation { continuation in
            let errors = Pipe()
            process.standardError = errors
            process.terminationHandler = { process in
                let data = errors.fileHandleForReading.readDataToEndOfFile()
                continuation.resume(returning: Result(status: process.terminationStatus, error: String(data: data, encoding: .utf8) ?? ""))
            }
            lock.lock()
            defer { lock.unlock() }
            if cancelled {
                continuation.resume(returning: Result(status: 1, error: ""))
                return
            }
            do { try process.run() }
            catch { continuation.resume(throwing: error) }
        }
    }

    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        cancelled = true
        if process.isRunning { process.terminate() }
    }
}
