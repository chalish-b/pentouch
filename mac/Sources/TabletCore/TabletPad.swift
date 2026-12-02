import Foundation

/// The tablet's surface as the Mac sees it: which touches press buttons, which move the drawing
/// area while it's being adjusted, and which are left for gestures; where the pen maps; and what
/// the tablet should show. `TabletSession` runs it together with the gestures and the pen.
///
/// Every method that can change what the tablet shows returns the layout to send, or nil if it
/// stayed the same.
public struct TabletPad {
    public private(set) var settings: PadSettings
    public private(set) var display: Rect
    public private(set) var hello: TabletHello?
    /// Set while the area is being adjusted. The pen and gestures don't reach the Mac meanwhile.
    public private(set) var editor: AreaEditor?
    /// What the tablet shows, as last returned.
    public private(set) var shown: PadLayout?
    private var buttons = ButtonTouches()
    /// Who gets the fingers that aren't on a button, chosen as a touch session starts, so a touch
    /// can't change hands half-way: a pinch still going when Done is tapped mustn't turn into a
    /// gesture, or two resting fingers into an undo. Nil while no finger is down.
    private var fingersGoTo: FingersGoTo?
    private enum FingersGoTo { case gestures, editor, nowhere }
    /// Buttons just let go of, lit up for a moment after the finger lifted, since the finger hid
    /// them while it was down: by button, the flash that lit it. Each flash is numbered, so ending
    /// one can't end a later one early.
    private var flashing: [Int: Int] = [:]
    private var flashCount = 0

    public init(settings: PadSettings, display: Rect) {
        self.settings = settings
        self.display = display
    }

    public struct TouchResult: Equatable, Sendable {
        /// Held down by a finger on its button, until it's `released`.
        public var pressed: [PadAction] = []
        public var released: [PadAction] = []
        /// Pressed and let go of at once, by a finger landing on its button.
        public var once: [PadAction] = []
        /// The fingers left for the gesture recognizer, if they go to it.
        public var gestures: TouchFrame?
        public var layout: PadLayout?
        /// A button was let go of and lit up: call `endFlash(_:)` with this a moment later.
        public var flash: Int?
    }

    /// Where the pen lands on the display. Adjusting the area doesn't move it until it's done.
    public var mapping: AreaMapping? {
        geometry.flatMap { AreaMapping(area: $0.area(for: settings.area), display: display) }
    }

    private var geometry: PadGeometry? { hello.flatMap { PadGeometry(tablet: $0, display: display) } }

    /// A new connection: nothing about the last one's touches, adjusting or layout carries over.
    /// Returns what fingers on buttons held down, to let go of.
    public mutating func connect() -> [PadAction] {
        let held = buttons.held
        self = TabletPad(settings: settings, display: display)
        return held
    }

    public mutating func setHello(_ hello: TabletHello) -> PadLayout? {
        self.hello = hello
        return relayout()
    }

    public mutating func setDisplay(_ display: Rect) -> PadLayout? {
        self.display = display
        return relayout()
    }

    public mutating func setSettings(_ settings: PadSettings) -> PadLayout? {
        self.settings = settings
        return relayout()
    }

    /// Starts adjusting the area, if the tablet has said how big it is. Fingers already down stay
    /// with neither the gestures nor the area.
    public mutating func startAdjusting() -> PadLayout? {
        guard editor == nil, let geometry else { return nil }
        editor = AreaEditor(geometry: geometry, placement: settings.area)
        if fingersGoTo != nil { fingersGoTo = .nowhere }
        return relayout()
    }

    /// Saves the area where it is, as Done on the tablet does.
    public mutating func finishAdjusting() -> PadLayout? {
        guard let editor = editor.take() else { return nil }
        settings.area = editor.placement
        if fingersGoTo != nil { fingersGoTo = .nowhere }
        return relayout()
    }

    public mutating func touch(_ frame: TouchFrame) -> TouchResult {
        var result = TouchResult()
        let touched = buttons.process(frame)
        let rest = touched.rest
        result.pressed = touched.pressed
        result.released = touched.released
        result.once = touched.once
        // Buttons let go of together flash together, on one timer.
        let lit = touched.lifted.filter { if case .button = shown?.buttons[$0].action { true } else { false } }
        if !lit.isEmpty {
            flashCount += 1
            for button in lit { flashing[button] = flashCount }
            result.flash = flashCount
        }
        for action in touched.fired {
            switch action {
            case .button: break
            case .done:
                result.layout = finishAdjusting() ?? result.layout
            case .reset:
                editor?.reset()
                result.layout = relayout() ?? result.layout
            }
        }
        if fingersGoTo == nil && !frame.fingers.isEmpty {
            fingersGoTo = editor == nil ? .gestures : .editor
        }
        switch fingersGoTo {
        case .gestures: result.gestures = rest
        case .editor:
            if editor?.process(rest) == true { result.layout = relayout() ?? result.layout }
        case .nowhere, nil: break
        }
        if frame.fingers.isEmpty { fingersGoTo = nil }
        // Buttons light up while a finger is on them.
        if let shown { result.layout = show(shown) ?? result.layout }
        return result
    }

    public mutating func endFlash(_ flash: Int) -> PadLayout? {
        flashing = flashing.filter { $0.value != flash }
        return shown.flatMap { show($0) }
    }

    private mutating func relayout() -> PadLayout? {
        guard let geometry else { return nil }
        if let e = editor, e.geometry != geometry {
            editor = AreaEditor(geometry: geometry, placement: e.placement)
        }
        let layout = geometry.layout(settings, adjusting: editor?.area)
        buttons.setButtons(layout.buttons)
        flashing = [:]
        return show(layout)
    }

    private mutating func show(_ layout: PadLayout) -> PadLayout? {
        var layout = layout
        let pressed = buttons.pressed.union(flashing.keys)
        for i in layout.buttons.indices { layout.buttons[i].pressed = pressed.contains(i) }
        guard layout != shown else { return nil }
        shown = layout
        return layout
    }
}
