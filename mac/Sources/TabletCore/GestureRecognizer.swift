import Foundation

/// A recognised finger gesture. Distances are in the input's pixels: view pixels from the Android
/// app, or touch-panel pixels in the panel's native (portrait) axes from `getevent`, which
/// `screenDelta(_:_:rotation:)` turns into on-screen directions.
public enum Gesture: Equatable, Sendable {
    case tap(fingers: Int)
    case panBegan, pan(dx: Double, dy: Double), panEnded
    /// `scale` is the change in finger spread since the previous frame (1.1 = fingers 10% further apart).
    case zoomBegan, zoom(scale: Double), zoomEnded
    /// Clockwise as seen on the tablet, since the previous frame.
    case rotateBegan, rotate(degrees: Double), rotateEnded
    /// With `together`: pan, zoom and rotation at once, around the fingers. Starts at the point
    /// between the fingers.
    case transformBegan(at: Point), transform(Transform), transformEnded
}

/// One frame of fingers panning, zooming and rotating together, the way a touchscreen moves the
/// content under them: what was under the point between the fingers stays under it.
public struct Transform: Equatable, Sendable {
    /// The point between the fingers, before and after this frame.
    public var from: Point
    public var to: Point
    /// The change in finger spread (1.1 = 10% further apart).
    public var scale: Double
    /// Clockwise, as seen on the tablet.
    public var degrees: Double

    public init(from: Point, to: Point, scale: Double, degrees: Double) {
        self.from = from
        self.to = to
        self.scale = scale
        self.degrees = degrees
    }

    /// One transform doing this one, then `next`.
    public func followed(by next: Transform) -> Transform {
        Transform(from: from, to: next.to, scale: scale * next.scale, degrees: degrees + next.degrees)
    }
}

public struct GestureConfig: Sendable {
    /// A tap is short and keeps every finger nearly still.
    public var tapMaxDuration = 0.35
    public var tapMaxTravel = 30.0
    /// How far fingers must move, in input pixels, before pan, zoom and rotate start. Rotation is
    /// measured as the arc the fingers travel, so the three are comparable.
    public var panDeadZone = 30.0
    public var zoomDeadZone = 60.0
    public var rotateDeadZone = 60.0
    /// Pan, zoom and rotation each only start while their recent movement is at least this
    /// fraction of the largest of the other two. Two-finger drags always twist and spread a little,
    /// and pinches drift; this keeps those side effects from starting too, while a deliberately
    /// mixed movement (about as much pinch as pan) can start both.
    public var dominance = 0.6
    /// "Recent" for `dominance`: judging only the last moment of movement lets the fingers pan and
    /// then pinch without lifting. The movement in that window must also be at least `recentMinimum`
    /// input pixels, so drift that builds up during a long pan can't start anything once it stops.
    /// Keep that minimum low: 8 px in 0.3 s is about 2.7 mm/s on the 249 ppi tablet, so even a
    /// deliberately slow drag clears it.
    public var recentWindow = 0.3
    public var recentMinimum = 8.0
    /// Fingers are ignored for this long after the pen was last seen, so a palm that lands just as
    /// the pen lifts off doesn't count as a gesture.
    public var penGracePeriod = 0.3
    /// Pan, zoom and rotate all at once, like on a touchscreen, instead of locking each motion to
    /// the one that dominates: the gesture comes as transforms, starting as soon as any of the
    /// three passes its dead zone. For apps that apply the motion themselves; trackpad events
    /// can't carry it.
    public var together = false

    public init() {}
}

/// Turns touch frames and pen activity into gestures.
///
/// A touch session runs from the first finger down until every finger is up. Fingers only count
/// while the pen is out of range and the tablet hasn't withdrawn the touch as a palm; once either
/// happens, the rest of the session is ignored. That is what keeps the drawing hand's palm from
/// triggering anything.
public struct GestureRecognizer {
    public var config: GestureConfig

    private var penInRange = false
    private var lastPenActivity = -Double.infinity
    private var session: Session?

    public init(config: GestureConfig = GestureConfig()) {
        self.config = config
    }

    /// No touch session is running: changes to `config` apply from the next one.
    public var isIdle: Bool { session == nil }

    public mutating func process(_ input: TabletInput) -> [Gesture] {
        switch input {
        case .touch(let frame): process(frame)
        case .pen(let time, let inRange): pen(at: time, inRange: inRange)
        }
    }

    public mutating func pen(at time: Double, inRange: Bool) -> [Gesture] {
        lastPenActivity = time
        penInRange = inRange
        // The pen showing up ends a finger gesture right away, even while the fingers hold
        // still and there's no new touch frame.
        guard var s = session, !s.ignored else { return [] }
        s.ignored = true
        defer { session = s }
        return s.endMotion()
    }

    public mutating func process(_ frame: TouchFrame) -> [Gesture] {
        let time = frame.time
        if session == nil {
            guard !frame.fingers.isEmpty else { return [] }
            session = Session(start: time)
            session!.ignored = !frame.watchedFromStart
        }
        var s = session!
        var out: [Gesture] = []

        // Fingers that weren't down in the previous frame just landed.
        let down = Set(frame.fingers.map(\.id))
        s.landed += down.subtracting(s.down).count
        s.down = down
        s.starts = s.starts.filter { down.contains($0.key) }
        s.maxFingers = max(s.maxFingers, frame.fingers.count)
        // Fingers count by being down; a position is only needed to follow their movement.
        var positioned: [Int: Point] = [:]
        for finger in frame.fingers {
            guard let position = finger.position else { continue }
            positioned[finger.id] = position
            let start = s.starts[finger.id] ?? position
            s.starts[finger.id] = start
            s.maxTravel = max(s.maxTravel, distance(position, start))
        }

        if !s.ignored && (frame.canceled || penInRange || time - lastPenActivity < config.penGracePeriod) {
            s.ignored = true
            out += s.endMotion()
        }
        if !s.ignored {
            out += twoFingerMotion(&s, frame.fingers.count == 2 ? positioned : [:], at: time)
        }

        if frame.fingers.isEmpty {
            out += s.endMotion()
            // Every finger that landed must have been down at the same time, so a staggered
            // three-finger tap (one lifts before the last lands) does nothing rather than undo.
            if !s.ignored && !s.moved && (2...3).contains(s.maxFingers) && s.landed == s.maxFingers
                && time - s.start <= config.tapMaxDuration && s.maxTravel <= config.tapMaxTravel {
                out.append(.tap(fingers: s.maxFingers))
            }
            session = nil
        } else {
            session = s
        }
        return out
    }

    /// Ends any pan, zoom or rotation in progress, for when the input stream stops mid-gesture.
    /// Nothing about the pen carries over either: by the time input resumes it may be far away,
    /// and a tablet that restarted has a new clock.
    public mutating func finish() -> [Gesture] {
        defer {
            session = nil
            penInRange = false
            lastPenActivity = -.infinity
        }
        return session?.endMotion() ?? []
    }

    /// Pan, zoom and rotate from exactly two fingers. Each starts once its own movement since the
    /// fingers landed passes its dead zone while it dominates their recent movement, and after that
    /// follows the fingers frame by frame.
    private func twoFingerMotion(_ s: inout Session, _ fingers: [Int: Point], at time: Double) -> [Gesture] {
        guard fingers.count == 2 else {
            // Lifting or adding a finger restarts the measurement, so the next pair doesn't jump.
            s.pairStart = nil
            s.previous = nil
            s.recent = []
            return []
        }
        let now = Pair(fingers)
        guard let start = s.pairStart, let previous = s.previous, previous.ids == now.ids else {
            s.pairStart = now
            s.previous = now
            s.recent = [(time, now)]
            return []
        }
        s.recent.append((time, now))
        s.recent.removeAll { time - $0.time > config.recentWindow }
        var out: [Gesture] = []

        let total = Movement(from: start, to: now)
        let recent = Movement(from: s.recent.first!.pair, to: now)
        func dominates(_ mine: Double, _ others: Double...) -> Bool {
            mine >= config.recentMinimum && mine >= config.dominance * others.max()!
        }

        if config.together {
            if !s.transforming && (total.pan > config.panDeadZone || total.zoom > config.zoomDeadZone
                                   || total.rotate > config.rotateDeadZone) {
                s.transforming = true
                out.append(.transformBegan(at: previous.centroid))
            }
            if s.transforming && previous.spread > 0 {
                out.append(.transform(Transform(from: previous.centroid, to: now.centroid, scale: now.spread / previous.spread,
                                                degrees: angleDifference(now.angle, previous.angle))))
            }
            s.previous = now
            return out
        } else {
            if !s.panning && total.pan > config.panDeadZone && dominates(recent.pan, recent.zoom, recent.rotate) {
                s.panning = true
                out.append(.panBegan)
            }
            if !s.zooming && total.zoom > config.zoomDeadZone && dominates(recent.zoom, recent.pan, recent.rotate) {
                s.zooming = true
                out.append(.zoomBegan)
            }
            if !s.rotating && total.rotate > config.rotateDeadZone && dominates(recent.rotate, recent.pan, recent.zoom) {
                s.rotating = true
                out.append(.rotateBegan)
            }
        }

        if s.panning {
            out.append(.pan(dx: now.centroid.x - previous.centroid.x, dy: now.centroid.y - previous.centroid.y))
        }
        if s.zooming && previous.spread > 0 {
            out.append(.zoom(scale: now.spread / previous.spread))
        }
        if s.rotating {
            out.append(.rotate(degrees: angleDifference(now.angle, previous.angle)))
        }
        s.previous = now
        return out
    }
}

// MARK: - Geometry

/// Converts a movement measured on the touch panel (always in its native portrait axes) into
/// on-screen axes for Android's current display rotation (`Surface.ROTATION_*`, 0–3).
public func screenDelta(_ dx: Double, _ dy: Double, rotation: Int) -> (dx: Double, dy: Double) {
    switch rotation & 3 {
    case 1: (dy, -dx)
    case 2: (-dx, -dy)
    case 3: (-dy, dx)
    default: (dx, dy)
    }
}

private func distance(_ a: Point, _ b: Point) -> Double { hypot(a.x - b.x, a.y - b.y) }

/// `a - b` in degrees, wrapped into -180..<180.
private func angleDifference(_ a: Double, _ b: Double) -> Double {
    var d = (a - b).truncatingRemainder(dividingBy: 360)
    if d >= 180 { d -= 360 }
    if d < -180 { d += 360 }
    return d
}

// MARK: - State

/// Two fingers, identified by their ids.
private struct Pair {
    let ids: [Int]
    let centroid: Point
    let spread: Double
    /// Direction from the first finger to the second, in degrees (clockwise, since y points down).
    let angle: Double

    init(_ fingers: [Int: Point]) {
        ids = fingers.keys.sorted()
        let a = fingers[ids[0]]!, b = fingers[ids[1]]!
        centroid = Point(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        spread = hypot(b.x - a.x, b.y - a.y)
        angle = atan2(b.y - a.y, b.x - a.x) * 180 / .pi
    }
}

/// How far two fingers moved between two moments, as the distance each kind of motion covers.
/// Rotation is measured as the arc the fingers travel, so all three are comparable.
private struct Movement {
    let pan: Double
    let zoom: Double
    let rotate: Double

    init(from a: Pair, to b: Pair) {
        pan = distance(a.centroid, b.centroid)
        zoom = abs(b.spread - a.spread)
        rotate = abs(angleDifference(b.angle, a.angle)) * .pi / 180 * b.spread
    }
}

private struct Session {
    let start: Double
    /// Most fingers down at once, and how many landed over the whole session.
    var maxFingers = 0
    var landed = 0
    /// The fingers down in the latest frame, and where each was first seen.
    var down: Set<Int> = []
    var starts: [Int: Point] = [:]
    var maxTravel = 0.0
    /// Set once a palm or the pen shows up; nothing in this session counts after that.
    var ignored = false
    /// Set once any pan, zoom or rotation started, so the session can't also end as a tap.
    var moved = false
    var panning = false { didSet { if panning { moved = true } } }
    var zooming = false { didSet { if zooming { moved = true } } }
    var rotating = false { didSet { if rotating { moved = true } } }
    var transforming = false { didSet { if transforming { moved = true } } }
    var pairStart: Pair?
    var previous: Pair?
    /// The pair over the last `recentWindow` seconds, oldest first.
    var recent: [(time: Double, pair: Pair)] = []

    init(start: Double) { self.start = start }

    mutating func endMotion() -> [Gesture] {
        var out: [Gesture] = []
        if panning { out.append(.panEnded); panning = false }
        if zooming { out.append(.zoomEnded); zooming = false }
        if rotating { out.append(.rotateEnded); rotating = false }
        if transforming { out.append(.transformEnded); transforming = false }
        pairStart = nil
        previous = nil
        recent = []
        return out
    }
}
