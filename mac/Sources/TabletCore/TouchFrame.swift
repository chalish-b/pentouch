/// A position on the tablet, in the tablet's view pixels.
public struct Point: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct Finger: Equatable, Sendable {
    /// Stays the same while the finger stays down.
    public var id: Int
    public var position: Point

    public init(id: Int, position: Point) {
        self.id = id
        self.position = position
    }
}

/// Every finger on the screen at one moment. A finger that lifted is simply absent.
public struct TouchFrame: Equatable, Sendable {
    /// Seconds, on the same clock as the pen.
    public var time: Double
    public var fingers: [Finger]
    /// Whether this touch session was watched from its start, the first finger landing on an
    /// empty screen. Only read on a session's first frame: a session first seen part-way through
    /// may have fingers down that were never reported, so its finger count can't be trusted.
    public var watchedFromStart: Bool
    /// The tablet withdrew the touch, e.g. as a palm.
    public var canceled: Bool

    public init(time: Double, fingers: [Finger], watchedFromStart: Bool = true, canceled: Bool = false) {
        self.time = time
        self.fingers = fingers
        self.watchedFromStart = watchedFromStart
        self.canceled = canceled
    }
}
