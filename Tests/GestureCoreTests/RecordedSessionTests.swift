import Foundation
import Testing
@testable import GestureCore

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
    let gestures: [TimedGesture]
    let t0: Double

    init() throws {
        let url = try #require(Bundle.module.url(forResource: "gesture-session", withExtension: "txt", subdirectory: "Fixtures"))
        var parser = GeteventParser()
        var events: [InputEvent] = []
        for line in try String(contentsOf: url, encoding: .utf8).split(separator: "\n") {
            if let event = parser.parse(line) { events.append(event) }
        }
        var recognizer = GestureRecognizer(touchscreenDevice: parser.touchscreenDevice, penDevice: parser.penDevice)
        #expect(parser.touchscreenDevice == "/dev/input/event5")
        #expect(parser.penDevice == "/dev/input/event7")
        gestures = events.flatMap { recognizer.process($0) }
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
    let url = try #require(Bundle.module.url(forResource: "repeated-taps", withExtension: "txt", subdirectory: "Fixtures"))
    var parser = GeteventParser()
    var recognizer: GestureRecognizer?
    var taps: [Int] = []
    for line in try String(contentsOf: url, encoding: .utf8).split(separator: "\n") {
        guard let event = parser.parse(line) else { continue }
        if recognizer == nil {
            recognizer = GestureRecognizer(touchscreenDevice: parser.touchscreenDevice, penDevice: parser.penDevice)
        }
        for timed in recognizer!.process(event) {
            if case .tap(let n) = timed.gesture { taps.append(n) }
        }
    }
    #expect(taps == Array(repeating: 2, count: 10) + Array(repeating: 3, count: 10))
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
