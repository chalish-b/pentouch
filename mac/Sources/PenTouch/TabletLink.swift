import Foundation
import Network
import TabletCore

/// One connection to the tablet app, through the port adb forwards to it.
///
/// adb accepts a connection even when nothing listens on the tablet yet, then closes it. So a
/// connection only counts once the app has said hello, and one that stays silent is given up on.
/// All of its state lives on `queue`.
final class TabletLink: @unchecked Sendable {
    struct Handlers: Sendable {
        /// The app said hello; messages follow.
        var connected: @Sendable () -> Void
        /// Every message, starting with that hello.
        var message: @Sendable (TabletMessage) -> Void
        /// The connection is over, and whether the app ever answered. Always called exactly once.
        var ended: @Sendable (_ answered: Bool) -> Void
    }

    private let connection: NWConnection
    private let queue: DispatchQueue
    private var handlers: Handlers?
    private var decoder = WireDecoder()
    private var answered = false
    private var ended = false

    private static let helloTimeout = 2.0

    init(port: UInt16, queue: DispatchQueue) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!,
                                  using: NWParameters(tls: nil, tcp: tcp))
        self.queue = queue
    }

    func start(_ handlers: Handlers) {
        queue.async { [self] in
            self.handlers = handlers
            // Cancelled before it started: it's over already.
            guard !ended else { return finish() }
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .failed, .cancelled: self?.end()
                default: break
                }
            }
            connection.start(queue: queue)
            receive()
            queue.asyncAfter(deadline: .now() + Self.helloTimeout) { [weak self] in
                guard let self, !answered else { return }
                end()
            }
        }
    }

    func send(_ data: Data) {
        connection.send(content: data, completion: .idempotent)
    }

    func cancel() {
        queue.async { [self] in end() }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, !ended else { return }
            if let data {
                decoder.append(data)
                do {
                    while !ended, let message = try decoder.next() {
                        if !answered {
                            // Until hello, this may not be the app at all.
                            guard case .hello = message else { continue }
                            answered = true
                            handlers?.connected()
                        }
                        handlers?.message(message)
                    }
                } catch {
                    return end()
                }
            }
            if isComplete || error != nil { end() } else { receive() }
        }
    }

    private func end() {
        guard !ended else { return }
        ended = true
        connection.cancel()
        finish()
    }

    /// Reports the end once there's someone to tell.
    private func finish() {
        guard let handlers else { return }
        self.handlers = nil
        handlers.ended(answered)
    }
}
