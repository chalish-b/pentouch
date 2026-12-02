import Foundation

/// Splits the fingers between the tablet's buttons and everything else. A finger that lands on a
/// button belongs to it until it lifts, and gestures never see it. A button works like a key: what
/// it's bound to is pressed once as the finger lands, or held down from then until it lifts. Done
/// and Reset act when the finger lifts on them, as buttons on a screen do.
public struct ButtonTouches {
    /// Where each button is pressed, and what it does.
    private struct Target: Equatable {
        var action: PadLayout.Action
        var rect: Rect
        var active: Bool
    }
    private var targets: [Target] = []
    /// A finger on a button, with the button's index. The index is nil once the buttons changed
    /// under the finger: it fires nothing then, but still isn't a gesture.
    private struct Press {
        var button: Int?
        var position: Point
        /// What the finger holds down, from when it landed until it lifts, even if the buttons
        /// change meanwhile.
        var held: PadAction?
    }
    /// By finger id.
    private var presses: [Int: Press] = [:]
    /// Fingers seen in the previous frame. Only a finger landing can press a button, not one that
    /// slides onto it.
    private var down: Set<Int> = []
    /// The current touch session started while watching, so its frames can be trusted.
    private var watched = false

    public init() {}

    /// A different set of buttons. Fingers already on a button keep it from becoming a gesture, and
    /// keep holding what they pressed, but no longer belong to a button, even if one with another
    /// action now sits in the same place.
    public mutating func setButtons(_ buttons: [PadLayout.Button]) {
        let targets = buttons.map { Target(action: $0.action, rect: $0.target, active: $0.active) }
        guard targets != self.targets else { return }
        self.targets = targets
        for id in presses.keys { presses[id]!.button = nil }
    }

    /// The buttons with a finger on them, by their index in the last `setButtons(_:)`.
    public var pressed: Set<Int> {
        Set(presses.values.compactMap { press in
            press.button.flatMap { targets[$0].rect.contains(press.position) ? $0 : nil }
        })
    }

    /// What the fingers on buttons hold down.
    public var held: [PadAction] { presses.values.compactMap(\.held) }

    public struct Result {
        /// The frame without the button fingers, for the gestures.
        public var rest: TouchFrame
        /// Pressed as a finger landed on its button, and held down until it's `released`.
        public var pressed: [PadAction] = []
        public var released: [PadAction] = []
        /// Pressed and let go of at once, as a finger landed on its button.
        public var once: [PadAction] = []
        /// Buttons whose finger lifted, by index.
        public var lifted: [Int] = []
        /// Done and Reset, lifted on, with the tablet not withdrawing the touch.
        public var fired: [PadLayout.Action] = []
    }

    /// Takes the button fingers out of the frame. Only a touch session seen from its start can
    /// press a button: a finger already down when the tablet connected never does.
    public mutating func process(_ frame: TouchFrame) -> Result {
        if frame.watchedFromStart { watched = true }
        var result = Result(rest: frame)
        var rest: [Finger] = []
        let present = Set(frame.fingers.map(\.id))
        for (id, press) in presses.sorted(by: { $0.key < $1.key }) where !present.contains(id) {
            if let held = press.held { result.released.append(held) }
            if let button = press.button {
                result.lifted.append(button)
                if case .button = targets[button].action {
                } else if !frame.canceled, targets[button].rect.contains(press.position) {
                    result.fired.append(targets[button].action)
                }
            }
            presses[id] = nil
        }
        for finger in frame.fingers {
            if presses[finger.id] != nil {
                if let p = finger.position { presses[finger.id]!.position = p }
            } else if watched, !down.contains(finger.id), let p = finger.position,
                      let i = targets.firstIndex(where: { $0.active && $0.rect.contains(p) }) {
                var press = Press(button: i, position: p)
                if case .button(let binding?) = targets[i].action {
                    if binding.hold {
                        press.held = binding.action
                        result.pressed.append(binding.action)
                    } else {
                        result.once.append(binding.action)
                    }
                }
                presses[finger.id] = press
            } else {
                rest.append(finger)
            }
        }
        down = present
        result.rest = TouchFrame(time: frame.time, fingers: rest, watchedFromStart: watched, canceled: frame.canceled)
        if frame.fingers.isEmpty { watched = false }
        return result
    }
}

/// Moves and resizes the drawing area under the fingers: one finger drags it, two pinch it around
/// the point between them. It keeps the display's shape and stays inside the free part of the
/// tablet.
public struct AreaEditor {
    public let geometry: PadGeometry
    public private(set) var area: Rect
    /// What to save: nil while the area is the default one, so it keeps following the default
    /// (say, onto another display) until it's moved.
    public private(set) var placement: AreaPlacement?
    private var previous: [Int: Point] = [:]

    public init(geometry: PadGeometry, placement: AreaPlacement?) {
        self.geometry = geometry
        self.placement = placement
        area = geometry.area(for: placement)
    }

    /// Back to the default area. Fingers still down start over from there.
    public mutating func reset() {
        placement = nil
        area = geometry.defaultArea
        previous = [:]
    }

    /// Returns whether the area changed.
    public mutating func process(_ frame: TouchFrame) -> Bool {
        var now: [Int: Point] = [:]
        for finger in frame.fingers { if let p = finger.position { now[finger.id] = p } }
        defer { previous = frame.canceled ? [:] : now }
        // A finger landing or lifting starts over from where the fingers are now, so the area
        // doesn't jump.
        guard !frame.canceled, (1...2).contains(now.count), Set(now.keys) == Set(previous.keys) else { return false }
        let before = area
        if now.count == 1, let id = now.keys.first {
            let a = previous[id]!, b = now[id]!
            area = geometry.clamped(x: area.minX + b.x - a.x, y: area.minY + b.y - a.y, width: area.width)
        } else {
            let ids = now.keys.sorted()
            let a0 = previous[ids[0]]!, a1 = previous[ids[1]]!, b0 = now[ids[0]]!, b1 = now[ids[1]]!
            let spreadBefore = hypot(a1.x - a0.x, a1.y - a0.y), spreadNow = hypot(b1.x - b0.x, b1.y - b0.y)
            guard spreadBefore > 0 else { return false }
            let from = Point(x: (a0.x + a1.x) / 2, y: (a0.y + a1.y) / 2), to = Point(x: (b0.x + b1.x) / 2, y: (b0.y + b1.y) / 2)
            let width = min(max(area.width * spreadNow / spreadBefore, geometry.minAreaWidth), geometry.maxAreaWidth)
            let k = width / area.width
            // What was under the point between the fingers stays under it.
            area = geometry.clamped(x: to.x + (area.minX - from.x) * k, y: to.y + (area.minY - from.y) * k, width: width)
        }
        guard area != before else { return false }
        placement = geometry.placement(for: area)
        return true
    }
}
