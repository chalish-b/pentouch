import Foundation
import Testing
@testable import TabletCore

/// Replays a recording from the Android app, made while doing, in order
/// (seconds since boot):
///
/// - 35099–35135 hovering, strokes from light to hard, side-button presses while hovering and
///   during a stroke
/// - 35138–35142 two-finger tap ×3, three-finger tap ×3
/// - 35143–35150 two-finger drags (the first ends in a spread, the second briefly has a third finger)
/// - 35150–35152 pinches, 35152–35155 twists
/// - 35156–35165 strokes with the palm resting on the screen
///
/// It predates Mac-side lines in recordings, so it replays through `TabletSession` as connected
/// to a 2560×1440 display with the default settings.
struct AppSessionTests {
    var gestures: [(time: Double, gesture: Gesture)] = []
    /// Shortcuts pressed, by their key going down.
    var actions: [(time: Double, shortcut: Shortcut)] = []
    var pointer: [(time: Double, event: PointerEvent)] = []
    var session = TabletSession(display: Rect(x: 0, y: 0, width: 2560, height: 1440))

    init() throws {
        let url = try #require(Bundle.module.url(forResource: "app-session", withExtension: "txt", subdirectory: "Fixtures"))
        _ = session.handle(.connected(true))
        for line in try String(contentsOf: url, encoding: .utf8).split(separator: "\n") {
            let event = try #require(SessionLog.event(line))
            let time = switch event {
            case .tablet(.touch(let frame)): frame.time
            case .tablet(.pen(let sample)): sample.time
            default: 0.0
            }
            let out = session.handle(event)
            gestures += out.gestures.map { (time, $0) }
            for input in out.input {
                switch input {
                case .key(let e) where e.down && !e.isModifier:
                    actions.append((time, Shortcut(keyCode: e.keyCode, modifiers: e.modifiers, key: "Z")))
                case .key: break
                case .pointer(let e): pointer.append((time, e))
                }
            }
        }
    }

    func between(_ from: Double, _ to: Double) -> [Gesture] {
        gestures.filter { $0.time >= from && $0.time < to }.map(\.gesture)
    }

    @Test func tapsUndoAndRedo() {
        #expect(actions.map(\.shortcut) == [.undo, .undo, .undo, .redo, .redo, .redo])
    }

    @Test func pinchesOnlyZoom() {
        let g = between(35150, 35151.9)
        #expect(g.filter { $0 == .zoomBegan }.count == 2)
        #expect(!g.contains(.panBegan) && !g.contains(.rotateBegan))
    }

    @Test func twistsRotate() {
        #expect(between(35153.4, 35155).first == .rotateBegan)
        #expect(!between(35153.4, 35155).contains(.panBegan))
    }

    @Test func penAndPalmTriggerNoGestures() {
        #expect(between(35099, 35138).isEmpty)
        #expect(between(35155.5, 35171).isEmpty)
        #expect(!actions.contains { $0.time < 35138 || $0.time >= 35155.5 })
    }

    @Test func penStaysInProximityThroughEveryStroke() {
        let kinds = pointer.map(\.event.kind)
        #expect(kinds.filter { $0 == .enterProximity }.count == 1)
        #expect(!kinds.contains(.leaveProximity))
        #expect(kinds.filter { $0 == .down(.left) }.count == 7)
        #expect(kinds.filter { $0 == .up(.left) }.count == 7)
    }

    /// With the tip clicking, there's pressure only while the left button is down, and every
    /// press has some.
    @Test func pressureOnlyWhileTouching() {
        for (_, e) in pointer where e.pen!.pressure > 0 {
            #expect(e.buttons.contains(.left))
        }
        #expect(pointer.filter { $0.event.kind == .down(.left) }.allSatisfy { $0.event.pen!.pressure > 0 })
        #expect(pointer.map { $0.event.pen!.pressure }.max()! > 0.99)
    }

    @Test func sideButtonWorksHoveringAndDrawing() {
        let presses = pointer.filter { $0.event.kind == .down(.right) }
        #expect(presses.count == 5)
        #expect(presses.filter { $0.event.buttons.contains(.left) }.count == 2)
        #expect(pointer.filter { $0.event.kind == .up(.right) }.count == 5)
    }

    @Test func tiltLeansLeft() {
        let drawing = pointer.filter { $0.event.buttons.contains(.left) }.map { $0.event.pen! }
        #expect(drawing.map(\.tiltX).reduce(0, +) / Double(drawing.count) < -0.1)
    }

    @Test func confirmingTheLastHoverExitLeavesProximity() throws {
        var session = self.session
        let pending = try #require(session.tracker.pendingLeave)
        #expect(pointerEvents(session.confirmLeave(pending).input).map(\.kind) == [.leaveProximity])
        #expect(session.confirmLeave(pending).input.isEmpty)
    }
}

// MARK: - Touch frames

/// Android gives a new finger the lowest free pointer id, so in a staggered three-finger tap the
/// third finger reuses the first one's id. It still counts as a new finger landing.
@Test func staggeredTapWithReusedIdDoesNothing() {
    var r = GestureRecognizer()
    var out: [Gesture] = []
    func frame(_ t: Double, _ fingers: [Int: (Double, Double)], began: Bool = false) {
        out += r.process(TouchFrame(time: t, fingers: fingers.map { Finger(id: $0.key, position: Point(x: $0.value.0, y: $0.value.1)) },
                                    watchedFromStart: began))
    }
    frame(0.00, [0: (100, 100)], began: true)
    frame(0.01, [0: (100, 100), 1: (300, 100)])
    frame(0.05, [1: (300, 100)])
    frame(0.06, [0: (500, 100), 1: (300, 100)])
    frame(0.10, [:])
    #expect(out.isEmpty)
}

@Test func sessionFirstSeenMidwayIsIgnored() {
    var r = GestureRecognizer()
    let fingers = [Finger(id: 0, position: Point(x: 100, y: 100)), Finger(id: 1, position: Point(x: 300, y: 100))]
    var out = r.process(TouchFrame(time: 0, fingers: fingers, watchedFromStart: false))
    out += r.process(TouchFrame(time: 0.08, fingers: []))
    #expect(out.isEmpty)
    out += r.process(TouchFrame(time: 1, fingers: fingers, watchedFromStart: true))
    out += r.process(TouchFrame(time: 1.08, fingers: []))
    #expect(out == [.tap(fingers: 2)])
}

@Test func canceledTouchIsNotATap() {
    var r = GestureRecognizer()
    let fingers = [Finger(id: 0, position: Point(x: 100, y: 100)), Finger(id: 1, position: Point(x: 300, y: 100))]
    var out = r.process(TouchFrame(time: 0, fingers: fingers))
    out += r.process(TouchFrame(time: 0.08, fingers: [], canceled: true))
    #expect(out.isEmpty)
}

// MARK: - Pen

private func sample(_ t: Double, _ action: PenAction, x: Double = 1152, y: Double = 720, pressure: Double = 0,
                    button: Bool = false, eraser: Bool = false) -> PenSample {
    PenSample(time: t, action: action, position: Point(x: x, y: y), pressure: pressure, tilt: 0.3, orientation: 2,
              sideButton: button, eraser: eraser)
}

private var tablet: PenTracker {
    PenTracker(mapping: appMapping(TabletHello(width: 2304, height: 1440, xdpi: 249, ydpi: 249)))
}

@Test func penWithoutMappingDoesNothing() {
    var t = PenTracker()
    #expect(t.process(sample(0, .hoverEnter)).isEmpty)
}

@Test func penDownWithoutHoverEntersProximityFirst() {
    var t = tablet
    #expect(t.process(sample(0, .down, pressure: 0.5)).map(\.kind) == [.enterProximity, .touchDown])
}

@Test func cancelLiftsAndLeaves() {
    var t = tablet
    _ = t.process(sample(0, .down, pressure: 0.5, button: true))
    #expect(t.process(sample(0.01, .cancel)).map(\.kind) == [.buttonUp, .touchUp, .leaveProximity])
}

@Test func finishReleasesEverything() {
    var t = tablet
    _ = t.process(sample(0, .down, pressure: 0.5))
    _ = t.process(sample(0.01, .move, pressure: 0.6, button: true))
    let out = t.finish()
    #expect(out.map(\.kind) == [.touchUp, .buttonUp, .leaveProximity])
    #expect(out.allSatisfy { $0.pressure == 0 })
    #expect(t.finish().isEmpty)
}

@Test func lateConfirmationOfAnEarlierExitDoesNothing() throws {
    var t = tablet
    _ = t.process(sample(0, .hoverEnter))
    _ = t.process(sample(0.1, .hoverExit))
    let first = try #require(t.pendingLeave)
    _ = t.process(sample(0.1, .down, pressure: 0.3))
    _ = t.process(sample(0.2, .up))
    _ = t.process(sample(0.3, .hoverExit))
    #expect(t.leaveIfStillAway(first).isEmpty)
    #expect(t.leaveIfStillAway(try #require(t.pendingLeave)).map(\.kind) == [.leaveProximity])
}

/// A quick lift can take the pen straight out of range, with no hover in between.
@Test func liftWithoutHoverLeavesOnceConfirmed() throws {
    var t = tablet
    _ = t.process(sample(0, .down, pressure: 0.5))
    #expect(t.process(sample(0.01, .up)).map(\.kind) == [.touchUp])
    #expect(t.leaveIfStillAway(try #require(t.pendingLeave)).map(\.kind) == [.leaveProximity])
}

@Test func hoverAfterALiftKeepsThePenInProximity() throws {
    var t = tablet
    _ = t.process(sample(0, .down, pressure: 0.5))
    _ = t.process(sample(0.01, .up))
    let pending = try #require(t.pendingLeave)
    #expect(t.process(sample(0.01, .hoverEnter)).map(\.kind) == [.move])
    #expect(t.leaveIfStillAway(pending).isEmpty)
}

@Test func penLeftHoveringDoesNotOutliveTheConnection() {
    var r = GestureRecognizer()
    _ = r.pen(inRange: true)
    _ = r.finish()
    // The pen never reported leaving, but the next connection starts with it out of range.
    let fingers = [Finger(id: 0, position: Point(x: 100, y: 100)), Finger(id: 1, position: Point(x: 300, y: 100))]
    var out = r.process(TouchFrame(time: 5, fingers: fingers))
    out += r.process(TouchFrame(time: 5.08, fingers: []))
    #expect(out == [.tap(fingers: 2)])
}

@Test func emptyTabletOrDisplayHasNoMapping() {
    let display = Rect(x: 0, y: 0, width: 2560, height: 1440)
    #expect(PadGeometry(tablet: TabletHello(width: 0, height: 1440, xdpi: 249, ydpi: 249), display: display) == nil)
    #expect(PadGeometry(tablet: TabletHello(width: 2304, height: 1440, xdpi: 249, ydpi: 249), display: Rect(x: 0, y: 0, width: 0, height: 0)) == nil)
    #expect(AreaMapping(area: Rect(x: 0, y: 0, width: 0, height: 100), display: display) == nil)
}

@Test func flippingToTheEraserReentersAsANewTool() {
    var t = tablet
    _ = t.process(sample(0, .hoverEnter))
    let out = t.process(sample(0.1, .hoverMove, eraser: true))
    #expect(out.map(\.kind) == [.leaveProximity, .enterProximity, .move])
    #expect(out.last?.eraser == true)
}

// MARK: - Mapping

@Test func mapsTheAreaOntoTheDisplay() {
    let m = AreaMapping(area: Rect(x: 0, y: 72, width: 2304, height: 1296), display: Rect(x: 100, y: 0, width: 2560, height: 1440))!
    #expect(m.screen(Point(x: 1152, y: 720)) == Point(x: 100 + 1280, y: 720))
    // Outside the band sticks to the display's edge, just inside it.
    let corner = m.screen(Point(x: 2400, y: -50))
    #expect(corner.y == 0 && corner.x < 2660 && corner.x > 2659)
}

@Test func squareDisplayGetsTheFullHeightBelowTheButtons() {
    let g = PadGeometry(tablet: TabletHello(width: 2304, height: 1440, xdpi: 249, ydpi: 249), display: Rect(x: 0, y: 0, width: 1440, height: 1440))!
    let area = g.defaultArea
    #expect(abs(area.minY - g.rowHeight) < 1e-9 && area.maxY == 1440 && area.width == area.height)
    #expect(abs(area.minX + area.width / 2 - 1152) < 1e-9)
}

/// Where the app maps a tablet with nothing adjusted, onto a 2560×1440 display.
func appMapping(_ hello: TabletHello, display: Rect = Rect(x: 0, y: 0, width: 2560, height: 1440)) -> AreaMapping {
    AreaMapping(area: PadGeometry(tablet: hello, display: display)!.defaultArea, display: display)!
}

// MARK: - Wire

@Test func decodesMessagesSplitAcrossReads() throws {
    var bytes: [UInt8] = []
    func message(_ type: UInt8, _ payload: [UInt8]) {
        bytes += [type, UInt8(payload.count >> 8), UInt8(payload.count & 0xff)] + payload
    }
    func f32(_ v: Float) -> [UInt8] { withUnsafeBytes(of: v.bitPattern.bigEndian, Array.init) }
    func i64(_ v: Int64) -> [UInt8] { withUnsafeBytes(of: v.bigEndian, Array.init) }
    message(1, [0, 1, 0x09, 0x00, 0x05, 0xa0] + f32(249) + f32(249))
    message(99, [1, 2, 3])  // unknown: skipped
    message(2, i64(1_500_000_000) + [3, 2] + [4] + f32(10) + f32(20) + [7] + f32(30) + f32(40))
    message(3, i64(2_000_000_000) + [3] + f32(1) + f32(2) + f32(0.5) + f32(0.3) + f32(-1) + [1, 2] + [0xee])  // extra byte: ignored

    var decoder = WireDecoder()
    var messages: [TabletMessage] = []
    for chunk in stride(from: 0, to: bytes.count, by: 5) {
        decoder.append(Data(bytes[chunk..<min(chunk + 5, bytes.count)]))
        while let m = try decoder.next() { messages.append(m) }
    }
    #expect(messages == [
        .hello(TabletHello(version: 1, width: 2304, height: 1440, xdpi: 249, ydpi: 249)),
        .touch(TouchFrame(time: 1.5, fingers: [Finger(id: 4, position: Point(x: 10, y: 20)), Finger(id: 7, position: Point(x: 30, y: 40))],
                          watchedFromStart: true, canceled: true)),
        .pen(PenSample(time: 2, action: .down, position: Point(x: 1, y: 2), pressure: 0.5, tilt: Double(Float(0.3)),
                       orientation: -1, sideButton: true, eraser: true)),
    ])
}

@Test func sessionLogRoundTrips() {
    let lines = [
        "hello v1 2304x1440 dpi 249/249",
        "pen 35099.3511 a=1 1377.0,557.8 p=0.000 tilt=0.37 ori=2.23 b=1 tool=1",
        "touch 35138.3500 flags=1 0:1210.0,733.5 1:1502.0,690.0",
    ]
    for line in lines {
        #expect(SessionLog.parse(line).map(SessionLog.line) == line)
    }
}

/// A session connected to a 2304×1440 tablet on a 2560×1440 display, for following the pen through it.
private struct PenSession {
    var session: TabletSession

    init(_ settings: PadSettings = PadSettings()) {
        session = TabletSession(settings: settings, display: Rect(x: 0, y: 0, width: 2560, height: 1440))
        _ = session.handle(.connected(true))
        _ = session.handle(.tablet(.hello(TabletHello(width: 2304, height: 1440, xdpi: 249, ydpi: 249))))
    }

    mutating func pen(_ sample: PenSample) -> [PointerEvent] {
        pointerEvents(session.handle(.tablet(.pen(sample))).input)
    }

    mutating func settings(_ settings: PadSettings) {
        _ = session.handle(.settings(settings))
    }
}

/// Double taps on folders in Finder and some single taps, in two rounds (recorded with the Android
/// app). A pen's second tap lands up to about half a millimetre from the first. In the second
/// round, one double tap had a third tap, one was too slow to count (two single taps), and one
/// landed 6 screen points apart, which a mouse-sized tolerance missed.
@Test func doubleTapsCountAsDoubleClicks() throws {
    let url = try #require(Bundle.module.url(forResource: "double-taps", withExtension: "txt", subdirectory: "Fixtures"))
    var session = TabletSession(display: Rect(x: 0, y: 0, width: 2560, height: 1440))
    _ = session.handle(.connected(true))
    var clicks: [Int] = []
    for line in try String(contentsOf: url, encoding: .utf8).split(separator: "\n") {
        let out = session.handle(try #require(SessionLog.event(line)))
        clicks += pointerEvents(out.input).filter { $0.kind == .down(.left) }.map(\.clicks)
    }
    #expect(clicks == [1, 2, 1, 2, 1, 2, 1, 2, 1, 2, 1, 2, 1, 2, 1, 1, 1, 1, 1]  // first round
                    + [1, 2, 3, 1, 2, 1, 1, 1, 2, 1, 2, 1, 2, 1, 2, 1, 2, 3])
}

@Test func strokeKeepsItsClickCountUntilLifted() {
    var p = PenSession()
    _ = p.pen(sample(0, .down, pressure: 0.5))
    let drag = p.pen(sample(0.01, .move, x: 1200, pressure: 0.5))
    let up = p.pen(sample(0.02, .up, x: 1200))
    #expect(drag.map(\.kind) == [.drag(.left)] && drag.map(\.clicks) == [1])
    #expect(up.map(\.kind) == [.up(.left)] && up.map(\.clicks) == [1])
    #expect(p.pen(sample(0.03, .hoverMove, x: 1200)).map(\.clicks) == [0])
}

/// A tap right after a stroke, near where the stroke began, is a single click: only taps start
/// double taps. The same goes for a contact the tablet cancelled.
@Test func strokesAndCancelledContactsDontStartDoubleTaps() {
    var p = PenSession()
    _ = p.pen(sample(0, .down, pressure: 0.5))
    _ = p.pen(sample(0.05, .move, x: 1200, pressure: 0.5))
    _ = p.pen(sample(0.10, .up, x: 1200))
    #expect(p.pen(sample(0.30, .down, x: 1160, pressure: 0.5)).map(\.clicks) == [1])
    _ = p.pen(sample(0.32, .cancel, x: 1160))
    #expect(p.pen(sample(0.40, .down, x: 1160, pressure: 0.5)).map(\.clicks) == [0, 1])  // back in range, then down
    _ = p.pen(sample(0.43, .up, x: 1160))
    #expect(p.pen(sample(0.55, .down, x: 1161, pressure: 0.5)).map(\.clicks) == [2])
}

/// With tip clicks off, the tip only moves the pointer, but with its pressure: a mouse button the
/// side button holds draws with it, as a resting pen does.
@Test func tipWithoutClicksMovesWithItsPressure() {
    var s = PadSettings()
    s.tipClicks = false
    s.penButton = .click(.left)
    var p = PenSession(s)
    var out = p.pen(sample(0, .hoverEnter))
    out += p.pen(sample(0.02, .down, pressure: 0.5))
    out += p.pen(sample(0.03, .move, x: 1200, pressure: 0.6, button: true))
    out += p.pen(sample(0.04, .move, x: 1210, pressure: 0.7, button: true))
    out += p.pen(sample(0.05, .move, x: 1220, pressure: 0.6))
    out += p.pen(sample(0.06, .up, x: 1220))
    // Letting go of the button moves the stroke to where the pen is first, so it ends there.
    #expect(out.map(\.kind) == [.enterProximity, .move, .move, .down(.left), .drag(.left), .drag(.left), .up(.left), .move])
    #expect(out.map { $0.pen!.pressure } == [0, 0, 0.5, 0.6, 0.7, 0.6, 0.6, 0])
    #expect(out[5].location != out[4].location)
}

/// What the tip presses is chosen as it touches, as for any binding: changing the setting
/// mid-contact waits for the next one, either way.
@Test func tipClicksChangeAtTheNextContact() {
    var s = PadSettings()
    s.tipClicks = false
    var p = PenSession(s)
    _ = p.pen(sample(0, .down, pressure: 0.5))
    s.tipClicks = true
    p.settings(s)
    #expect(p.pen(sample(0.01, .move, x: 1200, pressure: 0.5)).map(\.kind) == [.move])
    _ = p.pen(sample(0.02, .up, x: 1200))
    #expect(p.pen(sample(0.03, .down, x: 1200, pressure: 0.5)).map(\.kind) == [.down(.left)])
    s.tipClicks = false
    p.settings(s)
    #expect(p.pen(sample(0.04, .move, x: 1210, pressure: 0.5)).map(\.kind) == [.drag(.left)])
    #expect(p.pen(sample(0.05, .up, x: 1210)).map(\.kind) == [.up(.left)])
}

/// A tap is a press and a release, with nothing between, and a lift after moving ends the stroke
/// where the pen is first.
@Test func liftsMoveOnlyIfThePenMoved() {
    var p = PenSession()
    var tap = p.pen(sample(0, .down, pressure: 0.5))
    tap += p.pen(sample(0.05, .up))
    #expect(tap.map(\.kind) == [.enterProximity, .down(.left), .up(.left)])
    _ = p.pen(sample(1, .down, pressure: 0.5))
    _ = p.pen(sample(1.05, .move, x: 1200, pressure: 0.5))
    let lift = p.pen(sample(1.1, .up, x: 1210))
    #expect(lift.map(\.kind) == [.drag(.left), .up(.left)])
    #expect(lift.map(\.location) == [lift[1].location, lift[1].location])
}

/// A side button on Left Click double-clicks like a mouse.
@Test func sideButtonDoubleClicks() {
    var s = PadSettings()
    s.penButton = .click(.left)
    var p = PenSession(s)
    var out = p.pen(sample(0, .hoverMove))
    for t in [0.1, 0.3] {
        out += p.pen(sample(t, .hoverMove, button: true))
        out += p.pen(sample(t + 0.05, .hoverMove))
    }
    #expect(out.filter { $0.kind == .down(.left) }.map(\.clicks) == [1, 2])
    #expect(out.filter { $0.kind == .up(.left) }.map(\.clicks) == [1, 2])
}

/// A press that ended because the pen went away, not because the button was let go of, can't
/// start a double click.
@Test func cancelledSideButtonPressIsNotAClick() {
    var s = PadSettings()
    s.penButton = .click(.left)
    var p = PenSession(s)
    var out = p.pen(sample(0, .hoverMove, button: true))
    out += p.pen(sample(0.05, .cancel, button: true))
    out += p.pen(sample(0.1, .hoverMove, button: true))
    #expect(out.filter { $0.kind == .down(.left) }.map(\.clicks) == [1, 1])
}

/// The tip and the side button both on Left Click hold one button, as a real one: it goes down
/// with the first, stays down through the side button's press and release mid-stroke, and comes up
/// with the last.
@Test func twoInputsOnOneButtonHoldItLikeOne() {
    var s = PadSettings()
    s.penButton = .click(.left)
    var p = PenSession(s)
    var out = p.pen(sample(0, .down, pressure: 0.5))
    out += p.pen(sample(0.1, .move, pressure: 0.5, button: true))
    out += p.pen(sample(0.2, .move, pressure: 0.5))
    out += p.pen(sample(0.3, .move, x: 1200, pressure: 0.5))
    out += p.pen(sample(0.4, .up, x: 1200))
    #expect(out.map(\.kind) == [.enterProximity, .down(.left), .drag(.left), .drag(.left), .drag(.left), .up(.left)])
    #expect(out.last?.buttons == [])
}

/// One button handed between the tip and the side button in one sample stays down: no release
/// and press, which would make a double click.
@Test func handingAButtonOverKeepsItDown() {
    var s = PadSettings()
    s.penButton = .click(.left)
    var p = PenSession(s)
    var out = p.pen(sample(0, .hoverMove, button: true))
    out += p.pen(sample(0.1, .down, pressure: 0.5))
    out += p.pen(sample(0.2, .up, button: true))
    out += p.pen(sample(0.3, .hoverMove))
    #expect(out.filter { if case .down = $0.kind { true } else { false } }.count == 1)
    #expect(out.filter { if case .up = $0.kind { true } else { false } }.count == 1)
    #expect(out.last?.kind == .up(.left))
}

/// A modifier on the side button is down before the tip clicks, when both go down in one sample.
@Test func sideButtonModifierComesBeforeTheTipsClick() {
    var s = PadSettings()
    s.penButton = .shortcut(Shortcut(keyCode: 0x37, modifiers: [.command], key: ""))
    var p = PenSession(s)
    _ = p.pen(sample(0, .hoverMove))
    let out = p.session.handle(.tablet(.pen(sample(0.1, .down, pressure: 0.5, button: true)))).input
    #expect(out.count == 3)
    if case .key(let cmd) = out[0], case .pointer(let move) = out[1], case .pointer(let click) = out[2] {
        #expect(cmd.keyCode == 0x37 && cmd.down && move.modifiers == [.command])
        #expect(click.kind == .down(.left) && click.modifiers == [.command])
    } else {
        Issue.record("expected Cmd down, a move, then the click: \(out)")
    }
}

/// The side button's shortcut goes down before the pen's move in that sample, and up before it,
/// so the move carries what's held after the sample. A move without Cmd landing after Cmd and Z
/// makes Krita forget the Z.
@Test func sideButtonShortcutChangesBeforeThePenMoves() {
    var s = PadSettings()
    s.penButton = .shortcut(.undo)
    var p = PenSession(s)
    _ = p.pen(sample(0, .hoverMove))
    let down = p.session.handle(.tablet(.pen(sample(0.1, .hoverMove, button: true)))).input
    guard down.count == 3, case .key(let cmd) = down[0], case .key(let z) = down[1], case .pointer(let move) = down[2] else {
        Issue.record("expected Cmd down, Z down, then the move: \(down)")
        return
    }
    #expect(cmd.keyCode == 0x37 && z.keyCode == 0x06 && z.down && move.kind == .move && move.modifiers == [.command])
    let up = p.session.handle(.tablet(.pen(sample(0.2, .hoverMove)))).input
    guard up.count == 3, case .key(let zUp) = up[0], case .key(let cmdUp) = up[1], case .pointer(let after) = up[2] else {
        Issue.record("expected Z up, Cmd up, then the move: \(up)")
        return
    }
    #expect(!zUp.down && !cmdUp.down && cmdUp.keyCode == 0x37 && after.modifiers.isEmpty)
}

/// Letting go of a modifier on the side button as the tip touches down, in one sample, lets go of
/// it before the click: a tap, not a Control-click.
@Test func sideButtonModifierComesUpBeforeTheTipsClick() {
    var s = PadSettings()
    s.penButton = .shortcut(Shortcut(keyCode: 0x3B, modifiers: [.control], key: ""))
    var p = PenSession(s)
    _ = p.pen(sample(0, .hoverMove, button: true))
    let out = p.session.handle(.tablet(.pen(sample(0.1, .down, pressure: 0.5)))).input
    guard out.count >= 2, case .key(let ctrl) = out[0], case .pointer(let click) = out[1] else {
        Issue.record("expected Control up, then the click: \(out)")
        return
    }
    #expect(ctrl.keyCode == 0x3B && !ctrl.down && click.kind == .down(.left) && click.modifiers.isEmpty)
}

/// Lifting the tip in place while the side button still holds the click still tells apps the
/// pressure is gone.
@Test func liftUnderAHeldButtonStillMoves() {
    var s = PadSettings()
    s.penButton = .click(.left)
    var p = PenSession(s)
    _ = p.pen(sample(0, .down, pressure: 0.5, button: true))
    let lift = p.pen(sample(0.1, .up, button: true))
    #expect(lift.map(\.kind) == [.drag(.left)] && lift.first?.pen?.pressure == 0)
}

/// Mouse events carry the modifiers bindings hold, as a mouse's do with keys held.
@Test func mouseEventsCarryHeldModifiers() {
    var s = PadSettings()
    s.penButton = .shortcut(Shortcut(keyCode: 0x37, modifiers: [.command], key: ""))
    var p = PenSession(s)
    _ = p.pen(sample(0, .hoverMove, button: true))
    let drawn = p.pen(sample(0.1, .down, pressure: 0.5, button: true)) + p.pen(sample(0.2, .move, x: 1200, pressure: 0.5, button: true))
    #expect(drawn.map(\.kind) == [.down(.left), .drag(.left)])
    #expect(drawn.allSatisfy { $0.modifiers == [.command] })
    _ = p.pen(sample(0.3, .move, x: 1200, pressure: 0.5))
    #expect(p.pen(sample(0.4, .move, x: 1210, pressure: 0.5)).allSatisfy { $0.modifiers.isEmpty })
}

// MARK: - Keyboard

/// A held key repeats until it comes up, with the modifiers held; modifiers alone never do.
@Test func heldKeyRepeats() throws {
    var k = Keyboard()
    _ = k.press(Shortcut(keyCode: 0x38, modifiers: [.shift], key: ""))
    #expect(k.repeatID == nil)
    _ = k.press(.undo)
    let id = try #require(k.repeatID)
    let e = try #require(k.repeatKey(id))
    #expect(e.keyCode == 0x06 && e.down && e.isRepeat && e.modifiers == [.command, .shift])
    _ = k.release(.undo)
    #expect(k.repeatID == nil && k.repeatKey(id) == nil)
}

/// Only the last key pressed repeats, and when it comes up, an older one still held doesn't take
/// over, as on a keyboard.
@Test func onlyTheLastKeyRepeats() throws {
    var k = Keyboard()
    let b = Shortcut(keyCode: 0x0B, modifiers: [], key: "B")
    _ = k.press(b)
    let first = try #require(k.repeatID)
    _ = k.press(.undo)
    let last = try #require(k.repeatID)
    #expect(k.repeatKey(first) == nil && k.repeatKey(last)?.keyCode == 0x06)
    _ = k.release(.undo)
    #expect(k.repeatID == nil)
}

/// The side button holding a shortcut asks for repeats, a tap doesn't, and repeats stop when the
/// button lets go.
@Test func sideButtonShortcutRepeatsWhileHeld() throws {
    var s = PadSettings()
    s.penButton = .shortcut(.undo)
    s.taps[2] = .shortcut(.redo)
    var p = PenSession(s)
    _ = p.pen(sample(0, .hoverMove))
    let down = p.session.handle(.tablet(.pen(sample(0.1, .hoverMove, button: true))))
    let id = try #require(down.keyRepeat)
    let first = p.session.repeatKey(id)
    #expect(first.keyRepeat == id)
    #expect(first.input == [.key(KeyEvent(keyCode: 0x06, down: true, isModifier: false, modifiers: [.command], isRepeat: true))])
    #expect(p.session.handle(.tablet(.pen(sample(0.2, .hoverMove)))).keyRepeat == nil)
    let after = p.session.repeatKey(id)
    #expect(after.input.isEmpty && after.keyRepeat == nil)
}

/// Two bindings sharing Shift: the one still held keeps it down.
@Test func sharedModifierStaysDownUntilTheLastLetsGo() {
    var k = Keyboard()
    let shift = Shortcut(keyCode: 0x38, modifiers: [.shift], key: "")
    #expect(k.press(shift).map(\.keyCode) == [0x38])
    let redo = k.press(.redo) + k.release(.redo)
    #expect(redo.map(\.keyCode) == [0x37, 0x06, 0x06, 0x37])
    #expect(redo.map(\.down) == [true, true, false, false])
    #expect(redo[1].modifiers == [.command, .shift] && k.modifiers == [.shift])
    #expect(k.release(shift).map(\.keyCode) == [0x38] && k.modifiers.isEmpty)
}

/// The same shortcut held twice does it twice, and stays down until the last lets go.
@Test func sameShortcutTwiceIsOneKey() {
    var k = Keyboard()
    #expect(k.press(.undo).count == 2)
    #expect(k.press(.undo).map(\.keyCode) == [0x06])
    #expect(k.press(.undo).map(\.keyCode) == [0x06] && k.release(.undo).isEmpty)
    #expect(k.release(.undo).isEmpty)
    #expect(k.release(.undo).map(\.keyCode) == [0x06, 0x37])
    #expect(k.release(.undo).isEmpty)
}

// MARK: - Raw motion

private func rawMotion() -> GestureRecognizer {
    var config = GestureConfig()
    config.rawMotion = true
    return GestureRecognizer(config: config)
}

private func pair(_ t: Double, _ a: (Double, Double), _ b: (Double, Double), began: Bool = false) -> TouchFrame {
    TouchFrame(time: t, fingers: [Finger(id: 0, position: Point(x: a.0, y: a.1)), Finger(id: 1, position: Point(x: b.0, y: b.1))],
               watchedFromStart: began)
}

/// A pinch that also drifts and twists: once it can't be a tap, one transform a frame carries all
/// of it, starting from where the fingers landed, so nothing before the start is lost.
@Test func rawMotionFollowsEveryMotionFromWhereTheFingersLanded() throws {
    var r = rawMotion()
    var out = r.process(pair(0, (1000, 700), (1200, 700), began: true))
    for step in 1...20 {
        let d = Double(step)
        out += r.process(pair(d * 0.01, (1000 - d * 4, 700 + d), (1200 + d * 4, 700 + d * 3)))
    }
    out += r.process(TouchFrame(time: 0.3, fingers: []))

    #expect(out.first == .transformBegan(at: Point(x: 1100, y: 700)))
    #expect(out.last == .transformEnded)
    let transforms = out.compactMap { if case .transform(let t) = $0 { t } else { nil } }
    #expect(transforms.count == out.count - 2)
    // Chained, they add up to the whole movement since the fingers landed.
    let whole = transforms.dropFirst().reduce(transforms[0]) { $0.followed(by: $1) }
    #expect(whole.from == Point(x: 1100, y: 700))
    #expect(abs(whole.to.x - 1100) < 1e-9 && abs(whole.to.y - 740) < 1e-9)
    #expect(abs(whole.scale - hypot(360, 40) / 200) < 1e-9)
    #expect(abs(whole.degrees - atan2(40, 360) * 180 / .pi) < 1e-9)
    #expect(!out.contains(.tap(fingers: 2)))
}

/// A small twist (10° with the fingers 200 px apart moves each finger about 17 px) still turns the
/// content: past the time a tap can take, the fingers are a gesture whatever they did.
@Test func rawMotionKeepsSmallTwists() {
    var r = rawMotion()
    var out = r.process(pair(0, (1000, 700), (1200, 700), began: true))
    for step in 1...40 {
        let a = Double(step) / 40 * 10 * .pi / 180
        out += r.process(pair(Double(step) * 0.01, (1100 - 100 * cos(a), 700 - 100 * sin(a)), (1100 + 100 * cos(a), 700 + 100 * sin(a))))
    }
    let degrees = out.reduce(0.0) { if case .transform(let t) = $1 { $0 + t.degrees } else { $0 } }
    #expect(abs(degrees - 10) < 1e-9)
}

/// A quick twist with the fingers close together: each finger moves just under the tap limit and
/// it's over before a tap would be, but the pair clearly turned, so it's a twist and not an undo.
@Test func rawMotionQuickTwistIsNotATap() {
    var r = rawMotion()
    var out = r.process(pair(0, (1050, 700), (1150, 700), began: true))
    for step in 1...10 {
        let a = Double(step) / 10 * 34.8 * .pi / 180
        out += r.process(pair(Double(step) * 0.025, (1100 - 50 * cos(a), 700 - 50 * sin(a)), (1100 + 50 * cos(a), 700 + 50 * sin(a))))
    }
    out += r.process(TouchFrame(time: 0.26, fingers: []))
    #expect(!out.contains(.tap(fingers: 2)))
    let degrees = out.reduce(0.0) { if case .transform(let t) = $1 { $0 + t.degrees } else { $0 } }
    #expect(abs(degrees - 34.8) < 1e-9)
}

/// Swapping a finger mid-gesture ends one transform and starts the next at the new pair, so the
/// content doesn't jump by the distance between the two pairs.
@Test func rawMotionRestartsWhenAFingerIsSwapped() {
    var r = rawMotion()
    var out = r.process(pair(0, (1000, 700), (1200, 700), began: true))
    out += r.process(pair(0.4, (1050, 700), (1250, 700)))
    out += r.process(TouchFrame(time: 0.45, fingers: [Finger(id: 1, position: Point(x: 1250, y: 700))]))
    out += r.process(TouchFrame(time: 0.5, fingers: [Finger(id: 1, position: Point(x: 1250, y: 700)), Finger(id: 2, position: Point(x: 1550, y: 700))]))
    out += r.process(TouchFrame(time: 0.55, fingers: [Finger(id: 1, position: Point(x: 1260, y: 700)), Finger(id: 2, position: Point(x: 1560, y: 700))]))
    let kinds = out.map { g -> String in
        switch g {
        case .transformBegan(let p): "begin \(Int(p.x))"
        case .transform(let t): "move \(Int(t.from.x))→\(Int(t.to.x))"
        case .transformEnded: "end"
        default: "other"
        }
    }
    #expect(kinds == ["begin 1100", "move 1100→1150", "end", "begin 1400", "move 1400→1410"])
}

/// The mode is set when a touch session starts: changing it mid-session changes nothing.
@Test func rawMotionIsChosenPerSession() {
    var r = GestureRecognizer()
    var out = r.process(pair(0, (1000, 700), (1200, 700), began: true))
    r.config.rawMotion = true
    for step in 1...20 { out += r.process(pair(Double(step) * 0.01, (1000 - Double(step) * 6, 700), (1200 + Double(step) * 6, 700))) }
    out += r.process(TouchFrame(time: 0.3, fingers: []))
    #expect(out.contains(.zoomBegan))
    #expect(!out.contains { if case .transformBegan = $0 { true } else { false } })
}

// MARK: - Gesture clients

@Test func gestureClientMessages() throws {
    func object(_ data: Data) throws -> [String: Any] {
        #expect(data.last == 0x0a)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
    #expect(try object(GestureClientWire.begin(at: Point(x: 10, y: 20))) as NSDictionary == ["t": "begin", "x": 10, "y": 20])
    let move = try object(GestureClientWire.move(Transform(from: Point(x: 1, y: 2), to: Point(x: 3, y: 4), scale: 1.5, degrees: -2)))
    #expect(move as NSDictionary == ["t": "move", "fx": 1, "fy": 2, "tx": 3, "ty": 4, "s": 1.5, "r": -2])
    #expect(try object(GestureClientWire.end) as NSDictionary == ["t": "end"])
    #expect(GestureClientWire.claim(in: Data(#"{"t":"claim","on":true}"#.utf8)) == true)
    #expect(GestureClientWire.claim(in: Data(#"{"t":"claim","on":false}"#.utf8)) == false)
    #expect(GestureClientWire.claim(in: Data(#"{"t":"hello"}"#.utf8)) == nil)
    #expect(GestureClientWire.claim(in: Data("garbage".utf8)) == nil)
}

@Test func unclampedScreenPointsContinuePastTheArea() {
    let m = appMapping(TabletHello(width: 2304, height: 1440, xdpi: 249, ydpi: 249))
    #expect(m.screen(Point(x: 1152, y: 30)).y == 0)
    #expect(m.unclampedScreen(Point(x: 1152, y: 30)).y < 0)
}

@Test func rawMotionStillTaps() {
    var r = rawMotion()
    var out = r.process(pair(0, (1000, 700), (1200, 700), began: true))
    out += r.process(pair(0.03, (1003, 701), (1201, 702)))
    out += r.process(TouchFrame(time: 0.08, fingers: []))
    #expect(out == [.tap(fingers: 2)])
}

/// The Android recording replayed as raw motion: taps and palms behave the same.
@Test func rawMotionKeepsTapsAndPalmRejection() throws {
    let url = try #require(Bundle.module.url(forResource: "app-session", withExtension: "txt", subdirectory: "Fixtures"))
    var r = rawMotion()
    var gestures: [(Double, Gesture)] = []
    for line in try String(contentsOf: url, encoding: .utf8).split(separator: "\n") {
        switch SessionLog.parse(line) {
        case .touch(let frame): gestures += r.process(frame).map { (frame.time, $0) }
        case .pen(let sample): gestures += r.pen(inRange: sample.inRange).map { (sample.time, $0) }
        default: break
        }
    }
    #expect(gestures.compactMap { if case .tap(let n) = $0.1 { n } else { nil } } == [2, 2, 2, 3, 3, 3])
    #expect(!gestures.contains { $0.0 >= 35155.5 })
}

/// Replays a recording of undoing straight after a stroke (seconds since boot):
///
/// - 44309–44323 ×10 at a natural pace: stroke, lift, two-finger tap. The fingers land 120–190 ms
///   after the pen leaves hover range.
/// - 44324–44332 ×11 as fast as possible. Only 2 taps reach the app, 6 and 26 ms after the pen
///   leaves; the rest landed while it still hovered, and Samsung never delivers those.
/// - 44336–44345 ×5 waiting about half a second before tapping. A palm brush lands first, and
///   Android withdraws it.
/// - 44345–44368 strokes ended by lifting the pen and hand together carelessly, without tapping.
///   Another palm brush lands and is withdrawn. At 44357.86, 490 ms after the pen left, two
///   contacts of uncertain origin land together for 65 ms; they look like a deliberate tap, so
///   they count as one, as they did with the old 300 ms wait after the pen.
///
/// Every tap counts the moment the pen is out of range, in both trackpad and raw motion modes.
@Test(arguments: [false, true]) func tapsRightAfterThePenLeavesCount(raw: Bool) throws {
    let url = try #require(Bundle.module.url(forResource: "undo-after-lift", withExtension: "txt", subdirectory: "Fixtures"))
    var r = GestureRecognizer()
    r.config.rawMotion = raw
    var taps: [Double] = []
    var other: [Gesture] = []
    for line in try String(contentsOf: url, encoding: .utf8).split(separator: "\n") {
        var out: [(Double, Gesture)] = []
        switch SessionLog.parse(line) {
        case .touch(let frame): out = r.process(frame).map { (frame.time, $0) }
        case .pen(let sample): out = r.pen(inRange: sample.inRange).map { (sample.time, $0) }
        default: break
        }
        for (time, gesture) in out {
            if gesture == .tap(fingers: 2) { taps.append(time) } else { other.append(gesture) }
        }
    }
    func count(_ from: Double, _ to: Double) -> Int { taps.filter { $0 >= from && $0 < to }.count }
    #expect(count(44309, 44323) == 10)
    #expect(count(44324, 44332) == 2)
    #expect(count(44336, 44345) == 5)
    #expect(taps.filter { $0 >= 44345 }.map { ($0 * 10).rounded() / 10 } == [44357.9])
    #expect(other.isEmpty)
}
