public struct Rect: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var minX: Double { x }
    public var minY: Double { y }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
}

/// Maps the tablet onto a display, like a drawing tablet's active area. The area has the display's
/// shape, so strokes keep their proportions.
public struct AreaMapping: Equatable, Sendable {
    /// The mapped part of the tablet, in tablet pixels.
    public let area: Rect
    /// The display, in global screen points (top-left origin, as CoreGraphics events use).
    public let display: Rect

    /// Nil for an empty area or display, which has nothing to map.
    public init?(area: Rect, display: Rect) {
        guard area.width > 0, area.height > 0, display.width > 0, display.height > 0 else { return nil }
        self.area = area
        self.display = display
    }

    /// Screen points per tablet pixel.
    public var scale: Double { display.width / area.width }

    /// Where a tablet position lands on the display, without stopping at its edges: for the point
    /// between two fingers, which can be outside the mapped area while the fingers pan.
    public func unclampedScreen(_ p: Point) -> Point {
        Point(x: display.minX + (p.x - area.minX) * scale, y: display.minY + (p.y - area.minY) * scale)
    }

    /// Where a tablet position lands on the display. Positions outside the area stick to its
    /// edge, so the pen can still reach the display's edges and corners.
    public func screen(_ p: Point) -> Point {
        let x = (p.x - area.minX) * scale, y = (p.y - area.minY) * scale
        // Stay just inside the far edges: a point exactly on them belongs to the next display.
        return Point(x: display.minX + min(max(x, 0), display.width - 0.01),
                     y: display.minY + min(max(y, 0), display.height - 0.01))
    }
}
