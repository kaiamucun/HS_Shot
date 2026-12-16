import AppKit
import ScreenCaptureKit

enum AreaSelectionGeometry {
    /// Selection coordinates have their origin at the display's top left, like CGImage pixels.
    static func pixelRect(from start: CGPoint, to end: CGPoint, pointSize: CGSize, pixelSize: CGSize) -> CGRect? {
        let values = [start.x, start.y, end.x, end.y, pointSize.width, pointSize.height, pixelSize.width, pixelSize.height]
        guard values.allSatisfy(\.isFinite), pointSize.width > 0, pointSize.height > 0,
              pixelSize.width > 0, pixelSize.height > 0 else { return nil }
        let selection = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
            .intersection(CGRect(origin: .zero, size: pointSize))
        guard !selection.isNull, selection.width > 0, selection.height > 0 else { return nil }
        let scaleX = pixelSize.width / pointSize.width
        let scaleY = pixelSize.height / pointSize.height
        let left = floor(selection.minX * scaleX), top = floor(selection.minY * scaleY)
        let right = min(pixelSize.width, ceil(selection.maxX * scaleX))
        let bottom = min(pixelSize.height, ceil(selection.maxY * scaleY))
        guard right > left, bottom > top else { return nil }
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    static func crop(_ image: CGImage, from start: CGPoint, to end: CGPoint, pointSize: CGSize) -> CGImage? {
        guard let rect = pixelRect(from: start, to: end, pointSize: pointSize, pixelSize: CGSize(width: image.width, height: image.height)) else { return nil }
        return image.cropping(to: rect)
    }
}

struct CaptureRegion: Equatable {
    let displayID: CGDirectDisplayID
    let pointSize: CGSize
    let pixelSize: CGSize
    let pixelRect: CGRect

    func matches(_ snapshot: AreaSelectionSession.DisplaySnapshot) -> Bool {
        snapshot.displayID == displayID && snapshot.frame.size == pointSize &&
            snapshot.pixelSize == pixelSize && pixelRect.size.width > 0 && pixelRect.size.height > 0 &&
            CGRect(origin: .zero, size: pixelSize).contains(pixelRect) && pixelRect.integral == pixelRect
    }

    func crop(from snapshot: AreaSelectionSession.DisplaySnapshot) throws -> CGImage {
        guard matches(snapshot), let image = snapshot.image.cropping(to: pixelRect) else {
            throw CaptureError.failed(L("撮影を開始したディスプレイの大きさが変わりました。元の表示設定に戻してからもう一度撮影してください。"))
        }
        return image
    }
}

struct SelectedArea {
    let image: CGImage
    let region: CaptureRegion
}

/// Freeze displays before presenting our own selector. Each display keeps its native
/// pixel scale, and a selection belongs to the display on which the drag starts.
@MainActor
final class AreaSelectionSession {
    struct DisplaySnapshot {
        let displayID: CGDirectDisplayID
        let frame: CGRect
        let image: CGImage
        var pixelSize: CGSize { CGSize(width: image.width, height: image.height) }

        func selection(from start: CGPoint, to end: CGPoint) -> SelectedArea? {
            guard let rect = AreaSelectionGeometry.pixelRect(from: start, to: end, pointSize: frame.size, pixelSize: pixelSize) else { return nil }
            return selection(pixelRect: rect)
        }

        func selection(pixelRect rect: CGRect) -> SelectedArea? {
            let region = CaptureRegion(displayID: displayID, pointSize: frame.size, pixelSize: pixelSize, pixelRect: rect)
            guard let crop = try? region.crop(from: self) else { return nil }
            return SelectedArea(image: crop, region: region)
        }
    }

    private let snapshots: [DisplaySnapshot]
    private let previousRegion: CaptureRegion?
    private var panels: [AreaSelectionPanel] = []
    private var views: [AreaSelectionView] { panels.compactMap { $0.contentView as? AreaSelectionView } }
    private var continuation: CheckedContinuation<SelectedArea?, Never>?
    private var keyMonitor: Any?

    init(snapshots: [DisplaySnapshot], previousRegion: CaptureRegion? = nil) {
        self.snapshots = snapshots
        self.previousRegion = previousRegion
    }

    static func freezeDisplays(only target: CGDirectDisplayID? = nil) async throws -> [DisplaySnapshot] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        // An OCR result or another app window can reopen during a timed shot.
        let ownWindows = content.windows.filter { $0.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier }
        var snapshots: [DisplaySnapshot] = []
        for screen in NSScreen.screens {
            try Task.checkCancellation()
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  target == nil || target == number.uint32Value,
                  let display = content.displays.first(where: { $0.displayID == number.uint32Value }) else { continue }
            let filter = SCContentFilter(display: display, excludingWindows: ownWindows)
            let configuration = SCStreamConfiguration()
            configuration.width = Int((screen.frame.width * screen.backingScaleFactor).rounded())
            configuration.height = Int((screen.frame.height * screen.backingScaleFactor).rounded())
            configuration.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            snapshots.append(DisplaySnapshot(displayID: display.displayID, frame: screen.frame, image: image))
        }
        guard !snapshots.isEmpty else {
            throw CaptureError.failed(target == nil ? L("撮影できるディスプレイが見つかりませんでした。") : L("最初に選んだディスプレイが見つかりません。接続を確認してください。"))
        }
        return snapshots
    }

    func select() async -> SelectedArea? {
        guard !snapshots.isEmpty, !Task.isCancelled else { return nil }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
                    self?.handleKey(event) == true ? nil : event
                }
                for snapshot in snapshots {
                    let panel = AreaSelectionPanel(contentRect: snapshot.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                    panel.title = L("範囲を選択 — Waco")
                    panel.isReleasedWhenClosed = false
                    panel.level = .screenSaver
                    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
                    panel.hidesOnDeactivate = false
                    panel.isOpaque = true
                    panel.backgroundColor = .white
                    panel.hasShadow = false
                    panel.acceptsMouseMovedEvents = true
                    let view = AreaSelectionView(snapshot: snapshot, previousRegion: previousRegion) { [weak self] image in
                        self?.finish(image)
                    }
                    view.onDragStart = { [weak self] in self?.views.forEach { $0.clearPreviousSelection() } }
                    panel.contentView = view
                    panels.append(panel)
                }
                NSApp.activate(ignoringOtherApps: true)
                panels.forEach { $0.orderFrontRegardless() }
                let activePanel = panels.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? panels.first
                activePanel?.makeKey()
                activePanel?.makeFirstResponder(activePanel?.contentView)
                views.forEach { $0.updatePointer(screenPoint: NSEvent.mouseLocation) }
            }
        } onCancel: { [weak self] in
            Task { @MainActor in self?.finish(nil) }
        }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        if event.type == .flagsChanged {
            views.forEach { $0.updateModifiers(event.modifierFlags) }
            return false
        }
        if event.keyCode == 53 { finish(nil); return true }
        guard event.modifierFlags.intersection([.control, .option, .command]).isEmpty else { return false }
        switch event.keyCode {
        case 36, 76, 123...126: // Return, keypad Enter or arrows
            let point = NSEvent.mouseLocation
            guard !views.contains(where: { $0.isDragging }),
                  let panel = panels.first(where: { $0.isVisible && $0.frame.contains(point) }),
                  let view = panel.contentView as? AreaSelectionView else { return true }
            if event.keyCode == 36 || event.keyCode == 76 {
                view.acceptPreviousSelection(at: point, repeating: event.isARepeat)
            } else {
                view.movePreviousSelection(key: event.keyCode, shift: event.modifierFlags.contains(.shift))
            }
        case 37: // L on JIS and US keyboards
            if !event.isARepeat { views.forEach { $0.toggleLoupe() } }
        default: return false
        }
        return true
    }

    private func finish(_ image: SelectedArea?) {
        guard let continuation else { return }
        self.continuation = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor); self.keyMonitor = nil }
        panels.forEach { $0.orderOut(nil); $0.close() }
        panels.removeAll()
        continuation.resume(returning: image)
    }
}

private final class AreaSelectionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}
