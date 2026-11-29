import Foundation
import Testing
@testable import TabletCore

/// Replays a real recording from the tablet (`getevent -lt`, touchscreen and pen only),
/// made while performing these gestures in order, seconds from the first event:
///
/// -  0–10   two-finger tap ×3, then three-finger tap ×3
/// - 13–23   two-finger drags in different directions
/// - 26–32   pinch in ×2, then pinch out ×2
/// - 33–41   two-finger twist one way ×2, then the other way ×2
/// - 44–62   drawing with the pen while resting the palm on the screen
/// - 124–128 a stray one-finger tap and five quick two-finger swipes
struct RecordedSessionTests {
    let gestures: [(time: Double, gesture: Gesture)]
    let t0: Double

    init() throws {
        let url = try #require(Bundle.module.url(forResource: "gesture-session", withExtension: "txt", subdirectory: "Fixtures"))
        var parser = GeteventParser()
        var events: [InputEvent] = []
        for line in try String(contentsOf: url, encoding: .utf8).split(separator: "\n") {
            if let event = parser.parse(line) { events.append(event) }
        }
        var frames = GeteventFrames(touchscreenDevice: parser.touchscreenDevice, penDevice: parser.penDevice)
        var recognizer = GestureRecognizer()
        #expect(parser.touchscreenDevice == "/dev/input/event5")
        #expect(parser.penDevice == "/dev/input/event7")
        gestures = events.flatMap { event in
            frames.process(event).map { recognizer.process($0).map { (event.time, $0) } } ?? []
        }
        t0 = try #require(events.first).time
    }

    func between(_ from: Double, _ to: Double) -> [Gesture] {
        gestures.filter { $0.time >= t0 + from && $0.time < t0 + to }.map(\.gesture)
    }

    @Test func tapsAreRecognisedWithTheirFingerCount() {
        let taps = gestures.compactMap { if case .tap(let n) = $0.gesture { n } else { nil } }
        #expect(taps == [2, 2, 2, 3, 3, 3])
    }

    @Test func palmWhileDrawingTriggersNothing() {
        #expect(between(43.5, 62).isEmpty)
    }

    @Test func dragsOnlyPan() {
        for window in [(13.0, 24.0), (124.5, 128.5)] {
            let g = between(window.0, window.1)
            #expect(g.filter { $0 == .panBegan }.count >= 4)
            #expect(!g.contains(.zoomBegan))
            #expect(!g.contains(.rotateBegan))
        }
    }

    @Test func pinchesZoomInTheRightDirection() {
        #expect(netZoom(between(26, 29.5)) < 0.4)
        #expect(netZoom(between(29.5, 32.5)) > 2.5)
    }

    @Test func twistsRotateInTheRightDirection() {
        #expect(netRotation(between(33.5, 37.3)) > 120)
        #expect(netRotation(between(37.3, 41)) < -120)
    }

    @Test func everyStartedMotionEnds() {
        let begun = gestures.filter { [.panBegan, .zoomBegan, .rotateBegan].contains($0.gesture) }.count
        let ended = gestures.filter { [.panEnded, .zoomEnded, .rotateEnded].contains($0.gesture) }.count
        #expect(begun == ended)
    }

    private func netZoom(_ g: [Gesture]) -> Double {
        g.reduce(1) { if case .zoom(let s) = $1 { $0 * s } else { $0 } }
    }

    private func netRotation(_ g: [Gesture]) -> Double {
        g.reduce(0) { if case .rotate(let d) = $1 { $0 + d } else { $0 } }
    }
}

/// Ten two-finger taps then ten three-finger taps, all in the same spot. The kernel doesn't resend
/// a finger's position when it lands where the slot's previous finger lifted.
@Test func repeatedTapsInTheSameSpotAllCount() throws {
    #expect(try taps(inRecording: "repeated-taps") == Array(repeating: 2, count: 10) + Array(repeating: 3, count: 10))
}

/// Starting to listen between two taps, as when the tool starts or reconnects: some fingers then
/// land without any position the tool has seen, and must still count.
@Test func tapsCountWhenListeningStartsMidStream() throws {
    #expect(try taps(inRecording: "repeated-taps", from: 24962.8) == Array(repeating: 3, count: 8))
}

/// Starting to listen just after the first finger of a three-finger tap landed: that tap must not
/// count as a two-finger one, so it's skipped.
@Test func tapAlreadyInProgressWhenListeningStartsIsIgnored() throws {
    #expect(try taps(inRecording: "repeated-taps", from: 24962.60) == Array(repeating: 3, count: 8))
    // Starting just before that tap's fingers lift: the next tap still counts.
    #expect(try taps(inRecording: "repeated-taps", from: 24962.70) == Array(repeating: 3, count: 8))
}

private func taps(inRecording name: String, from start: Double = 0) throws -> [Int] {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "txt", subdirectory: "Fixtures"))
    var parser = GeteventParser()
    var frames: GeteventFrames?
    var recognizer = GestureRecognizer()
    var taps: [Int] = []
    for line in try String(contentsOf: url, encoding: .utf8).split(separator: "\n") {
        guard let event = parser.parse(line), event.time >= start else { continue }
        if frames == nil {
            frames = GeteventFrames(touchscreenDevice: parser.touchscreenDevice, penDevice: parser.penDevice)
        }
        guard let input = frames!.process(event) else { continue }
        for gesture in recognizer.process(input) {
            if case .tap(let n) = gesture { taps.append(n) }
        }
    }
    return taps
}

// MARK: - Synthetic getevent input

/// Builds touchscreen events frame by frame, the way the kernel reports them: the panel's
/// `BTN_TOUCH` goes down with the first finger on an empty panel and up when the last one lifts.
private struct Touches {
    var frames = GeteventFrames(touchscreenDevice: "touch", penDevice: "pen")
    var recognizer = GestureRecognizer()
    var time = 0.0
    var pending: [(UInt16, UInt16, Int32)] = []
    var gestures: [Gesture] = []
    /// False to start listening while a finger is already on the panel.
    var panelEmpty = true

    mutating func down(slot: Int, x: Int32, y: Int32) {
        if panelEmpty {
            pending.append((EventType.key, EventCode.btnTouch, 1))
            panelEmpty = false
        }
        pending += [(EventType.abs, EventCode.mtSlot, Int32(slot)), (EventType.abs, EventCode.mtTrackingID, Int32(slot + 100)),
                    (EventType.abs, EventCode.mtPositionX, x), (EventType.abs, EventCode.mtPositionY, y)]
    }
    mutating func up(slot: Int) {
        pending += [(EventType.abs, EventCode.mtSlot, Int32(slot)), (EventType.abs, EventCode.mtTrackingID, -1)]
    }
    mutating func allUp() {
        pending.append((EventType.key, EventCode.btnTouch, 0))
        panelEmpty = true
    }
    /// Sends the pending events as one frame, `ms` after the previous one.
    mutating func frame(after ms: Double = 10) {
        time += ms / 1000
        for (type, code, value) in pending + [(EventType.syn, EventCode.synReport, 0)] {
            gestures += send(InputEvent(time: time, device: "touch", type: type, code: code, value: value))
        }
        pending = []
    }
    mutating func send(_ event: InputEvent) -> [Gesture] {
        frames.process(event).map { recognizer.process($0) } ?? []
    }
}

@Test func staggeredThreeFingerTapDoesNothing() {
    var t = Touches()
    t.down(slot: 0, x: 100, y: 100); t.down(slot: 1, x: 300, y: 100); t.frame()
    t.up(slot: 0); t.down(slot: 2, x: 500, y: 100); t.frame(after: 40)
    t.up(slot: 1); t.up(slot: 2); t.allUp(); t.frame(after: 40)
    #expect(t.gestures.isEmpty)
}

/// Listening starts while one finger is already down; two more fingers tap and lift before it
/// does. We can't know how many fingers that tap had, so it must not become an undo.
@Test func tapWithAFingerDownFromBeforeListeningDoesNothing() {
    var t = Touches()
    t.panelEmpty = false  // slot 0 is down, but we never saw it land
    t.down(slot: 1, x: 300, y: 100); t.down(slot: 2, x: 500, y: 100); t.frame()
    t.up(slot: 1); t.up(slot: 2); t.frame(after: 60)
    t.up(slot: 0); t.allUp(); t.frame(after: 60)
    // The next tap starts from an empty panel, so it counts.
    t.down(slot: 0, x: 100, y: 100); t.down(slot: 1, x: 300, y: 100); t.frame(after: 500)
    t.up(slot: 0); t.up(slot: 1); t.allUp(); t.frame(after: 60)
    #expect(t.gestures == [.tap(fingers: 2)])
}

@Test func lostLiftDoesNotLeaveAFingerStuck() {
    var t = Touches()
    // The lift of slot 1 never arrives, only the panel's "nothing touching".
    t.down(slot: 0, x: 100, y: 100); t.down(slot: 1, x: 300, y: 100); t.frame()
    t.up(slot: 0); t.allUp(); t.frame(after: 60)
    t.down(slot: 0, x: 100, y: 100); t.down(slot: 1, x: 300, y: 100); t.frame(after: 500)
    t.up(slot: 0); t.up(slot: 1); t.allUp(); t.frame(after: 60)
    // Without recovering from the lost lift, slot 1 would stay down and neither tap would end.
    #expect(t.gestures == [.tap(fingers: 2), .tap(fingers: 2)])
}

/// A steady drag at 40 panel pixels a second: never fast enough to pass the recent-movement bar
/// that only applies when a second motion joins a running one, but plainly a pan.
@Test func slowSteadyDragPans() {
    var t = Touches()
    t.down(slot: 0, x: 100, y: 1000); t.down(slot: 1, x: 300, y: 1000); t.frame()
    for step in 1...250 {  // 100 px over 2.5 s
        t.pending += [(EventType.abs, EventCode.mtSlot, 0), (EventType.abs, EventCode.mtPositionY, Int32(1000 + step * 2 / 5)),
                      (EventType.abs, EventCode.mtSlot, 1), (EventType.abs, EventCode.mtPositionY, Int32(1000 + step * 2 / 5))]
        t.frame()
    }
    #expect(t.gestures.first == .panBegan)
    #expect(!t.gestures.contains(.zoomBegan))
}

/// Fingers settling after they land: a quick 29 px drift (just under the pan dead zone), then still.
/// A constant slow drift lasting a second would be a slow pan, and is meant to pan.
private func settle(_ t: inout Touches) {
    for step in 1...29 {
        t.pending += [(EventType.abs, EventCode.mtSlot, 0), (EventType.abs, EventCode.mtPositionY, Int32(1000 + step)),
                      (EventType.abs, EventCode.mtSlot, 1), (EventType.abs, EventCode.mtPositionY, Int32(1000 + step))]
        t.frame(after: 5)
    }
    t.frame(after: 300)
}

/// The fingers drift 29 px while settling, then pinch: that's a zoom, and the settling mustn't
/// also start a pan.
@Test func settlingBeforeAPinchDoesNotPan() {
    var t = Touches()
    t.down(slot: 0, x: 100, y: 1000); t.down(slot: 1, x: 300, y: 1000); t.frame()
    settle(&t)
    for step in 1...20 {  // then a quick pinch out with a little drift: 6 px apart per side, 1 px down
        t.pending += [(EventType.abs, EventCode.mtSlot, 0), (EventType.abs, EventCode.mtPositionX, Int32(100 - step * 6)),
                      (EventType.abs, EventCode.mtPositionY, Int32(1029 + step / 2)),
                      (EventType.abs, EventCode.mtSlot, 1), (EventType.abs, EventCode.mtPositionX, Int32(300 + step * 6)),
                      (EventType.abs, EventCode.mtPositionY, Int32(1029 + step / 2))]
        t.frame()
    }
    #expect(t.gestures.contains(.zoomBegan))
    #expect(!t.gestures.contains(.panBegan))
}

/// Settling drift, then a pinch that starts gently before speeding up: still only a zoom.
@Test func gentleStartPinchAfterSettlingDoesNotPan() {
    var t = Touches()
    t.down(slot: 0, x: 100, y: 1000); t.down(slot: 1, x: 300, y: 1000); t.frame()
    settle(&t)
    var spread: Int32 = 0, drift: Double = 0
    for step in 1...40 {  // 1 px a side per frame for 15 frames, then 6; the midpoint drifts 0.5 px a frame
        spread += step <= 15 ? 1 : 6
        drift += 0.5
        let y = Int32(1029 + drift)
        t.pending += [(EventType.abs, EventCode.mtSlot, 0), (EventType.abs, EventCode.mtPositionX, 100 - spread),
                      (EventType.abs, EventCode.mtPositionY, y),
                      (EventType.abs, EventCode.mtSlot, 1), (EventType.abs, EventCode.mtPositionX, 300 + spread),
                      (EventType.abs, EventCode.mtPositionY, y)]
        t.frame()
    }
    #expect(t.gestures.contains(.zoomBegan))
    #expect(!t.gestures.contains(.panBegan))
}

/// Settling, a further pause, then a frame where nothing moves and a tiny twitch: nothing should start.
@Test func pauseAfterSettlingStartsNothing() {
    var t = Touches()
    t.down(slot: 0, x: 100, y: 1000); t.down(slot: 1, x: 300, y: 1000); t.frame()
    settle(&t)
    t.frame(after: 330)  // nothing moved
    t.pending += [(EventType.abs, EventCode.mtSlot, 0), (EventType.abs, EventCode.mtPositionY, 1031),
                  (EventType.abs, EventCode.mtSlot, 1), (EventType.abs, EventCode.mtPositionY, 1031)]
    t.frame()
    #expect(t.gestures.isEmpty)
}

/// The fingers spread a little and pause, then drag: the earlier spread mustn't block the pan.
@Test func dragAfterASmallSpreadPans() {
    var t = Touches()
    t.down(slot: 0, x: 100, y: 1000); t.down(slot: 1, x: 300, y: 1000); t.frame()
    for step in 1...4 {  // spread 56 px, under the zoom dead zone
        t.pending += [(EventType.abs, EventCode.mtSlot, 0), (EventType.abs, EventCode.mtPositionX, Int32(100 - step * 7)),
                      (EventType.abs, EventCode.mtSlot, 1), (EventType.abs, EventCode.mtPositionX, Int32(300 + step * 7))]
        t.frame()
    }
    t.frame(after: 500)  // pause
    for step in 1...11 {  // then a quick 33 px drag
        t.pending += [(EventType.abs, EventCode.mtSlot, 0), (EventType.abs, EventCode.mtPositionY, Int32(1000 + step * 3)),
                      (EventType.abs, EventCode.mtSlot, 1), (EventType.abs, EventCode.mtPositionY, Int32(1000 + step * 3))]
        t.frame()
    }
    #expect(t.gestures.first == .panBegan)
}

@Test func pinchAfterAPanWithoutLiftingZooms() {
    var t = Touches()
    t.down(slot: 0, x: 100, y: 1000); t.down(slot: 1, x: 300, y: 1000); t.frame()
    for step in 1...20 {  // pan 400 px down
        t.pending += [(EventType.abs, EventCode.mtSlot, 0), (EventType.abs, EventCode.mtPositionY, Int32(1000 + step * 20)),
                      (EventType.abs, EventCode.mtSlot, 1), (EventType.abs, EventCode.mtPositionY, Int32(1000 + step * 20))]
        t.frame()
    }
    for step in 1...40 {  // then slowly spread both fingers 80 px each, around a still midpoint
        t.pending += [(EventType.abs, EventCode.mtSlot, 0), (EventType.abs, EventCode.mtPositionX, Int32(100 - step * 2)),
                      (EventType.abs, EventCode.mtSlot, 1), (EventType.abs, EventCode.mtPositionX, Int32(300 + step * 2))]
        t.frame()
    }
    #expect(t.gestures.first == .panBegan)
    #expect(t.gestures.contains(.zoomBegan))
    #expect(!t.gestures.contains(.rotateBegan))
}

@Test func penComingIntoRangeEndsAGestureImmediately() {
    var t = Touches()
    t.down(slot: 0, x: 100, y: 1000); t.down(slot: 1, x: 300, y: 1000); t.frame()
    for step in 1...10 {
        t.pending += [(EventType.abs, EventCode.mtSlot, 1), (EventType.abs, EventCode.mtPositionX, Int32(300 + step * 30))]
        t.frame()
    }
    // The pen hovers in and out while the fingers hold still, then the fingers move again.
    let pen = t.send(InputEvent(time: t.time + 0.01, device: "pen", type: EventType.key, code: EventCode.penInRange, value: 1))
    #expect(pen == [.zoomEnded])
    t.gestures += pen
    _ = t.send(InputEvent(time: t.time + 0.02, device: "pen", type: EventType.key, code: EventCode.penInRange, value: 0))
    t.pending += [(EventType.abs, EventCode.mtSlot, 1), (EventType.abs, EventCode.mtPositionX, 900)]
    t.frame(after: 1000)
    #expect(t.gestures.filter { $0 == .zoomBegan }.count == 1)
    #expect(t.gestures.last == .zoomEnded)
}

@Test func finishEndsAMotionInProgress() {
    var t = Touches()
    t.down(slot: 0, x: 100, y: 1000); t.down(slot: 1, x: 300, y: 1000); t.frame()
    for step in 1...10 {
        t.pending += [(EventType.abs, EventCode.mtSlot, 1), (EventType.abs, EventCode.mtPositionX, Int32(300 + step * 30))]
        t.frame()
    }
    #expect(t.gestures.first == .zoomBegan)
    #expect(t.recognizer.finish() == [.zoomEnded])
    #expect(t.recognizer.finish().isEmpty)
}

@Test func screenDeltaFollowsDisplayRotation() {
    #expect(screenDelta(10, 20, rotation: 0) == (10, 20))
    // Rotated a quarter turn counter-clockwise (landscape): moving along the panel's long axis is horizontal.
    #expect(screenDelta(10, 20, rotation: 1) == (20, -10))
    #expect(screenDelta(10, 20, rotation: 2) == (-10, -20))
    #expect(screenDelta(10, 20, rotation: 3) == (-20, 10))
}

@Test func parsesNumericAndLabelledLines() {
    var parser = GeteventParser()
    #expect(parser.parse("[   23655.410778] /dev/input/event5: EV_KEY       0118                 DOWN") ==
            InputEvent(time: 23655.410778, device: "/dev/input/event5", type: 1, code: 0x118, value: 1))
    #expect(parser.parse("[   23611.350923] /dev/input/event5: 0003 0039 ffffffff\r") ==
            InputEvent(time: 23611.350923, device: "/dev/input/event5", type: 3, code: 0x39, value: -1))
    #expect(parser.parse("garbage") == nil)
}
