import Foundation
import Network
import TabletCore

/// The connection to the tablet app, through the port adb forwards to it.
///
/// adb accepts a connection even when nothing listens on the tablet yet, then closes it, so a
/// connection only counts once the app has said hello.
final class TabletLink: @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private var decoder = WireDecoder()
    private var gotHello = false
    private var ended = false
    private var onEnd: (@Sendable (Bool) -> Void)?

    init(port: UInt16, queue: DispatchQueue) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!,
                                  using: NWParameters(tls: nil, tcp: tcp))
        self.queue = queue
    }

    /// Connects and streams messages until the connection ends. Runs to the end on `queue`.
    /// `onMessage` gets every message, the first always being hello; `onEnd` gets whether the
    /// tablet app ever answered.
    func start(onMessage: @escaping @Sendable (TabletMessage) -> Void, onEnd: @escaping @Sendable (Bool) -> Void) {
        self.onEnd = onEnd
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.end()
            default: break
            }
        }
        connection.start(queue: queue)
        receive(onMessage)
    }

    func send(_ data: Data) {
        connection.send(content: data, completion: .idempotent)
    }

    func cancel() {
        queue.async { [self] in
            connection.cancel()
            end()
        }
    }

    private func receive(_ onMessage: @escaping @Sendable (TabletMessage) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, !ended else { return }
            if let data {
                decoder.append(data)
                do {
                    while let message = try decoder.next() {
                        if case .hello = message { gotHello = true }
                        // Until hello, this may not be the app at all.
                        if gotHello { onMessage(message) }
                    }
                } catch {
                    connection.cancel()
                    end()
                    return
                }
            }
            if isComplete || error != nil {
                connection.cancel()
                end()
            } else {
                receive(onMessage)
            }
        }
    }

    private func end() {
        guard !ended else { return }
        ended = true
        onEnd?(gotHello)
        onEnd = nil
    }
}
