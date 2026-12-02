import Foundation

/// A mouse event for the Mac to post, as a drawing tablet driver sends them.
public struct PointerEvent: Equatable, Sendable {
    public typealias Button = PadAction.MouseButton

    public enum Kind: Equatable, Sendable {
        case enterProximity, leaveProximity
        /// Moving with no button down.
        case move
        /// Moving with this button down.
        case drag(Button)
        case down(Button), up(Button)
    }

    public var kind: Kind
    /// Global screen points. Nil is wherever the cursor is: the pen isn't in range to say.
    public var location: Point?
    /// On a press, its release and the drags between: 1 for a click, 2 for the second click of a
    /// double click, and so on. 0 otherwise.
    public var clicks: Int
    /// The buttons down after this event.
    public var buttons: Set<Button>
    /// What the pen reads: the event goes out as the pen's, with pressure and tilt. Nil goes out as
    /// a plain mouse's.
    public var pen: Pen?
    /// The modifier keys down, which it carries as a mouse's events do (`Keyboard.modifiers`).
    public var modifiers: Shortcut.Modifiers = []

    public struct Pen: Equatable, Sendable {
        public var pressure: Double
        public var tiltX: Double
        public var tiltY: Double
        public var eraser: Bool
    }
}

/// The mouse buttons, and the pointer events that follow from them and the pen. Every input that
/// presses a mouse button presses it here (the tip, the side button, the tablet's buttons and
/// finger taps), so each button's state, and its click count, is kept in one place.
///
/// A button works like a real one: it's down while any input holds it, going down when the first
/// presses it and coming up when the last lets go. A second input pressing a button that's already
/// down changes nothing, and neither does it letting go while another still holds it.
///
/// A press goes out as the pen's if the pen was in range when it went down, and as a plain mouse's
/// if not, and it stays that way until it's let go of, whether the pen comes or goes meanwhile: apps
/// follow the pen's buttons and the mouse's separately, so a press that changed kind mid-way would
/// never end for them.
public struct Pointer {
    /// Presses of a button count as a double click when the next lands within this long after the
    /// last and within `clickRadius` tablet pixels of it. A pen never lands twice on the same spot
    /// the way a mouse clicks twice without moving, so the radius is about a millimetre and a half.
    public var clickInterval = 0.5
    public var clickRadius = 15.0

    /// The pen, while it's in range.
    private var pen: PenEvent?
    /// What the pen last read in range, at no pressure, for letting go of a pen's press after the
    /// pen left.
    private var lastPen: PointerEvent.Pen?
    /// A button that's down, from its first press until every input let go of it.
    private struct Hold {
        /// How many inputs hold it.
        var count = 1
        var clicks: Int
        var time: Double
        /// Where the pen was as it went down, or nil if it wasn't in range.
        var origin: Point?
        /// Where the pen was first seen while it's down, and how far it has moved from there, in
        /// tablet pixels.
        var start: Point?
        var travel = 0.0
        /// Goes out as the pen's.
        var asPen: Bool
    }
    private var held: [PointerEvent.Button: Hold] = [:]
    /// The last hold of each button that ended as a click, which the next press can make a double
    /// click.
    private var lastClick: [PointerEvent.Button: Hold] = [:]

    public init() {}

    /// Follows the pen, and presses `button` where it is if the pen's own input (the tip or the
    /// side button) pressed one there. Returns the proximity event, the press, or else a move.
    ///
    /// `releasing` says a button comes up right after (`releaseEnds(_:)`): the move then only goes
    /// out if the pen moved, so a stroke ends where the pen is, and a tap stays a press and a release.
    public mutating func follow(_ e: PenEvent, pressing button: PointerEvent.Button? = nil,
                                releasing: Bool = false) -> PointerEvent? {
        switch e.kind {
        case .enterProximity:
            pen = e
            return event(.enterProximity)
        case .leaveProximity:
            let out = event(.leaveProximity)
            lastPen = penData.map { PointerEvent.Pen(pressure: 0, tiltX: $0.tiltX, tiltY: $0.tiltY, eraser: $0.eraser) }
            pen = nil
            return out
        default:
            let moved = pen?.location != e.location
            pen = e
            for (b, hold) in held {
                guard let start = hold.start else {
                    held[b]!.start = e.position
                    continue
                }
                held[b]!.travel = max(hold.travel, hypot(e.position.x - start.x, e.position.y - start.y))
            }
            if let button, let down = press(button, at: e.time) { return down }
            if releasing && !moved { return nil }
            guard let b = [.left, .right, .middle].first(where: { held[$0] != nil }) else { return event(.move) }
            return event(.drag(b), of: b)
        }
    }

    /// Presses a button where the pen is, or where the cursor is if the pen isn't in range. Returns
    /// it going down, or nil if it already was.
    public mutating func press(_ button: PointerEvent.Button, at time: Double) -> PointerEvent? {
        if held[button] != nil {
            held[button]!.count += 1
            return nil
        } else {
            let origin = pen?.position
            var clicks = 1
            if let last = lastClick[button], time - last.time <= clickInterval, near(last.origin, origin) {
                clicks = last.clicks + 1
            }
            lastClick[button] = nil
            held[button] = Hold(clicks: clicks, time: time, origin: origin, start: origin, asPen: pen != nil)
        }
        return event(.down(button), of: button)
    }

    /// Whether letting go of the button now brings it up: whether only one input holds it.
    public func releaseEnds(_ button: PointerEvent.Button) -> Bool {
        held[button]?.count == 1
    }

    /// Lets go of a press. Returns the button coming up, or nil if another input still holds it.
    /// `tap` is false when it ended without a proper release, say a contact the tablet cancelled;
    /// only a hold that ended as a tap and didn't move can start a double click.
    public mutating func release(_ button: PointerEvent.Button, tap: Bool = true) -> PointerEvent? {
        guard var hold = held[button] else { return nil }
        hold.count -= 1
        guard hold.count == 0 else {
            held[button] = hold
            return nil
        }
        held[button] = nil
        if tap && hold.travel <= clickRadius { lastClick[button] = hold }
        // As the hold went out, now that it's over.
        return event(.up(button), clicks: hold.clicks, asPen: hold.asPen)
    }

    /// Both where the pen was, or both with the pen away.
    private func near(_ a: Point?, _ b: Point?) -> Bool {
        switch (a, b) {
        case (nil, nil): true
        case let (a?, b?): hypot(a.x - b.x, a.y - b.y) <= clickRadius
        default: false
        }
    }

    private var penData: PointerEvent.Pen? {
        pen.map { PointerEvent.Pen(pressure: $0.pressure, tiltX: $0.tiltX, tiltY: $0.tiltY, eraser: $0.eraser) }
    }

    /// An event for a button that's down, going out as its hold does.
    private func event(_ kind: PointerEvent.Kind, of button: PointerEvent.Button) -> PointerEvent {
        let hold = held[button]
        return event(kind, clicks: hold?.clicks ?? 0, asPen: hold?.asPen ?? (pen != nil))
    }

    private func event(_ kind: PointerEvent.Kind, clicks: Int = 0, asPen: Bool? = nil) -> PointerEvent {
        let data = asPen == false ? nil : penData ?? (asPen == true ? lastPen : nil)
        return PointerEvent(kind: kind, location: pen?.location, clicks: clicks, buttons: Set(held.keys), pen: data)
    }
}
