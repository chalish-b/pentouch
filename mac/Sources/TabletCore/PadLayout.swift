import Foundation

/// What the tablet shows: the drawing area's outline and the buttons along its top edge. The Mac
/// works it out and sends it; the tablet only draws it.
public struct PadLayout: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        /// One of the user's buttons: does its action, if it has one.
        case button(PadBinding?)
        /// While adjusting the area.
        case done, reset
    }

    public struct Button: Equatable, Sendable {
        public var action: Action
        public var title: String
        /// Where it's drawn.
        public var frame: Rect
        /// Where a finger presses it: its whole share of the row, gaps included, so a touch can't
        /// fall between two buttons.
        public var target: Rect
        /// Shown but not pressable: the user's buttons while the area is adjusted.
        public var active = true
        public var pressed = false
    }

    /// Tablet pixels.
    public var area: Rect
    public var buttons: [Button]
    /// The area is being adjusted: the tablet shows it as something to drag.
    public var adjusting: Bool
    /// Shown in the middle of the area, if not empty.
    public var caption = ""
}

/// The tablet's surface, split into a row of buttons along the top edge and the rest, where the
/// drawing area goes. Sizes are physical, so buttons come out the same size on any tablet.
public struct PadGeometry: Equatable, Sendable {
    public let width: Double
    public let height: Double
    /// The display's width over its height: the drawing area keeps that shape.
    public let aspect: Double
    public let rowHeight: Double
    let buttonWidth: Double
    let gap: Double

    /// Nil for an empty tablet or display.
    public init?(tablet: TabletHello, display: Rect) {
        guard tablet.width > 0, tablet.height > 0, display.width > 0, display.height > 0 else { return nil }
        width = tablet.width
        height = tablet.height
        aspect = display.width / display.height
        // A tablet that doesn't know its density gets Android's baseline.
        let dpi = tablet.ydpi > 0 ? tablet.ydpi : 160
        func mm(_ v: Double) -> Double { v / 25.4 * dpi }
        // Big enough to hit without looking closely, small enough to leave the area its full width
        // on a 16:10 tablet with a 16:9 display.
        rowHeight = min(mm(10), height / 4)
        buttonWidth = mm(18)
        gap = mm(0.8)
    }

    /// Below the button row: where the drawing area can go.
    public var free: Rect { Rect(x: 0, y: rowHeight, width: width, height: height - rowHeight) }

    public var maxAreaWidth: Double { min(free.width, free.height * aspect) }
    public var minAreaWidth: Double { maxAreaWidth * 0.3 }

    /// The largest area that fits below the row, centred across and at the bottom.
    public var defaultArea: Rect {
        let w = maxAreaWidth, h = w / aspect
        return Rect(x: free.minX + (free.width - w) / 2, y: free.maxY - h, width: w, height: h)
    }

    public func area(for placement: AreaPlacement?) -> Rect {
        guard let placement else { return defaultArea }
        return clamped(x: placement.x * width, y: placement.y * height, width: placement.width * width)
    }

    public func placement(for area: Rect) -> AreaPlacement {
        AreaPlacement(x: area.minX / width, y: area.minY / height, width: area.width / width)
    }

    /// An area with the display's shape, at most as big as fits and at least a third of that,
    /// moved back inside the free part of the tablet if it strayed out.
    public func clamped(x: Double, y: Double, width w: Double) -> Rect {
        let w = min(max(w, minAreaWidth), maxAreaWidth), h = w / aspect
        return Rect(x: min(max(x, free.minX), free.maxX - w), y: min(max(y, free.minY), free.maxY - h), width: w, height: h)
    }

    /// The row along the top edge: the user's buttons from the top-right corner leftwards, and
    /// while the area is adjusted, `adjusting` in place of the saved area, the user's buttons
    /// dimmed where they always are, and Done and Reset from the top-left corner. Slots narrow so
    /// that all of them always fit, so the user's buttons never move.
    public func layout(_ settings: PadSettings, adjusting: Rect? = nil) -> PadLayout {
        let cell = min(buttonWidth + gap, (width - gap) / Double(settings.buttons.count + 2))
        func button(_ action: PadLayout.Action, _ title: String, x: Double, active: Bool = true) -> PadLayout.Button {
            let target = Rect(x: x, y: 0, width: cell, height: rowHeight)
            let frame = Rect(x: x + gap / 2, y: gap / 2, width: cell - gap, height: rowHeight - gap)
            return PadLayout.Button(action: action, title: title, frame: frame, target: target, active: active)
        }
        var buttons = settings.buttons.enumerated().map { i, b in
            button(.button(b.binding), b.title, x: width - Double(i + 1) * cell, active: adjusting == nil)
        }
        if adjusting != nil {
            buttons += [button(.done, "Done", x: 0), button(.reset, "Reset", x: cell)]
        }
        return PadLayout(area: adjusting ?? area(for: settings.area), buttons: buttons, adjusting: adjusting != nil,
                         caption: adjusting == nil ? "" : "Drag to move, pinch to resize")
    }
}

extension Rect {
    public func contains(_ p: Point) -> Bool { p.x >= minX && p.x < maxX && p.y >= minY && p.y < maxY }
}
