import Foundation
import TabletCore

/// Apps that apply two-finger gestures themselves. By default every app gets gestures as trackpad
/// events, which carry pan, zoom and rotation separately. An app that can do better, like Krita
/// with the Tablet Bridge plugin, connects here and claims the gestures while it wants them; then
/// the fingers come to it as raw motion instead, panning, zooming and rotating at once around the
/// point between them. The bridge knows nothing about which apps those are.
///
/// See "Gesture clients" in docs/protocol.md. Only used on `queue`.
final class GestureClients: @unchecked Sendable {
    static let socketPath = NSHomeDirectory() + "/Library/Application Support/Tablet Bridge/gestures.sock"

    private let queue: DispatchQueue
    private var listener: DispatchSourceRead?
    private var clients: [GestureClient] = []
    private var claims = 0

    init(queue: DispatchQueue) {
        self.queue = queue
    }

    /// The client to get the next gesture: the last one to claim gestures, if any still does.
    var claimant: GestureClient? {
        clients.filter(\.claiming).max { $0.claimOrder < $1.claimOrder }
    }

    func start() {
        dispatchPrecondition(condition: .onQueue(queue))
        let path = Self.socketPath
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                 withIntermediateDirectories: true)
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { close(fd); return }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes.map { UInt8(bitPattern: $0) }) }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, listen(fd, 4) == 0 else { close(fd); return }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptWaiting(fd) }
        source.setCancelHandler { close(fd) }
        source.resume()
        listener = source
    }

    private func acceptWaiting(_ listener: Int32) {
        while true {
            let fd = accept(listener, nil, nil)
            guard fd >= 0 else { return }
            let client = GestureClient(fd, queue: queue, claimed: { [weak self] in
                guard let self else { return 0 }
                claims += 1
                return claims
            }, closed: { [weak self] closed in
                self?.clients.removeAll { $0 === closed }
            })
            clients.append(client)
        }
    }
}

/// One connected app.
// Confined to the input queue, like everything else in the pipeline.
final class GestureClient: @unchecked Sendable {
    private(set) var claiming = false
    /// When it last claimed, for picking the latest of several.
    private(set) var claimOrder = 0

    private let fd: Int32
    private let queue: DispatchQueue
    private var reader: DispatchSourceRead?
    private let claimed: () -> Int
    private let closed: (GestureClient) -> Void
    private var received = Data()
    private var unsent = Data()
    /// A transform not yet written, still open to merging with the next one: if the app falls
    /// behind, its backlog is sent as one move instead of piling up.
    private var held: Transform?
    private var retrying = false
    private var open = true

    init(_ fd: Int32, queue: DispatchQueue, claimed: @escaping () -> Int, closed: @escaping (GestureClient) -> Void) {
        self.fd = fd
        self.queue = queue
        self.claimed = claimed
        self.closed = closed
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let reader = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        reader.setEventHandler { [weak self] in self?.read() }
        reader.setCancelHandler { Darwin.close(fd) }
        reader.resume()
        self.reader = reader
    }

    // MARK: - Gestures, in global screen points

    func begin(at point: Point) {
        send(["t": "begin", "x": point.x, "y": point.y])
    }

    func move(_ t: Transform) {
        held = held.map { $0.followed(by: t) } ?? t
        flush()
    }

    func end() {
        send(["t": "end"])
    }

    // MARK: - Socket

    private func read() {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let n = Darwin.read(fd, &buffer, buffer.count)
        if n > 0 {
            received.append(contentsOf: buffer[..<n])
            while let newline = received.firstIndex(of: 0x0a) {
                let line = received[received.startIndex..<newline]
                received.removeSubrange(received.startIndex...newline)
                handle(line)
            }
        } else if n == 0 || (errno != EAGAIN && errno != EINTR) {
            shut()
        }
    }

    private func handle(_ line: Data) {
        guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              message["t"] as? String == "claim", let on = message["on"] as? Bool else { return }
        claiming = on
        if on { claimOrder = claimed() }
    }

    private func send(_ message: [String: Any]) {
        releaseHeld()
        unsent.append(Self.encode(message))
        flush()
    }

    private func releaseHeld() {
        guard let t = held else { return }
        held = nil
        unsent.append(Self.encode(["t": "move", "fx": t.from.x, "fy": t.from.y, "tx": t.to.x, "ty": t.to.y,
                                   "s": t.scale, "r": t.degrees]))
    }

    /// Writes what the socket takes without waiting, and tries the rest again shortly.
    private func flush() {
        guard open else { return }
        while true {
            if unsent.isEmpty {
                guard held != nil else { return }
                releaseHeld()
            }
            let written = unsent.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            if written > 0 {
                unsent.removeFirst(written)
            } else if written < 0 && (errno == EAGAIN || errno == EINTR) {
                if !retrying {
                    retrying = true
                    queue.asyncAfter(deadline: .now() + 0.01) { [weak self] in
                        self?.retrying = false
                        self?.flush()
                    }
                }
                return
            } else {
                shut()
                return
            }
        }
    }

    private func shut() {
        guard open else { return }
        open = false
        claiming = false
        reader?.cancel()
        reader = nil
        closed(self)
    }

    private static func encode(_ object: [String: Any]) -> Data {
        var data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        data.append(0x0a)
        return data
    }
}
