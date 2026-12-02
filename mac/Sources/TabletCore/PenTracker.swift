import Foundation

/// What the Mac should do with the pen: the events a drawing tablet driver sends.
public struct PenEvent: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case enterProximity, leaveProximity
        /// Hovering, or dragging while the tip or the side button is down.
        case move
        case tipDown, tipUp
        /// The side button. What it does on the Mac is up to whoever posts the events.
        case buttonDown, buttonUp
    }

    public var kind: Kind
    /// Global screen points.
    public var location: Point
    /// How hard the tip presses, whenever it touches the tablet, clicking or not; 0 in the air.
    public var pressure: Double
    /// -1…1 each: how far the pen's top leans right and down (towards you), as macOS reports tilt.
    public var tiltX: Double
    public var tiltY: Double
    /// The state after this event.
    public var tip: Bool
    public var button: Bool
    public var eraser: Bool
    /// While the tip is down: 1 for a single tap, 2 for the second tap of a double tap, and so on.
    public var clicks = 0
}

/// Turns pen samples from the tablet into pen events on the display.
///
/// Android reports the pen leaving hover range just before the tip touches down, and a lift can
/// be followed by hovering or by nothing at all if the pen went straight out of range. So both a
/// hover exit and a lift leave a pending departure: a sample that follows cancels it, and otherwise
/// the owner confirms it a moment later with `leaveIfStillAway(_:)`. Passing hover exits straight
/// on would make apps see the pen leave and come back at the start of every stroke.
public struct PenTracker {
    public var mapping: AreaMapping?
    /// Taps count as a double tap when the second lands within this long after the first and
    /// within `clickRadius` tablet pixels of it. A pen never lands twice on the same spot the way
    /// a mouse clicks twice without moving, so the radius is about a millimetre and a half.
    public var clickInterval = 0.5
    public var clickRadius = 15.0
    /// Off, touching the tablet with the tip moves the pointer without clicking, and clicks
    /// come from elsewhere: the side button, finger taps, tablet buttons or the keyboard. Switching
    /// it off lifts the tip on the next sample; switching it on waits for the next contact.
    public var tipClicks = true

    private var inProximity = false
    private var tip = false
    /// The tip is touching without clicking: it was while tip clicks were off, so it stays that way
    /// until it lifts, and switching them on can't start a click wherever the pen rests.
    private var pointerOnly = false
    private var button = false
    private var eraser = false
    private var last: PenEvent?
    private var clicks = 0
    /// The tip's current contact: when and where it touched down, and how far it has moved since.
    private var contact: (time: Double, start: Point, travel: Double)?
    /// The last contact that was a tap, which the next one can make a double tap.
    private var lastTap: (time: Double, position: Point)?
    /// Set while a departure is waiting to be confirmed; counts up so a late confirmation for an
    /// earlier one can't end a later one early.
    public private(set) var pendingLeave: Int?
    private var leaveCount = 0

    public init(mapping: AreaMapping? = nil) {
        self.mapping = mapping
    }

    public mutating func process(_ sample: PenSample) -> [PenEvent] {
        guard let mapping else { return [] }
        let location = mapping.screen(sample.position)
        // The top leans away from the direction Android says the pen points. Checked against
        // VirtualTablet's tilt for the same pen posture.
        let lean = sin(min(max(sample.tilt, 0), .pi / 2))
        let touching = sample.action == .down || sample.action == .move
        func event(_ kind: PenEvent.Kind) -> PenEvent {
            PenEvent(kind: kind, location: location, pressure: touching ? min(max(sample.pressure, 0), 1) : 0,
                     tiltX: -lean * sin(sample.orientation), tiltY: -lean * cos(sample.orientation),
                     tip: tip, button: button, eraser: eraser, clicks: tip || kind == .tipUp ? clicks : 0)
        }

        if sample.action == .hoverExit {
            leaveCount += 1
            pendingLeave = leaveCount
            return []
        }
        pendingLeave = nil
        defer {
            if sample.action == .up {
                leaveCount += 1
                pendingLeave = leaveCount
            }
        }

        var out: [PenEvent] = []
        if inProximity && sample.eraser != eraser {
            // Flipping to the eraser end makes it a different tool, as on any drawing tablet.
            out += leave()
        }
        if !inProximity {
            eraser = sample.eraser
            inProximity = true
            out.append(event(.enterProximity))
        }

        // Every touch down is a new contact, even if the last one's lift never reached the tracker.
        if sample.action != .move { pointerOnly = false }
        if touching && !tipClicks { pointerOnly = true }
        let tipNow = touching && !pointerOnly
        let buttonNow = sample.sideButton && sample.action != .cancel
        if buttonNow != button {
            button = buttonNow
            out.append(event(buttonNow ? .buttonDown : .buttonUp))
        }
        if tipNow != tip {
            tip = tipNow
            if tipNow { touchDown(sample) } else { lift(sample) }
            out.append(event(tipNow ? .tipDown : .tipUp))
        } else if tip, let c = contact {
            contact!.travel = max(c.travel, hypot(sample.position.x - c.start.x, sample.position.y - c.start.y))
        }
        if out.isEmpty || out.last?.kind == .enterProximity {
            out.append(event(.move))
        }
        last = out.last
        if sample.action == .cancel { out += leave() }
        return out
    }

    private mutating func touchDown(_ sample: PenSample) {
        if let last = lastTap, sample.time - last.time <= clickInterval,
           hypot(sample.position.x - last.position.x, sample.position.y - last.position.y) <= clickRadius {
            clicks += 1
        } else {
            clicks = 1
        }
        contact = (sample.time, sample.position, 0)
    }

    /// Only a tap can start a double tap: a stroke, or a contact that was cancelled, can't.
    private mutating func lift(_ sample: PenSample) {
        if let c = contact, sample.action == .up,
           max(c.travel, hypot(sample.position.x - c.start.x, sample.position.y - c.start.y)) <= clickRadius {
            lastTap = (c.time, c.start)
        } else {
            lastTap = nil
        }
        contact = nil
    }

    /// Confirms a departure if nothing happened since. Returns the events that end the pen's stay.
    public mutating func leaveIfStillAway(_ pending: Int) -> [PenEvent] {
        guard pendingLeave == pending else { return [] }
        pendingLeave = nil
        return leave()
    }

    /// Lifts the tip, releases the button and leaves proximity, e.g. when the tablet disconnects.
    public mutating func finish() -> [PenEvent] {
        pendingLeave = nil
        return leave()
    }

    private mutating func leave() -> [PenEvent] {
        guard inProximity, var e = last else { inProximity = false; return [] }
        var out: [PenEvent] = []
        e.pressure = 0
        if tip {
            tip = false
            contact = nil
            lastTap = nil
            e.tip = false
            e.kind = .tipUp
            out.append(e)
        }
        if button {
            button = false
            e.button = false
            e.kind = .buttonUp
            out.append(e)
        }
        e.kind = .leaveProximity
        out.append(e)
        inProximity = false
        last = nil
        return out
    }
}
