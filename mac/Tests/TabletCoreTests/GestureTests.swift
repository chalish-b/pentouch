import Foundation
import Testing
@testable import TabletCore

/// Replays a real recording of fingers only, made while performing these gestures in order
/// (seconds from the start):
///
/// -  0–10   two-finger tap ×3, then three-finger tap ×3
/// - 13–23   two-finger drags in different directions
/// - 26–32   pinch in ×2, then pinch out ×2
/// - 33–41   two-finger twist one way ×2, then the other way ×2
/// - 124–128 a stray one-finger tap and five quick two-finger swipes
struct RecordedGestureTests {
    var gestures: [(time: Double, gesture: Gesture)] = []

    init() throws {
        let url = try #require(Bundle.module.url(forResource: "gestures", withExtension: "txt", subdirectory: "Fixtures"))
        var recognizer = GestureRecognizer()
        for line in try String(contentsOf: url, encoding: .utf8).split(separator: "\n") {
            guard case .touch(let frame) = try #require(SessionLog.parse(line)) else { continue }
            gestures += recognizer.process(frame).map { (frame.time, $0) }
        }
    }

    func between(_ from: Double, _ to: Double) -> [Gesture] {
        gestures.filter { $0.time >= from && $0.time < to }.map(\.gesture)
    }

    @Test func tapsAreRecognisedWithTheirFingerCount() {
        let taps = gestures.compactMap { if case .tap(let n) = $0.gesture { n } else { nil } }
        #expect(taps == [2, 2, 2, 3, 3, 3])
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

// MARK: - Made-up touches

/// Two fingers 200 px apart that just landed, moved frame by frame.
private struct TwoFingers {
    var recognizer = GestureRecognizer()
    var time = 0.0
    var gestures: [Gesture] = []
    var a = Point(x: 100, y: 1000)
    var b = Point(x: 300, y: 1000)

    init() {
        frame(began: true)
    }

    /// Sends where the fingers are now, `ms` after the previous frame.
    mutating func frame(after ms: Double = 10, began: Bool = false) {
        time += ms / 1000
        let fingers = [Finger(id: 0, position: a), Finger(id: 1, position: b)]
        gestures += recognizer.process(TouchFrame(time: time, fingers: fingers, watchedFromStart: began))
    }

    /// Both fingers to the same height.
    mutating func moveY(to y: Double) {
        a.y = y
        b.y = y
    }

    /// Each finger `distance` outwards from where it landed.
    mutating func spread(by distance: Double) {
        a.x = 100 - distance
        b.x = 300 + distance
    }

    /// Fingers settling after they land: a quick 29 px drift (just under the pan dead zone), then
    /// still. A constant slow drift lasting a second would be a slow pan, and is meant to pan.
    mutating func settle() {
        for step in 1...29 {
            moveY(to: 1000 + Double(step))
            frame(after: 5)
        }
        frame(after: 300)
    }
}

/// A steady drag at 40 px a second: slow, but plainly a pan.
@Test func slowSteadyDragPans() {
    var t = TwoFingers()
    for step in 1...250 {  // 100 px over 2.5 s
        t.moveY(to: 1000 + Double(step * 2 / 5))
        t.frame()
    }
    #expect(t.gestures.first == .panBegan)
    #expect(!t.gestures.contains(.zoomBegan))
}

/// The fingers drift 29 px while settling, then pinch: that's a zoom, and the settling mustn't
/// also start a pan.
@Test func settlingBeforeAPinchDoesNotPan() {
    var t = TwoFingers()
    t.settle()
    for step in 1...20 {  // then a quick pinch out with a little drift: 6 px apart per side, 1 px down
        t.spread(by: Double(step * 6))
        t.moveY(to: Double(1029 + step / 2))
        t.frame()
    }
    #expect(t.gestures.contains(.zoomBegan))
    #expect(!t.gestures.contains(.panBegan))
}

/// Settling drift, then a pinch that starts gently before speeding up: still only a zoom.
@Test func gentleStartPinchAfterSettlingDoesNotPan() {
    var t = TwoFingers()
    t.settle()
    var spread = 0.0
    for step in 1...40 {  // 1 px a side per frame for 15 frames, then 6; the midpoint drifts 0.5 px a frame
        spread += step <= 15 ? 1 : 6
        t.spread(by: spread)
        t.moveY(to: Double(1029 + step / 2))
        t.frame()
    }
    #expect(t.gestures.contains(.zoomBegan))
    #expect(!t.gestures.contains(.panBegan))
}

/// Settling, a further pause, then a frame where nothing moves and a tiny twitch: nothing should start.
@Test func pauseAfterSettlingStartsNothing() {
    var t = TwoFingers()
    t.settle()
    t.frame(after: 330)  // nothing moved
    t.moveY(to: 1031)
    t.frame()
    #expect(t.gestures.isEmpty)
}

/// The fingers spread a little and pause, then drag: the earlier spread mustn't block the pan.
@Test func dragAfterASmallSpreadPans() {
    var t = TwoFingers()
    for step in 1...4 {  // spread 56 px, under the zoom dead zone
        t.spread(by: Double(step * 7))
        t.frame()
    }
    t.frame(after: 500)  // pause
    for step in 1...11 {  // then a quick 33 px drag
        t.moveY(to: Double(1000 + step * 3))
        t.frame()
    }
    #expect(t.gestures.first == .panBegan)
}

@Test func pinchAfterAPanWithoutLiftingZooms() {
    var t = TwoFingers()
    for step in 1...20 {  // pan 400 px down
        t.moveY(to: Double(1000 + step * 20))
        t.frame()
    }
    for step in 1...40 {  // then slowly spread both fingers 80 px each, around a still midpoint
        t.spread(by: Double(step * 2))
        t.frame()
    }
    #expect(t.gestures.first == .panBegan)
    #expect(t.gestures.contains(.zoomBegan))
    #expect(!t.gestures.contains(.rotateBegan))
}

@Test func penComingIntoRangeEndsAGestureImmediately() {
    var t = TwoFingers()
    for step in 1...10 {
        t.b.x = Double(300 + step * 30)
        t.frame()
    }
    // The pen hovers in and out while the fingers hold still, then the fingers move again.
    #expect(t.gestures.contains(.zoomBegan))
    #expect(t.recognizer.pen(inRange: true) == [.zoomEnded])
    _ = t.recognizer.pen(inRange: false)
    t.gestures = []
    t.b.x = 900
    t.frame(after: 1000)
    #expect(t.gestures.isEmpty)
}

@Test func finishEndsAMotionInProgress() {
    var t = TwoFingers()
    for step in 1...10 {
        t.b.x = Double(300 + step * 30)
        t.frame()
    }
    #expect(t.gestures.first == .zoomBegan)
    #expect(t.recognizer.finish() == [.zoomEnded])
    #expect(t.recognizer.finish().isEmpty)
}
