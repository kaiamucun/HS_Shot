import CoreGraphics

enum QuickAccessGeometry {
    static let capacity = 4
    private static let size = CGSize(width: 210, height: 150)

    static func panelSize(for _: CGSize) -> CGSize {
        size
    }

    /// Fill from the bottom left, going up before starting another column.
    /// A dragged preview can straddle two slots, so use its actual edges.
    static func nextOrigin(in visible: CGRect, occupied: [CGPoint]) -> CGPoint {
        let panels = occupied.map { CGRect(origin: $0, size: size) }.filter(visible.intersects)
        func availableOrigin(margin: CGFloat, gap: CGFloat) -> CGPoint? {
            let bounds = visible.insetBy(dx: margin, dy: margin)
            let blocked = panels.map { $0.insetBy(dx: -gap, dy: -gap) }
            let columns = [bounds.minX] + blocked.map(\.maxX).sorted()
            let rows = [bounds.minY] + blocked.map(\.maxY).sorted()
            for x in columns {
                for y in rows {
                    let frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
                    if bounds.contains(frame), !blocked.contains(where: frame.intersects) {
                        return frame.origin
                    }
                }
            }
            return nil
        }
        return availableOrigin(margin: 20, gap: 12)
            ?? availableOrigin(margin: 0, gap: 0)
            ?? visible.origin
    }
}
