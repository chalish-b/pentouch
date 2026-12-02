import Foundation

/// Everything the Mac decides from what happens: the tablet's samples, and the settings, display,
/// connection and area adjusting on the Mac side. It runs the buttons and the area (`TabletPad`),
/// the gestures (`GestureRecognizer`) and the pen (`PenTracker`) together, resolves what the tip,
/// the side button, the tablet's buttons and the taps are bound to, presses it (keys through
/// `Keyboard`, mouse buttons through `Pointer`), and returns what to post; its owner posts it. A recording is a list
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
    public private(set) var pointer = Pointer()
    public private(set) var keyboard = Keyboard()
    /// Clicks of a button within this long count as a double click. Read when the tablet says hello.
    public var clickInterval = 0.5
    /// Whether an app claims the gestures, as of the last `.claimed`.
    public private(set) var claimed = false
    /// What the tip and the side button hold down, chosen as each went down, so changing a binding
    /// or a setting mid-press still lets go of what it pressed.
    private var tipHeld: PadAction?
    private var sideHeld: PadAction?

    public init(settings: PadSettings = PadSettings(), display: Rect = Rect(x: 0, y: 0, width: 1, height: 1)) {
        pad = TabletPad(settings: settings, display: display)
    }

    /// Something to post: a key going down or up, or a mouse event.
    public enum Input: Equatable, Sendable {
        case key(KeyEvent)
        case pointer(PointerEvent)
    }

    public struct Output {
        /// Keys and mouse events, to post in order.
        public var input: [Input] = []
        /// Pans, zooms and rotations, as trackpad events or raw motion. Taps are already in `input`.
        public var gestures: [Gesture] = []
        /// To send to the tablet.
        public var layout: PadLayout?
        /// The pen may have left: confirm it with `confirmLeave(_:)` a moment later.
        public var pendingLeave: Int?
        /// A button lit up as it was let go of: call `endFlash(_:)` with this a moment later.
        public var flash: Int?
        /// A key went down and is held: call `repeatKey(_:)` with this after the key repeat delay.
        public var keyRepeat: Int?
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
        let wasRepeating = keyboard.repeatID
        switch event {
        case .tablet(.hello(let h)):
            pointer.clickInterval = clickInterval
            pointer.clickRadius = 1.5 / 25.4 * (h.xdpi + h.ydpi) / 2
            out.layout = pad.setHello(h)
        case .tablet(.touch(let frame)):
            let result = pad.touch(frame)
            out.layout = result.layout
            out.flash = result.flash
            if let rest = result.gestures {
                if recognizer.isIdle && !rest.fingers.isEmpty {
                    // Each touch session goes either to an app that claimed it as raw motion, or
                    // out as trackpad events.
                    recognizer.config.rawMotion = claimed
                    out.gesturesStarted = true
                }
                take(recognizer.process(rest), at: frame.time, &out)
            }
            for action in result.released { release(action, tap: !frame.canceled, &out) }
            for action in result.pressed { press(action, at: frame.time, &out) }
        case .tablet(.pen(let sample)):
            // Only ends motion: the pen coming near keeps fingers from counting.
            out.gestures += recognizer.pen(inRange: sample.inRange)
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
                out.gestures += recognizer.interrupt()
            }
        case .adjusting(false):
            out.layout = pad.finishAdjusting()
        case .connected:
            // Whether one is starting or one ended, the last one's pen and fingers are let go of.
            follow(tracker.finish(), &out)
            out.gestures += recognizer.finish()
            for action in pad.connect() { release(action, &out) }
            recognizer = GestureRecognizer()
            tracker = PenTracker()
            pointer = Pointer()
            keyboard = Keyboard()
        }
        if wasAdjusting && !adjusting, case .connected = event {
            // Lost mid-way: nothing to save.
        } else if wasAdjusting && !adjusting {
            out.savedArea = SavedArea(placement: pad.settings.area)
        }
        // The pen goes wherever the area is now. Samples and finger movement can't move it.
        if !event.isSample || out.savedArea != nil { tracker.mapping = pad.mapping }
        if let id = keyboard.repeatID, id != wasRepeating { out.keyRepeat = id }
        return out
    }

    /// Repeats the held key, if `id` is still the press repeating, with `keyRepeat` set to call
    /// this again after the key repeat interval.
    public mutating func repeatKey(_ id: Int) -> Output {
        var out = Output()
        if let e = keyboard.repeatKey(id) {
            out.input.append(.key(e))
            out.keyRepeat = id
        }
        return out
    }

    /// Confirms that the pen left, if nothing happened since `pending`.
    public mutating func confirmLeave(_ pending: Int) -> Output {
        var out = Output()
        follow(tracker.leaveIfStillAway(pending), &out)
        return out
    }

    /// Follows the pen, with the tip and the side button pressing and letting go of what they're
    /// bound to. Every event moves the pointer to where the pen is: a mouse button the pen presses
    /// goes down there, and anything else follows a move there, if there's anywhere to move.
    ///
    /// The events are one sample's, and its keys go down and up before any of its pointer events,
    /// so those carry the modifiers held from then on, as a keyboard's do. Otherwise Krita, hearing
    /// the pen without Cmd right after Cmd and Z went down, takes the Z back up; and a tap in the
    /// sample that lets go of Control would be a Control-click.
    private mutating func follow(_ events: [PenEvent], _ out: inout Output) {
        var changes: [(event: PenEvent, pressed: PadAction?, released: PadAction?)] = []
        for e in events {
            var pressed: PadAction?
            var released: PadAction?
            switch e.kind {
            case .touchDown:
                tipHeld = pad.settings.tipClicks ? .click(.left) : nil
                pressed = tipHeld
            case .touchUp:
                (released, tipHeld) = (tipHeld, nil)
            case .buttonDown:
                sideHeld = pad.settings.penButton
                pressed = sideHeld
            case .buttonUp:
                (released, sideHeld) = (sideHeld, nil)
            default:
                break
            }
            if case .shortcut = pressed { press(pressed!, at: e.time, &out) }
            if case .shortcut = released { release(released!, &out) }
            changes.append((e, pressed, released))
        }
        for (e, pressed, released) in changes {
            var button: PointerEvent.Button?
            if case .click(let b) = pressed { button = b }
            var releasing = false
            if case .click(let b) = released { releasing = pointer.releaseEnds(b) }
            emit(pointer.follow(e, pressing: button, releasing: releasing), &out)
            if case .click = released { release(released!, tap: !e.canceled, &out) }
        }
    }

    /// Holds a binding down, as a key: a shortcut on the keyboard, a mouse button where the pen is.
    private mutating func press(_ action: PadAction, at time: Double, _ out: inout Output) {
        switch action {
        case .shortcut(let shortcut): out.input += keyboard.press(shortcut).map(Input.key)
        case .click(let button): emit(pointer.press(button, at: time), &out)
        }
    }

    private mutating func release(_ action: PadAction, tap: Bool = true, _ out: inout Output) {
        switch action {
        case .shortcut(let shortcut): out.input += keyboard.release(shortcut).map(Input.key)
        case .click(let button): emit(pointer.release(button, tap: tap), &out)
        }
    }

    /// A mouse event, with the modifiers held as it goes out.
    private func emit(_ event: PointerEvent?, _ out: inout Output) {
        guard var event else { return }
        event.modifiers = keyboard.modifiers
        out.input.append(.pointer(event))
    }

    public mutating func endFlash(_ flash: Int) -> PadLayout? {
        pad.endFlash(flash)
    }

    /// Passes gestures on, with taps pressing what they're bound to and letting go at once.
    private mutating func take(_ gestures: [Gesture], at time: Double, _ out: inout Output) {
        for gesture in gestures {
            if case .tap(let fingers) = gesture {
                if let action = pad.settings.taps[fingers] {
                    press(action, at: time, &out)
                    release(action, &out)
                }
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
