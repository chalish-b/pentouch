import Foundation

/// What the Mac should do with the pen: the events a drawing tablet driver sends.
public struct PenEvent: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case enterProximity, leaveProximity
        /// Hovering, or dragging while the tip or the side button is down.
        case move
        case tipDown, tipUp
        /// The side button, which works like a mouse's right button.
        case buttonDown, buttonUp
    }

    public var kind: Kind
    /// Global screen points.
    public var location: Point
    public var pressure: Double
    /// -1…1 each: how far the pen's top leans right and down (towards you), as macOS reports tilt.
    public var tiltX: Double
    public var tiltY: Double
    /// The state after this event.
    public var tip: Bool
    public var button: Bool
    public var eraser: Bool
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
    private var tip = false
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
        // VirtualTablet's tilt for the same pen posture.
        let lean = sin(min(max(sample.tilt, 0), .pi / 2))
        func event(_ kind: PenEvent.Kind) -> PenEvent {
            PenEvent(kind: kind, location: location, pressure: tip ? min(max(sample.pressure, 0), 1) : 0,
                     tiltX: -lean * sin(sample.orientation), tiltY: -lean * cos(sample.orientation),
                     tip: tip, button: button, eraser: eraser)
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

        let tipNow = sample.action == .down || sample.action == .move
        let buttonNow = sample.sideButton && sample.action != .cancel
        if buttonNow != button {
            button = buttonNow
            out.append(event(buttonNow ? .buttonDown : .buttonUp))
        }
        if tipNow != tip {
            tip = tipNow
            out.append(event(tipNow ? .tipDown : .tipUp))
        }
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
        if tip {
            tip = false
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
