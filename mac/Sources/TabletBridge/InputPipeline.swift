import AppKit
import MacInput
import TabletCore

/// Everything between the tablet's samples and macOS input: gesture recognition, pen tracking and
/// posting. All of it runs on one high-priority queue, in the order the samples arrive.
final class InputPipeline: @unchecked Sendable {
    let queue = DispatchQueue(label: "TabletBridge.input", qos: .userInteractive)

    /// What belongs to one connection. It starts fresh with every connection and is dropped when the
    /// connection ends, so nothing about the pen or fingers can carry over to the next one.
    private struct Connection {
        let id: Int
        let link: TabletLink
        var recognizer = GestureRecognizer()
        var tracker = PenTracker()
        var hello: TabletHello?
        /// The app getting the current touch session as raw motion, if one claimed it when it began.
        var rawClient: GestureClient?
    }

    private var connection: Connection?
    private var connectionCount = 0
    private let gestures = GesturePoster()
    private let pen = PenPoster()
    private lazy var clients = GestureClients(queue: queue)
    private var display = Rect(x: 0, y: 0, width: 1, height: 1)
    private var panSpeed = 1.0
    private var recording: FileHandle?

    /// How long a hover exit or a lift waits for the pen to show up again before it counts as the
    /// pen leaving.
    private let leaveDelay = 0.06

    init() {
        // TABLET_BRIDGE_RECORD=<file> records every sample in the session log format, for tuning
        // and test fixtures.
        if let path = ProcessInfo.processInfo.environment["TABLET_BRIDGE_RECORD"] {
            FileManager.default.createFile(atPath: path, contents: nil)
            recording = FileHandle(forWritingAtPath: path)
        }
    }

    /// Lets apps ask for gestures as raw motion. `failed` hears why, if they can't.
    func startGestureClients(failed: @escaping @Sendable (String) -> Void) {
        queue.async { [self] in
            if let problem = clients.start() { failed(problem) }
        }
    }

    // MARK: - From any thread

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

    /// A connection that said hello: messages from it come through `handle(_:)` until `detach()`.
    func attach(_ link: TabletLink) {
        dispatchPrecondition(condition: .onQueue(queue))
        connectionCount += 1
        connection = Connection(id: connectionCount, link: link)
    }

    /// The connection ended: lift the pen and close any gesture, so nothing is left held down.
    func detach() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard var c = connection.take() else { return }
        c.tracker.finish().forEach(pen.post)
        c.recognizer.finish().forEach { post($0, c) }
    }

    func handle(_ message: TabletMessage) {
        dispatchPrecondition(condition: .onQueue(queue))
        // Taken out while it changes, so its state isn't copied for every sample.
        guard var c = connection.take() else { return }
        defer { connection = c }
        if let recording { recording.write(Data((SessionLog.line(message) + "\n").utf8)) }
        switch message {
        case .hello(let h):
            c.hello = h
            c.tracker.clickInterval = NSEvent.doubleClickInterval
            c.tracker.clickRadius = 1.5 / 25.4 * (h.xdpi + h.ydpi) / 2
            remap(&c)
        case .touch(let frame):
            if c.recognizer.isIdle {
                // Each touch session goes either to an app that asked for raw motion, or out as
                // trackpad events.
                c.rawClient = clients.claimant
                c.recognizer.config.rawMotion = c.rawClient != nil
            }
            for gesture in c.recognizer.process(frame) { post(gesture, c) }
        case .pen(let sample):
            for gesture in c.recognizer.pen(at: sample.time, inRange: sample.inRange) { post(gesture, c) }
            let before = c.tracker.pendingLeave
            c.tracker.process(sample).forEach(pen.post)
            if let pending = c.tracker.pendingLeave, pending != before {
                let id = c.id
                queue.asyncAfter(deadline: .now() + leaveDelay) { [self] in
                    guard connection?.id == id else { return }
                    connection!.tracker.leaveIfStillAway(pending).forEach(pen.post)
                }
            }
        }
    }

    private func post(_ gesture: Gesture, _ c: Connection) {
        switch gesture {
        case .transformBegan(let at):
            guard let mapping = c.tracker.mapping else { return }
            c.rawClient?.begin(at: mapping.unclampedScreen(at))
        case .transform(let t):
            guard let mapping = c.tracker.mapping else { return }
            c.rawClient?.move(Transform(from: mapping.unclampedScreen(t.from), to: mapping.unclampedScreen(t.to),
                                        scale: t.scale, degrees: t.degrees))
        case .transformEnded:
            c.rawClient?.end()
        default:
            let scale = (c.tracker.mapping?.scale ?? 1) * panSpeed
            gestures.post(gesture) { dx, dy in (dx * scale, dy * scale) }
        }
    }

    private func remap() {
        guard connection != nil else { return }
        remap(&connection!)
    }

    /// Maps the tablet onto the display and shows the tablet which part that is.
    private func remap(_ c: inout Connection) {
        guard let hello = c.hello,
              let mapping = AreaMapping(tabletWidth: hello.width, tabletHeight: hello.height, display: display) else { return }
        c.tracker.mapping = mapping
        c.link.send(Wire.area(mapping.area))
    }
}
