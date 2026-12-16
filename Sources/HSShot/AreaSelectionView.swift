import AppKit

@MainActor
final class AreaSelectionView: NSView {
    private let snapshot: AreaSelectionSession.DisplaySnapshot
    private let backgroundImage: NSImage
    private let completion: (SelectedArea?) -> Void
    private var previousRegion: CaptureRegion?
    private var drag: AreaSelectionDrag?
    private var pointer: CGPoint?
    private var showLoupe = true
    private var tracking: NSTrackingArea?
    private var waitingForShiftRelease = NSEvent.modifierFlags.contains(.shift)
    private let blue = NSColor(calibratedRed: 46 / 255, green: 110 / 255, blue: 221 / 255, alpha: 1)
    private let ink = NSColor(calibratedRed: 38 / 255, green: 51 / 255, blue: 73 / 255, alpha: 1)
    var onDragStart: (() -> Void)?
    var isDragging: Bool { drag != nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(snapshot: AreaSelectionSession.DisplaySnapshot, previousRegion: CaptureRegion?,
         completion: @escaping (SelectedArea?) -> Void) {
        self.snapshot = snapshot
        self.backgroundImage = NSImage(cgImage: snapshot.image, size: snapshot.frame.size)
        self.completion = completion
        self.previousRegion = previousRegion.flatMap { $0.matches(snapshot) ? $0 : nil }
        super.init(frame: CGRect(origin: .zero, size: snapshot.frame.size))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L("範囲を選択。ドラッグして撮影。Shiftで正方形、スペースで移動、Lでルーペ切り替え、Escでキャンセル。"))
        if self.previousRegion != nil { setAccessibilityHelp(L("前回の範囲を矢印キーで1ピクセル、Shiftと矢印キーで10ピクセル移動。Returnで撮影")) }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved],
                                  owner: self, userInfo: nil)
        tracking = area
        addTrackingArea(area)
    }

    func clearPreviousSelection() {
        guard previousRegion != nil else { return }
        previousRegion = nil
        setAccessibilityHelp(nil)
        needsDisplay = true
    }

    func acceptPreviousSelection(at screenPoint: CGPoint, repeating: Bool) {
        guard !repeating, !isDragging, snapshot.frame.contains(screenPoint), let previousRegion,
              let result = snapshot.selection(pixelRect: previousRegion.pixelRect) else { return }
        completion(result)
    }

    func movePreviousSelection(key: UInt16, shift: Bool) {
        guard !isDragging, let region = previousRegion else { return }
        let step: CGFloat = shift ? 10 : 1
        var rect = region.pixelRect
        switch key {
        case 123: rect.origin.x = max(0, rect.minX - step)
        case 124: rect.origin.x = min(region.pixelSize.width - rect.width, rect.minX + step)
        case 125: rect.origin.y = min(region.pixelSize.height - rect.height, rect.minY + step)
        case 126: rect.origin.y = max(0, rect.minY - step)
        default: return
        }
        previousRegion = CaptureRegion(displayID: region.displayID, pointSize: region.pointSize,
                                       pixelSize: region.pixelSize, pixelRect: rect)
        needsDisplay = true
    }

    func toggleLoupe() {
        showLoupe.toggle()
        needsDisplay = true
    }

    func updatePointer(screenPoint: CGPoint) {
        guard let window else { return }
        hover(at: window.frame.contains(screenPoint) ? convert(window.convertPoint(fromScreen: screenPoint), from: nil) : nil)
    }

    private var hintAtBottom: Bool { (pointer?.y ?? bounds.height) < 100 }

    private func hover(at point: CGPoint?) {
        guard !isDragging else { return }
        let previous = hintAtBottom
        let switchedDisplay = (pointer == nil) != (point == nil)
        if let pointer, showLoupe { setNeedsDisplay(loupeFrame(at: pointer).insetBy(dx: -12, dy: -12)) }
        pointer = point
        if let pointer, showLoupe { setNeedsDisplay(loupeFrame(at: pointer).insetBy(dx: -12, dy: -12)) }
        if previous != hintAtBottom || (switchedDisplay && previousRegion != nil) { needsDisplay = true }
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { hover(at: nil) }
    override func mouseMoved(with event: NSEvent) { hover(at: convert(event.locationInWindow, from: nil)) }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        onDragStart?()
        let point = convert(event.locationInWindow, from: nil)
        drag = AreaSelectionDrag(start: point, pointSize: bounds.size, pixelSize: snapshot.pixelSize)
        updateDrag(event)
    }
    override func mouseDragged(with event: NSEvent) { updateDrag(event) }
    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        updateDrag(event)
        completion(drag?.pixelRect.flatMap { snapshot.selection(pixelRect: $0) })
    }

    private func updateDrag(_ event: NSEvent) {
        guard isDragging else { return }
        let point = convert(event.locationInWindow, from: nil)
        pointer = point
        drag?.update(to: point, square: squareEnabled(event.modifierFlags))
        needsDisplay = true
    }

    private func squareEnabled(_ flags: NSEvent.ModifierFlags) -> Bool {
        // The user may still be holding the shortcut ⌘⇧2 when the selector appears.
        if !flags.contains(.shift) { waitingForShiftRelease = false }
        if flags.contains([.command, .shift]) { waitingForShiftRelease = true }
        return flags.contains(.shift) && !waitingForShiftRelease
    }

    func updateModifiers(_ flags: NSEvent.ModifierFlags) {
        let square = squareEnabled(flags)
        guard isDragging else { return }
        drag?.square = square
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { completion(nil); return }
        if event.keyCode == 49, event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            if !event.isARepeat { drag?.setMoving(true); needsDisplay = true }
            return
        }
        super.keyDown(with: event)
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 { drag?.setMoving(false); needsDisplay = true }
        else { super.keyUp(with: event) }
    }

    override func draw(_ dirtyRect: NSRect) {
        backgroundImage.draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        let dim = NSBezierPath(rect: bounds)
        let previous = previousRegion?.pixelRect.applying(CGAffineTransform(
            scaleX: bounds.width / snapshot.pixelSize.width, y: bounds.height / snapshot.pixelSize.height))
        let selection = isDragging ? drag?.pointRect : previous
        if let selection {
            dim.appendRect(selection)
            dim.windingRule = .evenOdd
        }
        NSColor(calibratedWhite: 0, alpha: 0.16).setFill()
        dim.fill()
        if let selection {
            let border = NSBezierPath(rect: selection)
            NSColor.white.setStroke()
            border.lineWidth = 2
            border.stroke()
            blue.setStroke()
            border.lineWidth = 1.5
            if !isDragging { border.setLineDash([6, 4], count: 2, phase: 0) }
            border.stroke()
        }
        drawHint()
        if let pointer, showLoupe || drag?.pixelRect != nil { drawLoupe(at: pointer) }
    }

    private func drawHint() {
        let action = isDragging ? L("離して撮影") : L("ドラッグで撮影")
        let separator = "   ·   "
        let previous = previousRegion == nil ? "" : (pointer == nil ? L("この画面に移動して ↩") : L("↩ 再撮影   ·   矢印キーで移動")) + separator
        let shortcuts = previousRegion == nil ? L("Shift 正方形   ·   Space 移動   ·   L ルーペ   ·   Esc 中止") : L("L ルーペ   ·   Esc 中止")
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: ink
        ]
        let compact = action + separator + L("Esc 中止")
        let hints = [previous + action + separator + shortcuts, previous + compact, compact]
        let text = hints.first { ($0 as NSString).size(withAttributes: attributes).width + 46 <= bounds.width } ?? action
        let size = (text as NSString).size(withAttributes: attributes)
        let rect = CGRect(x: (bounds.width - size.width - 30) / 2, y: hintAtBottom ? bounds.height - 70 : 34,
                          width: size.width + 30, height: 36)
        whitePanel(rect)
        (text as NSString).draw(at: CGPoint(x: rect.minX + 15, y: rect.midY - size.height / 2), withAttributes: attributes)
    }

    private func whitePanel(_ rect: CGRect) {
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.18)
        shadow.shadowBlurRadius = 5
        shadow.shadowOffset = CGSize(width: 0, height: -1)
        shadow.set()
        NSColor.white.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12).fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    private func loupeFrame(at point: CGPoint) -> CGRect {
        AreaSelectionLoupe.frame(near: point, in: bounds, magnified: showLoupe)
    }

    private func drawLoupe(at point: CGPoint) {
        let frame = loupeFrame(at: point)
        whitePanel(frame)
        let size = snapshot.pixelSize
        let pixel = drag?.cornerPixel ?? CGPoint(
            x: min(size.width - 1, max(0, floor(point.x * size.width / bounds.width))),
            y: min(size.height - 1, max(0, floor(point.y * size.height / bounds.height))))
        if showLoupe { drawPixels(at: pixel, origin: CGPoint(x: frame.minX + 4, y: frame.minY + 4)) }
        let label: String
        if let rect = drag?.pixelRect {
            label = "\(Int(rect.width)) × \(Int(rect.height)) px"
        } else {
            label = "X \(Int(pixel.x))  Y \(Int(pixel.y))"
        }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold), .foregroundColor: ink
        ]
        let textSize = (label as NSString).size(withAttributes: attributes)
        let y = frame.maxY - (AreaSelectionLoupe.labelHeight + textSize.height) / 2
        (label as NSString).draw(at: CGPoint(x: frame.midX - textSize.width / 2, y: y), withAttributes: attributes)
    }

    private func drawPixels(at pixel: CGPoint, origin: CGPoint) {
        let sample = AreaSelectionLoupe.sample(at: pixel, imageSize: snapshot.pixelSize)
        guard let image = snapshot.image.cropping(to: sample.source), let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: origin.x, y: origin.y)
        let side = AreaSelectionLoupe.side, zoom = AreaSelectionLoupe.zoom
        let tile = CGRect(x: 0, y: 0, width: side, height: side)
        let clip = NSBezierPath(roundedRect: tile, xRadius: 8, yRadius: 8)
        clip.addClip()
        ink.withAlphaComponent(0.12).setFill()
        clip.fill()
        let target = sample.destination
        context.saveGState()
        context.interpolationQuality = .none
        context.translateBy(x: target.minX, y: target.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: target.size))
        context.restoreGState()
        let grid = NSBezierPath()
        for i in stride(from: zoom, to: side, by: zoom) {
            grid.move(to: CGPoint(x: i, y: 0))
            grid.line(to: CGPoint(x: i, y: side))
            grid.move(to: CGPoint(x: 0, y: i))
            grid.line(to: CGPoint(x: side, y: i))
        }
        ink.withAlphaComponent(0.25).setStroke()
        grid.lineWidth = 0.5
        grid.stroke()
        let focus = NSBezierPath(rect: CGRect(x: (side - zoom) / 2, y: (side - zoom) / 2, width: zoom, height: zoom))
        NSColor.white.setStroke()
        focus.lineWidth = 3
        focus.stroke()
        blue.setStroke()
        focus.lineWidth = 1.5
        focus.stroke()
    }
}
