import AppKit
import MacInput
import TabletCore

/// Between the tablet and macOS input. What everything means is decided by `TabletSession`; this
/// feeds it, records what it's fed, posts what it returns, and runs its timers. All of it runs on
/// one high-priority queue, in the order the samples arrive.
final class InputPipeline: @unchecked Sendable {
    let queue = DispatchQueue(label: "TabletBridge.input", qos: .userInteractive)

    /// The current connection.
    private struct Connection {
        let id: Int
        let link: TabletLink
        /// The app getting the current touch session as raw motion, if one claimed it when it began.
        var rawClient: GestureClient?
    }

    private var session = TabletSession()
    private var connection: Connection?
    private var connectionCount = 0
    private let actions = ActionPoster()
    private let gestures = GesturePoster()
    private let pen = PenPoster()
    private lazy var clients = GestureClients(queue: queue)
    /// Adjusting the area started, or ended: with Done, which saves the area, or with the tablet
    /// going away, which doesn't.
    enum Adjusting: Sendable {
        case started
        case ended(saved: TabletSession.SavedArea?)
    }
    private var adjusting: (@Sendable (Adjusting) -> Void)?
    private var recording: FileHandle?

    /// How long a hover exit or a lift waits for the pen to show up again before it counts as the
    /// pen leaving.
    private let leaveDelay = 0.06
    /// How long a tablet button stays lit after it fires.
    private let flashDuration = 0.15

    init() {
        // TABLET_BRIDGE_RECORD=<file> records every sample, and every change of settings, display,
        // connection or area adjusting, in the session log format, for tuning and test fixtures.
        if let path = ProcessInfo.processInfo.environment["TABLET_BRIDGE_RECORD"] {
            FileManager.default.createFile(atPath: path, contents: nil)
            recording = FileHandle(forWritingAtPath: path)
        }
    }

    /// Lets apps ask for gestures as raw motion. `failed` hears why, if they can't.
    func startGestureClients(failed: @escaping @Sendable (String) -> Void) {
        queue.async { [self] in
            // The session hears whether any app claims the gestures, so recordings replay it.
            clients.claimsChanged = { [unowned self] in
                let claimed = clients.claimant != nil
                if claimed != session.claimed { feed(.claimed(claimed)) }
            }
            clients.start(failed: failed)
        }
    }

    /// `changed` hears each time adjusting the area starts or ends, including when the tablet goes
    /// away mid-way.
    func watchAdjusting(_ changed: @escaping @Sendable (Adjusting) -> Void) {
        queue.async { [self] in adjusting = changed }
    }

    // MARK: - From any thread

    func setDisplay(_ rect: Rect) {
        queue.async { [self] in feed(.display(rect)) }
    }

    func setSettings(_ settings: PadSettings) {
        queue.async { [self] in
            feed(.settings(settings))
        }
    }

    /// Lets the fingers move and resize the drawing area on the tablet, until Done there or
    /// `finishAdjusting()`. Does nothing until the tablet has said how big it is.
    func startAdjusting() {
        queue.async { [self] in feed(.adjusting(true)) }
    }

    /// Saves the area where it is, as Done on the tablet does.
    func finishAdjusting() {
        queue.async { [self] in feed(.adjusting(false)) }
    }

    // MARK: - On the queue

    /// A connection that said hello: messages from it come through `handle(_:)` until `detach()`.
    func attach(_ link: TabletLink) {
        dispatchPrecondition(condition: .onQueue(queue))
        connectionCount += 1
        connection = Connection(id: connectionCount, link: link)
        feed(.connected(true))
    }

    /// The connection ended: lift the pen and close any gesture, so nothing is left held down.
    func detach() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard connection != nil else { return }
        feed(.connected(false))
        connection = nil
    }

    func handle(_ message: TabletMessage) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard connection != nil else { return }
        if case .hello = message { session.clickInterval = NSEvent.doubleClickInterval }
        feed(.tablet(message))
    }

    /// Records the entry, runs it through the session, and does what it says.
    private func feed(_ event: TabletSession.Event) {
        recording?.write(Data((SessionLog.line(event) + "\n").utf8))
        let wasAdjusting = session.adjusting
        let out = session.handle(event)
        if out.gesturesStarted {
            connection?.rawClient = session.recognizer.config.rawMotion ? clients.claimant : nil
        }
        out.actions.forEach(actions.post)
        out.released.forEach(release)
        out.pressed.forEach(press)
        perform(out)
        out.gestures.forEach(post)
        if let layout = out.layout { connection?.link.send(Wire.layout(layout)) }
        if let pending = out.pendingLeave, let id = connection?.id {
            queue.asyncAfter(deadline: .now() + leaveDelay) { [self] in
                guard connection?.id == id else { return }
                perform(session.confirmLeave(pending))
            }
        }
        if let flash = out.flash, let id = connection?.id {
            queue.asyncAfter(deadline: .now() + flashDuration) { [self] in
                guard connection?.id == id, let layout = session.endFlash(flash) else { return }
                connection?.link.send(Wire.layout(layout))
            }
        }
        if session.adjusting != wasAdjusting { adjusting?(session.adjusting ? .started : .ended(saved: out.savedArea)) }
    }

    /// Posts the pen, with the side button letting go of what it held and pressing what it's bound
    /// to where it does, so they land in order with the pen's own clicks and where the pen is.
    private func perform(_ out: TabletSession.Output) {
        for e in out.pen {
            pen.post(e)
            if e.kind == .buttonUp, let action = out.sideReleased { release(action) }
            if e.kind == .buttonDown, let action = out.sidePressed { press(action) }
        }
    }

    /// Holds a binding down, as a key: a shortcut on the keyboard, a mouse button where the pen is.
    private func press(_ action: PadAction) {
        switch action {
        case .shortcut(let shortcut):
            actions.press(shortcut)
            pen.modifiers = actions.held
        case .click(let button): pen.press(button)
        }
    }

    private func release(_ action: PadAction) {
        switch action {
        case .shortcut(let shortcut):
            actions.release(shortcut)
            pen.modifiers = actions.held
        case .click(let button): pen.release(button)
        }
    }

    private func post(_ gesture: Gesture) {
        switch gesture {
        case .transformBegan(let at):
            guard let mapping = session.tracker.mapping else { return }
            connection?.rawClient?.begin(at: mapping.unclampedScreen(at))
        case .transform(let t):
            guard let mapping = session.tracker.mapping else { return }
            connection?.rawClient?.move(Transform(from: mapping.unclampedScreen(t.from), to: mapping.unclampedScreen(t.to),
                                        scale: t.scale, degrees: t.degrees))
        case .transformEnded:
            connection?.rawClient?.end()
        default:
            // Pan so the content follows the fingers.
            let scale = session.tracker.mapping?.scale ?? 1
            gestures.post(gesture) { dx, dy in (dx * scale, dy * scale) }
        }
    }
}
