import Foundation
import Network
import TabletCore

/// Apps that apply two-finger gestures themselves. By default every app gets gestures as trackpad
/// events, which carry pan, zoom and rotation separately. An app that can do better, like Krita
/// with the Tablet Bridge plugin, connects here and claims the gestures while it wants them; then
/// the fingers come to it as raw motion instead, panning, zooming and rotating at once. The bridge
/// knows nothing about which apps those are.
///
/// See "Gesture clients" in docs/protocol.md. Everything runs on `queue`.
final class GestureClients: @unchecked Sendable {
    static let socketPath = NSHomeDirectory() + "/Library/Application Support/Tablet Bridge/gestures.sock"

    private let queue: DispatchQueue
    private var listener: NWListener?
    /// Clients holding a claim, oldest first: the last one gets the gestures.
    private var claims: [GestureClient] = []

    init(queue: DispatchQueue) {
        self.queue = queue
    }

    /// The client to get the next touch session, if any claims it.
    var claimant: GestureClient? { claims.last }
    /// Hears every claim and every claim given back.
    var claimsChanged: (() -> Void)?

    /// Starts listening. `failed` hears why it can't, if it can't: apps then get trackpad gestures only.
    func start(failed: @escaping @Sendable (String) -> Void) {
        dispatchPrecondition(condition: .onQueue(queue))
        let path = Self.socketPath
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                 withIntermediateDirectories: true)
        // A socket file left by an earlier run would stop the new one from binding.
        unlink(path)
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .unix(path: path)
        @Sendable func report(_ error: Error) {
            failed("Apps can't ask for raw gestures: \(error.localizedDescription)")
        }
        do {
            let listener = try NWListener(using: parameters)
            listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            // Setting up the socket can also fail after starting, e.g. on the path.
            listener.stateUpdateHandler = { state in
                switch state {
                case .failed(let error), .waiting(let error): report(error)
                default: break
                }
            }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            report(error)
        }
    }

    private func accept(_ connection: NWConnection) {
        let client = GestureClient(connection, queue: queue)
        client.onClaim = { [weak self, unowned client] on in
            guard let self else { return }
            claims.removeAll { $0 === client }
            if on { claims.append(client) }
            claimsChanged?()
        }
        client.start()
    }
}

/// One connected app.
final class GestureClient: @unchecked Sendable {
    /// The app claimed the gestures (true), or gave them back or disconnected (false).
    var onClaim: ((Bool) -> Void)?

    private let connection: NWConnection
    private let queue: DispatchQueue
    private var received = Data()

    init(_ connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
    }

    func start() {
        connection.stateUpdateHandler = { [self] state in
            switch state {
            case .failed, .cancelled: closed()
            default: break
            }
        }
        connection.start(queue: queue)
        receive()
    }

    // The client merges what arrives while it's busy, so these are sent as they come.

    func begin(at point: Point) {
        connection.send(content: GestureClientWire.begin(at: point), completion: .idempotent)
    }

    func move(_ t: Transform) {
        connection.send(content: GestureClientWire.move(t), completion: .idempotent)
    }

    func end() {
        connection.send(content: GestureClientWire.end, completion: .idempotent)
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [self] data, _, isComplete, error in
            if let data {
                received.append(data)
                while let newline = received.firstIndex(of: 0x0a) {
                    if let on = GestureClientWire.claim(in: received[received.startIndex..<newline]) { onClaim?(on) }
                    received.removeSubrange(received.startIndex...newline)
                }
            }
            if isComplete || error != nil {
                connection.cancel()
            } else {
                receive()
            }
        }
    }

    private func closed() {
        onClaim?(false)
        onClaim = nil
        connection.stateUpdateHandler = nil
    }
}
