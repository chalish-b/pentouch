import Foundation
import Testing
@testable import TabletCore

// A 2304×1440 tablet on a 2560×1440 display.
private let hello = TabletHello(width: 2304, height: 1440, xdpi: 249, ydpi: 249)
private let display = Rect(x: 0, y: 0, width: 2560, height: 1440)
private let geometry = PadGeometry(tablet: hello, display: display)!

private let flip = PadAction.shortcut(Shortcut(keyCode: 0x2E, modifiers: [], key: "M"))
private let brush = PadAction.shortcut(Shortcut(keyCode: 0x0B, modifiers: [], key: "B"))

private func frame(_ t: Double, _ fingers: [Int: (Double, Double)], began: Bool = false, canceled: Bool = false) -> TouchFrame {
    TouchFrame(time: t, fingers: fingers.sorted { $0.key < $1.key }.map { Finger(id: $0.key, position: Point(x: $0.value.0, y: $0.value.1)) },
               watchedFromStart: began, canceled: canceled)
}

private func settings(_ buttons: PadButton...) -> PadSettings {
    var s = PadSettings()
    s.buttons = buttons
    return s
}

/// A button in the top-right corner, for `ButtonTouches` alone.
private let corner = PadLayout.Button(action: .button(PadBinding(flip, hold: true)), title: "Flip", frame: Rect(x: 2010, y: 5, width: 180, height: 110),
                                      target: Rect(x: 2000, y: 0, width: 200, height: 120))

/// A connected tablet, run through `TabletSession` as the app runs it, keeping what it produces.
private struct Pad {
    var session: TabletSession
    var input: [TabletSession.Input] = []
    var gestures: [Gesture] = []
    var layouts: [PadLayout] = []
    var flash: Int?
    /// What was pressed and let go of, in order, as the bindings that do it.
    var keys: [Key] { pressesAndReleases(input) }
    var pointer: [PointerEvent] { pointerEvents(input) }

    init(_ settings: PadSettings = PadSettings()) {
        session = TabletSession(settings: settings, display: display)
        feed(.connected(true))
        feed(.tablet(.hello(hello)))
    }

    mutating func feed(_ event: TabletSession.Event) {
        take(session.handle(event))
    }

    mutating func take(_ out: TabletSession.Output) {
        input += out.input
        gestures += out.gestures
        if let layout = out.layout { layouts.append(layout) }
        flash = out.flash ?? flash
    }

    mutating func touch(_ f: TouchFrame) { feed(.tablet(.touch(f))) }

    var shown: PadLayout { session.pad.shown! }

    /// The middle of the button that does `action`, as last shown.
    func center(of action: PadLayout.Action) -> (Double, Double) {
        let b = shown.buttons.first { $0.action == action }!
        return (b.target.minX + b.target.width / 2, b.target.minY + b.target.height / 2)
    }

    /// The middle of the user's button bound to `action`, as last shown.
    func center(of action: PadAction) -> (Double, Double) {
        let b = shown.buttons.first { if case .button(let binding) = $0.action { binding?.action == action } else { false } }!
        return (b.target.minX + b.target.width / 2, b.target.minY + b.target.height / 2)
    }
}

enum Key: Equatable {
    case press(PadAction), release(PadAction)

    /// Shortcuts compare by their keys, not by the name they were recorded with.
    static func == (a: Key, b: Key) -> Bool {
        switch (a, b) {
        case let (.press(x), .press(y)), let (.release(x), .release(y)): same(x, y)
        default: false
        }
    }

    private static func same(_ a: PadAction, _ b: PadAction) -> Bool {
        if case .shortcut(let x) = a, case .shortcut(let y) = b { return x.keyCode == y.keyCode && x.modifiers == y.modifiers }
        return a == b
    }
}

func pointerEvents(_ input: [TabletSession.Input]) -> [PointerEvent] {
    input.compactMap { if case .pointer(let e) = $0 { e } else { nil } }
}

/// Keys, and mouse buttons going down and up, as the bindings that press them.
func pressesAndReleases(_ input: [TabletSession.Input]) -> [Key] {
    input.compactMap {
        switch $0 {
        case .key(let e) where e.isModifier: nil
        case .key(let e):
            e.down ? .press(.shortcut(Shortcut(keyCode: e.keyCode, modifiers: e.modifiers, key: "")))
                : .release(.shortcut(Shortcut(keyCode: e.keyCode, modifiers: e.modifiers, key: "")))
        case .pointer(let e):
            switch e.kind {
            case .down(let button): .press(.click(button))
            case .up(let button): .release(.click(button))
            default: nil
            }
        }
    }
}

// MARK: - Layout

@Test func defaultAreaKeepsItsFullWidthBelowTheButtonRow() {
    let area = geometry.defaultArea
    #expect(area.width == 2304 && area.height == 1296)
    #expect(area.minY >= geometry.rowHeight && area.maxY <= 1440)
    // 10 mm of buttons.
    #expect(abs(geometry.rowHeight - 98.0) < 0.1)
}

@Test func buttonsStartInTheTopRightCorner() {
    let buttons = geometry.layout(settings(PadButton(label: "A"), PadButton(label: "B"), PadButton(label: "C"))).buttons
    #expect(buttons.map(\.title) == ["A", "B", "C"])
    #expect(buttons[0].target.maxX == 2304)
    #expect(buttons[1].target.maxX == buttons[0].target.minX)
    #expect(buttons[2].target.maxX == buttons[1].target.minX)
    for b in buttons {
        #expect(b.active && b.target.minY == 0 && b.target.height == geometry.rowHeight)
        // Drawn inside its target.
        #expect(b.frame.minX > b.target.minX && b.frame.maxX < b.target.maxX && b.frame.maxY < b.target.maxY)
    }
}

@Test func tooManyButtonsNarrowToFit() {
    let many = PadSettings.withButtons(30)
    let buttons = geometry.layout(many, adjusting: geometry.defaultArea).buttons
    #expect(buttons.count == 32)
    #expect(buttons.first!.target.maxX == 2304)
    // Done and Reset still fit beside them, without overlapping.
    let users = buttons.filter { !$0.active }, controls = buttons.filter(\.active)
    #expect(controls.map(\.title) == ["Done", "Reset"])
    #expect(users.map(\.target.minX).min()! >= controls.map(\.target.maxX).max()! - 1e-9)
}

@Test func adjustingKeepsTheButtonsWhereTheyAre() {
    let s = settings(PadButton(label: "Flip", action: flip))
    let normal = geometry.layout(s)
    let adjusting = geometry.layout(s, adjusting: Rect(x: 0, y: 200, width: 1000, height: 562.5))
    #expect(!normal.adjusting && adjusting.adjusting && adjusting.area.minY == 200)
    #expect(adjusting.buttons[0].target == normal.buttons[0].target && !adjusting.buttons[0].active)
    #expect(adjusting.buttons.dropFirst().map(\.action) == [.done, .reset])
    // From the other corner.
    #expect(adjusting.buttons[1].target.minX == 0)
}

@Test func buttonWithoutLabelShowsItsAction() {
    #expect(PadButton(action: .shortcut(Shortcut(keyCode: 0x2E, modifiers: [.command, .shift], key: "M"))).title == "⇧⌘M")
    #expect(PadButton(action: .click(.right)).title == "Right Click")
    #expect(PadButton(label: "  ").title == "")
}

@Test func placementsSurviveTheRoundTrip() {
    let rect = geometry.clamped(x: 400, y: 300, width: 1200)
    #expect(geometry.area(for: geometry.placement(for: rect)) == rect)
}

@Test func placementsStayInsideTheFreePart() {
    let huge = geometry.area(for: AreaPlacement(x: -1, y: -1, width: 5))
    #expect(huge.minY == geometry.rowHeight && huge.width == geometry.maxAreaWidth)
    let tiny = geometry.area(for: AreaPlacement(x: 2, y: 2, width: 0.01))
    #expect(tiny.width == geometry.minAreaWidth && tiny.maxX == 2304 && tiny.maxY == 1440)
    #expect(abs(tiny.width / tiny.height - 16.0 / 9) < 1e-9)
}

// MARK: - Buttons

/// A button works like a key: down as the finger lands, up as it lifts.
@Test func buttonHoldsItsActionWhileTheFingerIsOnIt() {
    var b = ButtonTouches()
    b.setButtons([corner])
    var out = b.process(frame(0, [0: (2100, 60)], began: true))
    #expect(out.rest.fingers.isEmpty && out.pressed == [flip] && b.pressed == [0])
    out = b.process(frame(0.5, [0: (2100, 60)]))
    #expect(out.pressed.isEmpty && out.released.isEmpty)
    out = b.process(frame(1, [:]))
    #expect(out.released == [flip] && out.lifted == [0] && b.pressed.isEmpty)
}

/// Sliding off the button keeps holding it until the finger lifts, and the finger never becomes
/// a gesture.
@Test func buttonHeldUntilTheFingerLifts() {
    var b = ButtonTouches()
    b.setButtons([corner])
    _ = b.process(frame(0, [0: (2100, 60)], began: true))
    let slid = b.process(frame(0.1, [0: (2100, 400)]))
    #expect(slid.released.isEmpty && slid.rest.fingers.isEmpty)
    #expect(b.process(frame(0.2, [:])).released == [flip])
}

@Test func withdrawnTouchLetsGo() {
    var b = ButtonTouches()
    b.setButtons([corner])
    _ = b.process(frame(0, [0: (2100, 60)], began: true))
    #expect(b.process(frame(0.1, [:], canceled: true)).released == [flip])
}

@Test func fingerSlidingOntoAButtonDoesNotPressIt() {
    var b = ButtonTouches()
    b.setButtons([corner])
    _ = b.process(frame(0, [0: (2100, 400)], began: true))
    let on = b.process(frame(0.1, [0: (2100, 60)]))
    #expect(on.rest.fingers.count == 1 && on.pressed.isEmpty && b.pressed.isEmpty)
    #expect(b.process(frame(0.2, [:])).released.isEmpty)
}

/// Reordering or rebinding under a held finger: it lets go of what it pressed, not what's there now.
@Test func buttonsChangingUnderAFingerLetGoOfWhatItPressed() {
    var b = ButtonTouches()
    b.setButtons([corner])
    _ = b.process(frame(0, [0: (2100, 60)], began: true))
    var other = corner
    other.action = .button(PadBinding(brush, hold: true))
    b.setButtons([other])
    #expect(b.process(frame(0.1, [0: (2100, 60)])).rest.fingers.isEmpty)
    let lifted = b.process(frame(0.2, [:]))
    #expect(lifted.released == [flip] && lifted.fired.isEmpty)
}

@Test func inactiveButtonsCanNotBePressed() {
    var b = ButtonTouches()
    var dimmed = corner
    dimmed.active = false
    b.setButtons([dimmed])
    let out = b.process(frame(0, [0: (2100, 60)], began: true))
    #expect(out.rest.fingers.count == 1 && out.pressed.isEmpty)
}

/// A finger resting on a button doesn't stop the other fingers' tap, or make the recognizer think
/// it missed the start of the touch.
@Test func gesturesWorkBesideAButtonFinger() {
    var b = ButtonTouches()
    var r = GestureRecognizer()
    b.setButtons([corner])
    var gestures: [Gesture] = []
    for f in [frame(0, [0: (2100, 60)], began: true),
              frame(0.5, [0: (2100, 60), 1: (800, 700)]),
              frame(0.51, [0: (2100, 60), 1: (800, 700), 2: (1000, 700)]),
              frame(0.6, [0: (2100, 60)]),
              frame(0.8, [:])] {
        gestures += r.process(b.process(f).rest)
    }
    #expect(gestures == [.tap(fingers: 2)])
}

@Test func fourFingerTapIsATap() {
    var r = GestureRecognizer()
    var out = r.process(frame(0, [0: (100, 100), 1: (300, 100), 2: (500, 100), 3: (700, 100)], began: true))
    out += r.process(frame(0.1, [:]))
    #expect(out == [.tap(fingers: 4)])
}

// MARK: - Session

@Test func tabletButtonHoldsItsShortcutAndFlashes() throws {
    var pad = Pad(settings(PadButton(label: "Flip", action: flip, hold: true)))
    let at = pad.center(of: flip)
    pad.touch(frame(0, [0: at], began: true))
    #expect(pad.layouts.last!.buttons[0].pressed)
    #expect(pad.keys == [.press(flip)])
    pad.touch(frame(0.1, [:]))
    #expect(pad.keys == [.press(flip), .release(flip)] && pad.gestures.isEmpty)
    // Still lit after the finger lifted, until the flash ends.
    #expect(pad.shown.buttons[0].pressed)
    let ended = pad.session.endFlash(try #require(pad.flash))
    let after = try #require(ended)
    #expect(!after.buttons[0].pressed)
}

/// Buttons let go of in the same frame flash together, and stop together.
@Test func buttonsLetGoTogetherFlashTogether() throws {
    var pad = Pad(settings(PadButton(label: "Flip", action: flip), PadButton(label: "Brush", action: brush)))
    pad.touch(frame(0, [0: pad.center(of: flip), 1: pad.center(of: brush)], began: true))
    pad.touch(frame(0.1, [:], canceled: true))
    #expect(pad.shown.buttons.allSatisfy { $0.pressed })
    let flash = try #require(pad.flash)
    let ended = pad.session.endFlash(flash)
    let after = try #require(ended)
    #expect(after.buttons.allSatisfy { !$0.pressed })
}

/// Each flash ends on its own timer: an earlier button's can't cut a later one short.
@Test func flashesEndSeparately() throws {
    var pad = Pad(settings(PadButton(label: "Flip", action: flip), PadButton(label: "Brush", action: brush)))
    pad.touch(frame(0, [0: pad.center(of: flip)], began: true))
    pad.touch(frame(0.05, [:]))
    let first = try #require(pad.flash)
    pad.touch(frame(0.1, [0: pad.center(of: brush)], began: true))
    pad.touch(frame(0.15, [:]))
    _ = pad.session.endFlash(first)
    #expect(!pad.shown.buttons[0].pressed && pad.shown.buttons[1].pressed)
}

private func hover(_ t: Double, x: Double = 1000, button: Bool = false) -> TabletSession.Event {
    .tablet(.pen(PenSample(time: t, action: .hoverMove, position: Point(x: x, y: 700), sideButton: button)))
}

/// The side button holds down whatever it's bound to, like a key, for as long as it's held.
@Test(arguments: [brush, .shortcut(.undo), .click(.left), .click(.right)])
func sideButtonHoldsItsAction(action: PadAction) {
    var s = PadSettings()
    s.penButton.action = action
    s.penButton.hold = true
    var pad = Pad(s)
    pad.feed(hover(0))
    pad.feed(hover(0.1, button: true))
    #expect(pad.keys == [.press(action)])
    pad.feed(hover(0.2, x: 1005, button: true))
    #expect(pad.keys == [.press(action)])
    pad.feed(hover(0.3, x: 1005))
    #expect(pad.keys == [.press(action), .release(action)])
}

/// A shortcut held by a tablet button stays down while a tap presses and lets go of the same one,
/// as a key held on a keyboard does.
@Test(arguments: [PadAction.shortcut(.undo), .shortcut(.redo)])
func sharedShortcutStaysDownUntilTheLastLetsGo(tap: PadAction) {
    var s = settings(PadButton(label: "Undo", action: .shortcut(.undo), hold: true))
    s.taps[2] = tap
    var pad = Pad(s)
    let button = pad.center(of: .shortcut(.undo))
    pad.touch(frame(0, [0: button], began: true))
    pad.touch(frame(0.5, [0: button, 1: (800, 700)]))
    pad.touch(frame(0.51, [0: button, 1: (800, 700), 2: (1000, 700)]))
    pad.touch(frame(0.6, [0: button]))
    pad.touch(frame(0.8, [:]))
    // The tap does its shortcut, but Z and Cmd stay down for the button until it lets go.
    #expect(pad.keys == [.press(.shortcut(.undo)), .press(tap), .release(.shortcut(.undo))])
    let k = pad.input.compactMap { if case .key(let e) = $0 { e } else { nil } }
    #expect(k.filter { !$0.down }.map(\.keyCode) == (tap == .shortcut(.redo) ? [0x38, 0x06, 0x37] : [0x06, 0x37]))
}

/// A tablet button or the side button that doesn't hold presses its binding once, as it goes down,
/// whatever it's bound to.
@Test(arguments: [flip, .shortcut(.undo), .click(.left), .click(.right)])
func bindingsPressedOnceLetGoAtOnce(action: PadAction) {
    var s = settings(PadButton(label: "Once", action: action, hold: false))
    s.penButton.action = action
    s.penButton.hold = false
    var pad = Pad(s)
    pad.touch(frame(0, [0: pad.center(of: action)], began: true))
    #expect(pad.keys == [.press(action), .release(action)])
    pad.touch(frame(0.1, [:]))
    #expect(pad.keys == [.press(action), .release(action)])
    pad.feed(hover(0.2))
    pad.feed(hover(0.3, button: true))
    pad.feed(hover(0.4, x: 1005, button: true))
    pad.feed(hover(0.5, x: 1005))
    #expect(pad.keys == [.press(action), .release(action), .press(action), .release(action)])
}

/// Shortcuts start out pressed once; mouse buttons and modifiers alone, held. Choosing another
/// action starts it out as that action does, and settings saved before the choice existed load
/// with the defaults.
@Test func bindingsHoldAsTheirActionDoesByDefault() throws {
    let shift = PadAction.shortcut(Shortcut(keyCode: 0x38, modifiers: [.shift], key: ""))
    #expect(!PadButton(action: flip).binding.hold && PadButton(action: shift).binding.hold && PadButton(action: .click(.left)).binding.hold)
    var button = PadButton(action: .click(.left))
    button.action = flip
    #expect(!button.binding.hold)
    var s = PadSettings()
    #expect(s.penButton.hold)
    s.penButton.action = .shortcut(.undo)
    #expect(!s.penButton.hold)
    s.penButton.hold = true
    s.penButton.action = .shortcut(.undo)
    #expect(s.penButton.hold)
    let old = #"{"penButton": {"shortcut": {"keyCode": 6, "modifiers": 8, "key": "Z"}}, "#
        + #""buttons": [{"id": "\#(UUID().uuidString)", "label": "", "action": {"shortcut": {"keyCode": 56, "modifiers": 4, "key": ""}}}]}"#
    let loaded = try JSONDecoder().decode(PadSettings.self, from: Data(old.utf8))
    #expect(!loaded.penButton.hold && loaded.buttons[0].binding.hold)
    #expect(try JSONDecoder().decode(PadSettings.self, from: JSONEncoder().encode(s)) == s)
}

/// Mouse buttons held by different inputs stay down on their own: letting go of one leaves the
/// other dragging.
@Test func differentButtonsStayDownSeparately() {
    var s = settings(PadButton(label: "Pan", action: .click(.middle)))
    s.penButton.action = .click(.right)
    var pad = Pad(s)
    pad.feed(hover(0))
    pad.touch(frame(0.1, [0: pad.center(of: .click(.middle))], began: true))
    pad.feed(hover(0.2, button: true))
    pad.feed(hover(0.3))
    pad.feed(hover(0.4, x: 1010))
    #expect(pad.keys == [.press(.click(.middle)), .press(.click(.right)), .release(.click(.right))])
    #expect(pad.pointer.last?.kind == .drag(.middle))
    #expect(pad.pointer.last?.buttons == [.middle])
}

/// With the pen away, a mouse button goes down where the cursor is, as a plain mouse's: there's no
/// pen to say where, or how hard. It stays a mouse's until it's let go of, with the pen moving it.
@Test func buttonWithThePenAwayIsAPlainClick() {
    var pad = Pad(settings(PadButton(label: "Click", action: .click(.left))))
    let at = pad.center(of: .click(.left))
    pad.touch(frame(0, [0: at], began: true))
    let down = pad.pointer.last
    #expect(down?.kind == .down(.left) && down?.location == nil && down?.pen == nil)
    pad.feed(hover(0.1))
    #expect(pad.pointer.last?.kind == .drag(.left) && pad.pointer.last?.pen == nil && pad.pointer.last?.location != nil)
    pad.touch(frame(0.2, [:]))
    #expect(pad.pointer.last?.kind == .up(.left) && pad.pointer.last?.pen == nil)
}

/// A mouse button pressed with the pen in range stays the pen's after the pen leaves.
@Test func buttonPressedWithThePenStaysThePens() throws {
    var pad = Pad(settings(PadButton(label: "Click", action: .click(.left))))
    let at = pad.center(of: .click(.left))
    pad.feed(hover(0))
    pad.touch(frame(0.1, [0: at], began: true))
    #expect(pad.pointer.last?.kind == .down(.left) && pad.pointer.last?.pen != nil)
    pad.feed(.tablet(.pen(PenSample(time: 0.2, action: .hoverExit, position: Point(x: 1000, y: 700)))))
    pad.take(pad.session.confirmLeave(try #require(pad.session.tracker.pendingLeave)))
    pad.touch(frame(0.3, [:]))
    let up = pad.pointer.last
    #expect(up?.kind == .up(.left) && up?.pen?.pressure == 0 && up?.location == nil)
}

/// A finger tap on a mouse button double-clicks when tapped twice, like the button itself.
@Test func fingerTapsDoubleClick() {
    var s = PadSettings()
    s.taps[2] = .click(.left)
    var pad = Pad(s)
    for t in [0.0, 0.3] {
        pad.touch(frame(t, [1: (900, 800), 2: (1300, 800)], began: true))
        pad.touch(frame(t + 0.1, [:]))
    }
    #expect(pad.pointer.map(\.kind) == [.down(.left), .up(.left), .down(.left), .up(.left)])
    #expect(pad.pointer.map(\.clicks) == [1, 1, 2, 2])
}

/// Rebinding the side button while it's held lets go of what it pressed, not the new binding.
@Test func sideButtonLetsGoOfWhatItPressed() {
    var s = PadSettings()
    s.penButton.action = brush
    var pad = Pad(s)
    pad.feed(hover(0, button: true))
    s.penButton.action = .click(.right)
    pad.feed(.settings(s))
    pad.feed(hover(0.1))
    #expect(pad.keys == [.press(brush), .release(brush)])
}

/// Nothing stays held when the tablet goes away or the pen leaves with the button down.
@Test func sideButtonLetsGoWhenThePenGoes() throws {
    var pad = Pad()
    pad.feed(hover(0, button: true))
    pad.feed(.connected(false))
    #expect(pad.keys == [.press(.click(.right)), .release(.click(.right))])

    pad = Pad()
    pad.feed(hover(0, button: true))
    pad.feed(.tablet(.pen(PenSample(time: 0.1, action: .hoverExit, position: Point(x: 1000, y: 700), sideButton: true))))
    pad.take(pad.session.confirmLeave(try #require(pad.session.tracker.pendingLeave)))
    #expect(pad.keys == [.press(.click(.right)), .release(.click(.right))])
}

@Test func modifiersAloneAreModifierOnly() {
    #expect(Shortcut(keyCode: 0x3B, modifiers: [.control], key: "").isModifierOnly)
    #expect(Shortcut(keyCode: 0x3B, modifiers: [.control], key: "").description == "⌃")
    #expect(!Shortcut.undo.isModifierOnly)
}

/// Only Done saves the area; losing the tablet mid-way saves nothing.
@Test func onlyDoneSavesTheArea() {
    var session = TabletSession(display: display)
    _ = session.handle(.connected(true))
    _ = session.handle(.tablet(.hello(hello)))
    _ = session.handle(.adjusting(true))
    #expect(session.handle(.connected(false)).savedArea == nil)
    _ = session.handle(.connected(true))
    _ = session.handle(.tablet(.hello(hello)))
    _ = session.handle(.adjusting(true))
    #expect(session.handle(.adjusting(false)).savedArea == TabletSession.SavedArea(placement: nil))
}

/// A pen held still in hover sends nothing new while the area is adjusted, and after Done it
/// still keeps fingers from counting.
@Test func penHoveringThroughAdjustingStillBlocksTaps() {
    var pad = Pad()
    pad.feed(.tablet(.pen(PenSample(time: 0, action: .hoverMove, position: Point(x: 1000, y: 700)))))
    pad.feed(.adjusting(true))
    pad.feed(.adjusting(false))
    pad.touch(frame(1, [1: (900, 800), 2: (1300, 800)], began: true))
    pad.touch(frame(1.1, [:]))
    #expect(pad.keys.isEmpty)
}

/// Raw motion goes to whoever claimed it when the touch began, and the claim is an event, so a
/// recording replays it.
@Test func claimsChooseRawMotionPerTouch() {
    var pad = Pad()
    pad.feed(.claimed(true))
    var started = false
    for f in [frame(0, [1: (900, 800), 2: (1300, 800)], began: true), frame(0.5, [1: (1000, 800), 2: (1400, 800)])] {
        let out = pad.session.handle(.tablet(.touch(f)))
        started = started || out.gesturesStarted
        pad.gestures += out.gestures
    }
    #expect(started && pad.session.recognizer.config.rawMotion)
    #expect(pad.gestures.contains { if case .transformBegan = $0 { true } else { false } })
    #expect(SessionLog.event(SessionLog.line(.claimed(true))) == .claimed(true))
}

/// A finger already on a button when the tablet connects never fires it.
@Test func buttonHeldFromBeforeTheConnectionFiresNothing() {
    var pad = Pad(settings(PadButton(label: "Flip", action: flip)))
    let at = pad.center(of: flip)
    pad.touch(frame(0, [0: at]))
    pad.touch(frame(0.1, [:]))
    #expect(pad.keys.isEmpty)
}

/// Nothing stays held down when the tablet goes away under a finger on a button.
@Test func losingTheTabletLetsGoOfHeldButtons() {
    var pad = Pad(settings(PadButton(label: "Flip", action: flip)))
    pad.touch(frame(0, [0: pad.center(of: flip)], began: true))
    pad.feed(.connected(false))
    #expect(pad.keys == [.press(flip), .release(flip)])
}

@Test func adjustingMovesTheAreaAndDoneSavesIt() {
    var pad = Pad()
    pad.feed(.adjusting(true))
    #expect(pad.shown.adjusting)
    let before = pad.shown.area
    // The default area sits at the bottom: up is the way it can go.
    pad.touch(frame(0, [0: (1000, 800)], began: true))
    pad.touch(frame(0.1, [0: (1000, 750)]))
    pad.touch(frame(0.2, [:]))
    // Not mapped until it's done, and no gestures meanwhile.
    #expect(pad.session.tracker.mapping!.area == before && pad.gestures.isEmpty)
    let done = pad.center(of: .done)
    pad.touch(frame(1, [0: done], began: true))
    pad.touch(frame(1.1, [:]))
    #expect(!pad.session.adjusting && pad.session.pad.settings.area != nil)
    #expect(pad.session.tracker.mapping!.area != before && pad.session.tracker.mapping!.area == pad.shown.area)
}

/// Starting to adjust lets go of the pen, and the pen stays away until it's done.
@Test func adjustingTakesThePenAway() {
    var pad = Pad()
    pad.feed(.tablet(.pen(PenSample(time: 0, action: .down, position: Point(x: 1000, y: 700), pressure: 0.5))))
    pad.feed(.adjusting(true))
    #expect(pad.pointer.map(\.kind) == [.enterProximity, .down(.left), .up(.left), .leaveProximity])
    pad.feed(.tablet(.pen(PenSample(time: 0.1, action: .move, position: Point(x: 1010, y: 700), pressure: 0.5))))
    #expect(pad.pointer.count == 4)
}

/// Fingers still on the area when Done is tapped belong to neither the area nor the gestures:
/// lifting them mustn't undo.
@Test func fingersLeftDownAfterDoneAreNotATap() {
    var pad = Pad()
    pad.feed(.adjusting(true))
    let done = pad.center(of: .done)
    pad.touch(frame(0, [1: (900, 800), 2: (1300, 800)], began: true))
    pad.touch(frame(0.1, [1: (900, 800), 2: (1300, 800), 0: done]))
    pad.touch(frame(0.2, [1: (900, 800), 2: (1300, 800)]))
    #expect(!pad.session.adjusting)
    pad.touch(frame(0.3, [1: (900, 800), 2: (1300, 800)]))
    pad.touch(frame(0.35, [:]))
    #expect(pad.gestures.isEmpty)
    #expect(pad.keys.isEmpty)
    // The next touch is a gesture again.
    pad.touch(frame(1, [1: (900, 800), 2: (1300, 800)], began: true))
    pad.touch(frame(1.1, [:]))
    #expect(pad.keys == [.press(.shortcut(.undo)), .release(.shortcut(.undo))])
}

/// Starting to adjust from the Mac while a finger holds a tablet button: it can't turn into Done.
@Test func adjustingUnderAHeldButtonFiresNothing() {
    var pad = Pad(settings(PadButton(label: "Flip", action: flip)))
    let at = pad.center(of: flip)
    pad.touch(frame(0, [0: at], began: true))
    pad.feed(.adjusting(true))
    pad.touch(frame(0.1, [:]))
    #expect(pad.keys == [.press(flip), .release(flip)] && pad.session.adjusting)
}

@Test func resetGoesBackToTheDefault() {
    var s = PadSettings()
    s.area = AreaPlacement(x: 0.2, y: 0.3, width: 0.4)
    var pad = Pad(s)
    pad.feed(.adjusting(true))
    let reset = pad.center(of: .reset)
    // Another finger keeps dragging while Reset lifts: the reset area doesn't move with it.
    pad.touch(frame(0, [0: reset, 1: (1000, 900)], began: true))
    pad.touch(frame(0.1, [1: (1006, 900)]))
    #expect(pad.session.pad.editor?.placement == nil && pad.shown.area == geometry.defaultArea)
}

@Test func losingTheTabletStopsAdjusting() {
    var pad = Pad()
    pad.feed(.adjusting(true))
    pad.feed(.connected(false))
    #expect(!pad.session.adjusting && pad.session.pad.settings.area == nil)
}

/// A recording replays through the session as it happened, Mac-side changes included.
@Test func recordingsReplayTheirSettingsAndAdjusting() throws {
    let s = settings(PadButton(label: "Flip", action: flip))
    let at = Pad(s).center(of: flip)
    let lines = [
        SessionLog.line(.display(display)),
        SessionLog.line(.settings(s)),
        SessionLog.line(.connected(true)),
        SessionLog.line(.tablet(.hello(hello))),
        SessionLog.line(.adjusting(true)),
        SessionLog.line(.connected(false)),
        SessionLog.line(.connected(true)),
        SessionLog.line(.tablet(.hello(hello))),
        SessionLog.line(.tablet(.touch(frame(0, [0: at], began: true)))),
        SessionLog.line(.tablet(.touch(frame(0.1, [:])))),
    ]
    var session = TabletSession()
    var input: [TabletSession.Input] = []
    var adjusted = false
    for line in lines {
        input += session.handle(try #require(SessionLog.event(line))).input
        adjusted = adjusted || session.adjusting
    }
    #expect(session.pad.settings.buttons.map(\.label) == ["Flip"])
    // Adjusting ended with the connection, so the tap reaches the button.
    #expect(adjusted && !session.adjusting)
    #expect(pressesAndReleases(input) == [.press(flip), .release(flip)])
}

// MARK: - Adjusting the area

@Test func oneFingerDragsTheArea() {
    var e = AreaEditor(geometry: geometry, placement: AreaPlacement(x: 0.1, y: 0.3, width: 0.5))
    let start = e.area
    let landed = e.process(frame(0, [0: (1000, 800)]))
    #expect(!landed)
    let moved = e.process(frame(0.1, [0: (1100, 750)]))
    #expect(moved)
    #expect(abs(e.area.minX - (start.minX + 100)) < 1e-9 && abs(e.area.minY - (start.minY - 50)) < 1e-9 && e.area.width == start.width)
    #expect(e.placement == geometry.placement(for: e.area))
}

@Test func draggingStopsAtTheButtonRow() {
    var e = AreaEditor(geometry: geometry, placement: AreaPlacement(x: 0.1, y: 0.3, width: 0.5))
    _ = e.process(frame(0, [0: (1000, 800)]))
    _ = e.process(frame(0.1, [0: (1000, 0)]))
    #expect(e.area.minY == geometry.rowHeight)
}

@Test func pinchResizesAroundTheFingers() {
    var e = AreaEditor(geometry: geometry, placement: AreaPlacement(x: 0.2, y: 0.3, width: 0.4))
    let start = e.area
    _ = e.process(frame(0, [0: (1000, 800), 1: (1200, 800)]))
    _ = e.process(frame(0.1, [0: (950, 800), 1: (1250, 800)]))
    #expect(abs(e.area.width - start.width * 1.5) < 1e-9)
    // The point between the fingers (1100, 800) stays over the same part of the area.
    let before = (1100 - start.minX) / start.width, after = (1100 - e.area.minX) / e.area.width
    #expect(abs(before - after) < 1e-9)
    #expect(abs(e.area.width / e.area.height - 16.0 / 9) < 1e-9)
}

@Test func addingAFingerDoesNotJumpTheArea() {
    var e = AreaEditor(geometry: geometry, placement: AreaPlacement(x: 0.2, y: 0.3, width: 0.4))
    _ = e.process(frame(0, [0: (1000, 800)]))
    let before = e.area
    let jumped = e.process(frame(0.1, [0: (1000, 800), 1: (1500, 900)]))
    #expect(!jumped)
    #expect(e.area == before)
}

// MARK: - Settings

@Test func emptySettingsLoadAsDefaults() throws {
    let s = try JSONDecoder().decode(PadSettings.self, from: Data("{}".utf8))
    #expect(s == PadSettings())
    #expect(s.taps == [2: .shortcut(.undo), 3: .shortcut(.redo)])
    #expect(s.penButton == PadBinding(.click(.right), hold: true))
}

@Test func settingsSurviveTheRoundTrip() throws {
    var s = PadSettings()
    s.taps = [3: .shortcut(.redo), 4: .click(.middle)]
    s.penButton = nil
    s.tipClicks = false
    s.buttons = [PadButton(label: "Flip", action: flip), PadButton(action: .click(.left))]
    s.area = AreaPlacement(x: 0.1, y: 0.2, width: 0.5)
    let decoded = try JSONDecoder().decode(PadSettings.self, from: JSONEncoder().encode(s))
    #expect(decoded == s)
    // A two-finger tap set to nothing stays nothing.
    #expect(decoded.taps[2] == nil)
    // A side button set to nothing stays nothing, rather than going back to the default.
    #expect(decoded.penButton == nil)
}

@Test func tipClicksFollowTheSettings() {
    var s = PadSettings()
    s.tipClicks = false
    var pad = Pad(s)
    pad.feed(.tablet(.pen(PenSample(time: 0, action: .down, position: Point(x: 1000, y: 700), pressure: 0.5))))
    pad.feed(.tablet(.pen(PenSample(time: 0.01, action: .up, position: Point(x: 1000, y: 700)))))
    #expect(pad.keys.isEmpty)
    // Settings carry over to the next connection.
    pad.feed(.connected(true))
    pad.feed(.tablet(.hello(hello)))
    s.tipClicks = true
    pad.feed(.settings(s))
    pad.feed(.tablet(.pen(PenSample(time: 1, action: .down, position: Point(x: 1000, y: 700), pressure: 0.5))))
    #expect(pad.keys == [.press(.click(.left))])
}

// MARK: - Wire

@Test func layoutMessage() {
    let layout = PadLayout(area: Rect(x: 0, y: 128, width: 2304, height: 1296),
                           buttons: [PadLayout.Button(action: .button(PadBinding(flip, hold: true)), title: "Flip", frame: Rect(x: 2100, y: 7, width: 190, height: 113),
                                                      target: Rect(x: 2093, y: 0, width: 211, height: 127), active: false, pressed: true)],
                           adjusting: true, caption: "Drag")
    let data = [UInt8](Wire.layout(layout))
    let length = 1 + 16 + 1 + (16 + 1 + 1 + 4) + (1 + 4)
    #expect(Array(data.prefix(3)) == [17, 0, UInt8(length)])
    #expect(data.count == 3 + length)
    #expect(data[3] == 1 && data[20] == 1)
    #expect(Array(data.suffix(11)) == [3, 4] + Array("Flip".utf8) + [4] + Array("Drag".utf8))
}

@Test func longTitlesAreCutAtACharacter() {
    let title = String(repeating: "é", count: 40)  // 80 bytes
    let layout = PadLayout(area: Rect(x: 0, y: 0, width: 1, height: 1),
                           buttons: [PadLayout.Button(action: .done, title: title, frame: Rect(x: 0, y: 0, width: 1, height: 1),
                                                      target: Rect(x: 0, y: 0, width: 1, height: 1))],
                           adjusting: true)
    let data = [UInt8](Wire.layout(layout))
    let start = 3 + 1 + 16 + 1 + 16 + 1
    let titleLength = Int(data[start])
    #expect(titleLength == 64)
    #expect(String(bytes: data[(start + 1)...].prefix(titleLength), encoding: .utf8) == String(repeating: "é", count: 32))
}

private extension PadSettings {
    static func withButtons(_ n: Int) -> PadSettings {
        var s = PadSettings()
        s.buttons = (0..<n).map { PadButton(label: "\($0)") }
        return s
    }
}
