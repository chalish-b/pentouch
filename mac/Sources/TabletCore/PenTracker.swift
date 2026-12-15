import Foundation

/// What the pen did, as the tablet saw it: where it is, whether it touches, how hard, its tilt and
/// its side button. What any of it presses on the Mac is decided elsewhere (`TabletSession`).
public struct PenEvent: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case enterProximity, leaveProximity
        case move
        /// The tip touched the tablet, or left it.
        case touchDown, touchUp
        /// The side button.
        case buttonDown, buttonUp
    }

    public var kind: Kind
    /// When it happened, in the tablet's seconds.
    public var time: Double
    /// Global screen points.
    public var location: Point
    /// Tablet pixels.
    public var position: Point
    /// How hard the tip presses, whenever it touches the tablet; 0 in the air.
    public var pressure: Double
    /// -1…1 each: how far the pen's top leans right and down (towards you), as macOS reports tilt.
    public var tiltX: Double
    public var tiltY: Double
    public var eraser: Bool
    /// On a `.touchUp` or `.buttonUp`: it ended without being let go of, cancelled by the tablet or
    /// cut short by the pen going away.
    public var canceled = false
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

    private var inProximity = false
    private var touching = false
    private var button = false
    private var eraser = false
    private var last: PenEvent?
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
        // another tablet driver's tilt for the same pen posture.
        let lean = sin(min(max(sample.tilt, 0), .pi / 2))
        let touchingNow = sample.action == .down || sample.action == .move
        func event(_ kind: PenEvent.Kind) -> PenEvent {
            PenEvent(kind: kind, time: sample.time, location: location, position: sample.position,
                     pressure: touchingNow ? min(max(sample.pressure, 0), 1) : 0,
                     tiltX: -lean * sin(sample.orientation), tiltY: -lean * cos(sample.orientation),
                     eraser: eraser)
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

        // Whatever went down in this sample before whatever came up, so a button the tip and the
        // side button both hold stays down when one hands it to the other; the side button before
        // the tip either way, so a modifier it holds is down before the tip clicks.
        var downs: [PenEvent] = [], ups: [PenEvent] = []
        let buttonNow = sample.sideButton && sample.action != .cancel
        if buttonNow != button {
            button = buttonNow
            var e = event(buttonNow ? .buttonDown : .buttonUp)
            e.canceled = !buttonNow && sample.action == .cancel
            if buttonNow { downs.append(e) } else { ups.append(e) }
        }
        if touchingNow != touching {
            touching = touchingNow
            var e = event(touchingNow ? .touchDown : .touchUp)
            // Only a lift ends a contact as a lift: hovering with no lift before it means it was lost.
            e.canceled = !touchingNow && sample.action != .up
            if touchingNow { downs.append(e) } else { ups.append(e) }
        }
        out += downs + ups
        if out.isEmpty || out.last?.kind == .enterProximity {
            out.append(event(.move))
        }
        last = out.last
        if sample.action == .cancel { out += leave() }
        return out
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
        e.canceled = true
        if touching {
            touching = false
            e.kind = .touchUp
            out.append(e)
        }
        if button {
            button = false
            e.kind = .buttonUp
            out.append(e)
        }
        e.kind = .leaveProximity
        e.canceled = false
        out.append(e)
        inProximity = false
        last = nil
        return out
    }
}
