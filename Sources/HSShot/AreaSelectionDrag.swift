import CoreGraphics

/// The selection lives in the original image's pixel coordinates. AppKit mouse
/// positions are in points, with y increasing downwards in the selector.
struct AreaSelectionDrag {
    private let pixelSize: CGSize
    private let scale: CGSize
    private var anchor: CGPoint
    private var pointer: CGPoint
    private var offset = CGVector.zero
    private var move: (pointer: CGPoint, rect: CGRect)?
    var square = false

    init(start: CGPoint, pointSize: CGSize, pixelSize: CGSize) {
        self.pixelSize = pixelSize
        scale = CGSize(width: pixelSize.width / pointSize.width, height: pixelSize.height / pointSize.height)
        anchor = CGPoint(x: start.x * scale.width, y: start.y * scale.height)
        pointer = anchor
    }

    mutating func update(to point: CGPoint, square: Bool) {
        pointer = CGPoint(x: point.x * scale.width, y: point.y * scale.height)
        self.square = square
    }

    private var tip: CGPoint { CGPoint(x: pointer.x + offset.dx, y: pointer.y + offset.dy) }

    var isMoving: Bool { move != nil }

    // Remember which corner is being dragged while the whole rectangle moves.
    private var left: Bool {
        let x = (move?.pointer ?? pointer).x + offset.dx
        return x < anchor.x || (x == anchor.x && anchor.x == pixelSize.width)
    }

    private var up: Bool {
        let y = (move?.pointer ?? pointer).y + offset.dy
        return y < anchor.y || (y == anchor.y && anchor.y == pixelSize.height)
    }

    mutating func setMoving(_ moving: Bool) {
        guard moving != isMoving, let rect = pixelRect else { return }
        if moving {
            move = (pointer, rect)
        } else {
            // Reattach the resizing corner without a jump, even after hitting a screen edge.
            let nextAnchor = CGPoint(x: left ? rect.maxX : rect.minX, y: up ? rect.maxY : rect.minY)
            offset = CGVector(dx: (left ? rect.minX : rect.maxX) - pointer.x, dy: (up ? rect.minY : rect.maxY) - pointer.y)
            anchor = nextAnchor
            move = nil
        }
    }

    var pixelRect: CGRect? {
        if let move {
            let dx = min(pixelSize.width - move.rect.maxX, max(-move.rect.minX, (pointer.x - move.pointer.x).rounded()))
            let dy = min(pixelSize.height - move.rect.maxY, max(-move.rect.minY, (pointer.y - move.pointer.y).rounded()))
            return move.rect.offsetBy(dx: dx, dy: dy)
        }
        guard square else {
            return AreaSelectionGeometry.pixelRect(from: anchor, to: tip, pointSize: pixelSize, pixelSize: pixelSize)
        }
        guard anchor != tip else { return nil }
        let x = left ? ceil(anchor.x) : floor(anchor.x)
        let y = up ? ceil(anchor.y) : floor(anchor.y)
        let length = min(ceil(max(abs(tip.x - x), abs(tip.y - y))),
                         left ? x : pixelSize.width - x, up ? y : pixelSize.height - y)
        guard length > 0 else { return nil }
        return CGRect(x: left ? x - length : x, y: up ? y - length : y, width: length, height: length)
    }

    var pointRect: CGRect? {
        pixelRect?.applying(CGAffineTransform(scaleX: 1 / scale.width, y: 1 / scale.height))
    }

    /// Magnify the last included pixel, even when Shift or a display edge
    /// separates the actual corner of the selection from the mouse pointer.
    var cornerPixel: CGPoint? {
        guard let rect = pixelRect else { return nil }
        return CGPoint(x: left ? rect.minX : rect.maxX - 1, y: up ? rect.minY : rect.maxY - 1)
    }
}

enum AreaSelectionLoupe {
    static let radius: CGFloat = 7
    static let zoom: CGFloat = 8
    static let side = (radius * 2 + 1) * zoom
    static let width = side + 8
    static let labelHeight: CGFloat = 28

    /// Preserve a centered reticle by leaving the off-screen portion blank.
    static func sample(at pixel: CGPoint, imageSize: CGSize) -> (source: CGRect, destination: CGRect) {
        let box = CGRect(x: pixel.x - radius, y: pixel.y - radius, width: radius * 2 + 1, height: radius * 2 + 1)
        let source = box.intersection(CGRect(origin: .zero, size: imageSize))
        let destination = source.offsetBy(dx: -box.minX, dy: -box.minY)
            .applying(CGAffineTransform(scaleX: zoom, y: zoom))
        return (source, destination)
    }

    static func frame(near pointer: CGPoint, in bounds: CGRect, magnified: Bool) -> CGRect {
        let height = labelHeight + (magnified ? side + 4 : 0)
        let gap: CGFloat = 22
        let inset: CGFloat = 8
        let x = pointer.x + gap + width <= bounds.maxX - inset ? pointer.x + gap : pointer.x - gap - width
        let y = pointer.y + gap + height <= bounds.maxY - inset ? pointer.y + gap : pointer.y - gap - height
        return CGRect(x: min(bounds.maxX - width - inset, max(bounds.minX + inset, x.rounded())),
                      y: min(bounds.maxY - height - inset, max(bounds.minY + inset, y.rounded())),
                      width: width, height: height)
    }
}
