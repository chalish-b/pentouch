import Foundation
import MacInput
import TabletCore

/// Everything between the tablet's samples and macOS input: gesture recognition, pen tracking and
/// posting. All of it runs on one high-priority queue, in the order the samples arrive.
final class InputPipeline: @unchecked Sendable {
    let queue = DispatchQueue(label: "TabletBridge.input", qos: .userInteractive)

    private var recognizer = GestureRecognizer()
    private var tracker = PenTracker()
    private let gestures = GesturePoster()
    private let pen = PenPoster()

    private var link: TabletLink?
    private var hello: TabletHello?
    private var display = Rect(x: 0, y: 0, width: 1, height: 1)
    private var panSpeed = 1.0
    private var recording: FileHandle?

    /// How long a hover exit waits for the tip to touch down before it counts as the pen leaving.
    private let leaveDelay = 0.06

    init() {
        // TABLET_BRIDGE_RECORD=<file> records every sample in the session log format, for tuning
        // and test fixtures.
        if let path = ProcessInfo.processInfo.environment["TABLET_BRIDGE_RECORD"] {
            FileManager.default.createFile(atPath: path, contents: nil)
            recording = FileHandle(forWritingAtPath: path)
        }
    }

    // MARK: - From the main thread

    func setDisplay(_ rect: Rect) {
        queue.async { [self] in
            display = rect
            remap()
        }
    }

    func setSpeeds(pan: Double, zoom: Double, rotate: Double) {
        queue.async { [self] in
            panSpeed = pan
            gestures.zoomScale = zoom
            gestures.rotateScale = rotate
        }
    }

    // MARK: - On the queue

    /// A new connection: messages from it come through `handle(_:)`.
    func attach(_ link: TabletLink) {
        dispatchPrecondition(condition: .onQueue(queue))
        self.link = link
    }

    /// The connection ended: lift the pen and close any gesture, so nothing is left held down.
    func detach() {
        dispatchPrecondition(condition: .onQueue(queue))
        tracker.finish().forEach(pen.post)
        recognizer.finish().forEach(post)
        link = nil
        hello = nil
        tracker.mapping = nil
    }

    func handle(_ message: TabletMessage) {
        if let recording { recording.write(Data((SessionLog.line(message) + "\n").utf8)) }
        switch message {
        case .hello(let h):
            hello = h
            remap()
        case .touch(let frame):
            recognizer.process(frame).forEach(post)
        case .pen(let sample):
            recognizer.pen(at: sample.time, inRange: sample.inRange).forEach(post)
            tracker.process(sample).forEach(pen.post)
            if sample.action == .hoverExit, let pending = tracker.pendingLeave {
                queue.asyncAfter(deadline: .now() + leaveDelay) { [self] in
                    tracker.leaveIfStillAway(pending).forEach(pen.post)
                }
            }
        }
    }

    private func post(_ gesture: Gesture) {
        let scale = (tracker.mapping?.scale ?? 1) * panSpeed
        gestures.post(gesture) { dx, dy in (dx * scale, dy * scale) }
    }

    /// Maps the tablet onto the display and shows the tablet which part that is.
    private func remap() {
        guard let hello else { return }
        let mapping = AreaMapping(tabletWidth: hello.width, tabletHeight: hello.height, display: display)
        tracker.mapping = mapping
        link?.send(Wire.area(mapping.area))
    }
}
