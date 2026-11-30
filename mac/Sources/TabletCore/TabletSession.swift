import Foundation

/// Everything the Mac decides from what happens: the tablet's samples, and the settings, display,
/// connection and area adjusting on the Mac side. It runs the buttons and the area (`TabletPad`),
/// the gestures (`GestureRecognizer`) and the pen (`PenTracker`) together, resolves what the taps
/// and buttons are bound to, and returns what to post; its owner posts it. A recording is a list
/// of its events (see `SessionLog`), so a recording replays through the same code the app runs.
public struct TabletSession {
    /// Something that happened, from the tablet or on the Mac side.
    public enum Event: Equatable, Sendable {
        case tablet(TabletMessage)
        case display(Rect)
        case settings(PadSettings)
        /// Adjusting the area was started or finished from the Mac. Done on the tablet is a touch,
        /// so it needs no event of its own.
        case adjusting(Bool)
        /// The tablet connected or went away. Nothing carries over from one connection to the next.
        case connected(Bool)
        /// An app claimed the gestures as raw motion (true), or none claims them any more.
        case claimed(Bool)
    }

    public private(set) var pad: TabletPad
    public private(set) var recognizer = GestureRecognizer()
    public private(set) var tracker = PenTracker()
    /// Taps on the same spot within this long count as a double tap. Read when the tablet says hello.
    public var clickInterval = 0.5
    /// Whether an app claims the gestures, as of the last `.claimed`.
    public private(set) var claimed = false
    /// What the side button holds down, chosen as it went down, so changing its binding mid-press
    /// still lets go of what it pressed.
    private var held: PadAction?

    public init(settings: PadSettings = PadSettings(), display: Rect = Rect(x: 0, y: 0, width: 1, height: 1)) {
        pad = TabletPad(settings: settings, display: display)
    }

    public struct Output {
        /// Finger taps, to press and let go of at once, in order.
        public var actions: [PadAction] = []
        /// Tablet buttons let go of: let go of what they held.
        public var released: [PadAction] = []
        /// Tablet buttons pressed: hold these down until they're `released`.
        public var pressed: [PadAction] = []
        /// The side button let go: let go of what it held, at its `.buttonUp` in `pen`.
        public var sideReleased: PadAction?
        /// The side button went down: hold this down, from its `.buttonDown` in `pen` until it's
        /// `sideReleased`.
        public var sidePressed: PadAction?
        /// Pans, zooms and rotations, as trackpad events or raw motion. Taps are already in `actions`.
        public var gestures: [Gesture] = []
        public var pen: [PenEvent] = []
        /// To send to the tablet.
        public var layout: PadLayout?
        /// The pen may have left: confirm it with `confirmLeave(_:)` a moment later.
        public var pendingLeave: Int?
        /// A button lit up as it was let go of: call `endFlash(_:)` with this a moment later.
        public var flash: Int?
        /// Adjusting ended with Done, from the tablet or the Mac: where the area ended up, to save.
        public var savedArea: SavedArea?
        /// A touch session started for the gestures, as raw motion if `recognizer.config.rawMotion`:
        /// whoever claimed the gestures gets this one.
        public var gesturesStarted = false
    }

    public struct SavedArea: Equatable, Sendable {
        /// Nil is the default area.
        public var placement: AreaPlacement?
    }

    public var adjusting: Bool { pad.editor != nil }

    public mutating func handle(_ event: Event) -> Output {
        var out = Output()
        let wasAdjusting = adjusting
        switch event {
        case .tablet(.hello(let h)):
            tracker.clickInterval = clickInterval
            tracker.clickRadius = 1.5 / 25.4 * (h.xdpi + h.ydpi) / 2
            out.layout = pad.setHello(h)
        case .tablet(.touch(let frame)):
            let result = pad.touch(frame)
            out.pressed = result.pressed
            out.released = result.released
            out.layout = result.layout
            out.flash = result.flash
            if let rest = result.gestures {
                if recognizer.isIdle && !rest.fingers.isEmpty {
                    // Each touch session goes either to an app that claimed it as raw motion, or
                    // out as trackpad events.
                    recognizer.config.rawMotion = claimed
                    out.gesturesStarted = true
                }
                take(recognizer.process(rest), &out)
            }
        case .tablet(.pen(let sample)):
            take(recognizer.pen(inRange: sample.inRange), &out)
            // While adjusting the area, the pen stays on the tablet.
            guard !adjusting else { break }
            let before = tracker.pendingLeave
            follow(tracker.process(sample), &out)
            if let pending = tracker.pendingLeave, pending != before { out.pendingLeave = pending }
        case .display(let display):
            out.layout = pad.setDisplay(display)
        case .settings(let settings):
            out.layout = pad.setSettings(settings)
        case .claimed(let on):
            claimed = on
        case .adjusting(true):
            guard !adjusting else { break }
            out.layout = pad.startAdjusting()
            // Let go of everything first, so nothing stays held while the pen and fingers are away.
            // The recognizer still follows the pen, to keep fingers from counting while it's near.
            if adjusting {
                follow(tracker.finish(), &out)
                take(recognizer.interrupt(), &out)
            }
        case .adjusting(false):
            out.layout = pad.finishAdjusting()
        case .connected:
            // Whether one is starting or one ended, the last one's pen and fingers are let go of.
            follow(tracker.finish(), &out)
            take(recognizer.finish(), &out)
            out.released = pad.connect()
            recognizer = GestureRecognizer()
            tracker = PenTracker()
        }
        if wasAdjusting && !adjusting, case .connected = event {
            // Lost mid-way: nothing to save.
        } else if wasAdjusting && !adjusting {
            out.savedArea = SavedArea(placement: pad.settings.area)
        }
        // The pen goes wherever the area is now. Samples and finger movement can't move it.
        if !event.isSample || out.savedArea != nil { tracker.mapping = pad.mapping }
        // Also after `.connected`, which starts a new tracker.
        tracker.tipClicks = pad.settings.tipClicks
        return out
    }

    /// Confirms that the pen left, if nothing happened since `pending`.
    public mutating func confirmLeave(_ pending: Int) -> Output {
        var out = Output()
        follow(tracker.leaveIfStillAway(pending), &out)
        return out
    }

    /// Passes pen events on, with the side button pressing and letting go of what it's bound to.
    private mutating func follow(_ events: [PenEvent], _ out: inout Output) {
        out.pen += events
        for e in events {
            if e.kind == .buttonUp, let action = held {
                out.sideReleased = action
                held = nil
            }
            if e.kind == .buttonDown {
                held = pad.settings.penButton
                out.sidePressed = held
            }
        }
    }

    public mutating func endFlash(_ flash: Int) -> PadLayout? {
        pad.endFlash(flash)
    }

    /// Passes gestures on, with taps turned into what they're bound to.
    private func take(_ gestures: [Gesture], _ out: inout Output) {
        for gesture in gestures {
            if case .tap(let fingers) = gesture {
                if let action = pad.settings.taps[fingers] { out.actions.append(action) }
            } else {
                out.gestures.append(gesture)
            }
        }
    }

}

private extension TabletSession.Event {
    /// A pen or touch sample, which only moves things around.
    var isSample: Bool {
        switch self {
        case .tablet(.touch), .tablet(.pen): true
        default: false
        }
    }
}
