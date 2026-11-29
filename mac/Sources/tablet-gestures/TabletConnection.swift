import Foundation
import Synchronization

/// Streams `getevent` output from the tablet over adb, line by line.
enum TabletConnection {
    /// The adb process streaming events, so it can be stopped when the tool is asked to quit.
    private static let reader = Mutex<Process?>(nil)

    /// Stops the event stream. Ending adb also ends getevent on the tablet, since its terminal hangs up.
    static func stop() {
        reader.withLock { $0?.terminate() }
    }

    /// Waits for the tablet, then yields input event lines until adb exits (e.g. the cable is unplugged).
    static func lines() -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let process = Process()
            reader.withLock { $0 = process }
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            // `-tt` gives getevent a terminal so it prints each event immediately instead of
            // buffering its output.
            process.arguments = ["adb", "wait-for-device", "shell", "-tt", "getevent", "-t"]
            let output = Pipe()
            // Our end of the terminal's input stays open but unused: closing it would end the session.
            let input = Pipe()
            process.standardOutput = output
            process.standardInput = input

            let reader = Task {
                do {
                    for try await line in output.fileHandleForReading.bytes.lines {
                        continuation.yield(line)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
                _ = input  // keep the input pipe alive for as long as we read
            }
            continuation.onTermination = { _ in
                reader.cancel()
                if process.isRunning { process.terminate() }
            }
            do {
                try process.run()
            } catch {
                continuation.finish(throwing: error)
            }
        }
    }

    /// Runs a one-off adb command and returns its output.
    static func run(_ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["adb"] + arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }
}

/// Keeps track of the tablet's screen rotation, which decides which way a two-finger drag pans.
final class RotationWatcher: Sendable {
    private let rotation = Mutex(1)  // landscape until we know better
    private let started = Mutex(false)

    var current: Int { rotation.withLock { $0 } }

    /// Polls on its own thread, since each adb call blocks until it answers. Only the first call
    /// starts it, and it should come after the event stream connected: that stream starts adb's
    /// server, and two adb clients starting the server at the same moment make one of them fail.
    func start() {
        guard started.withLock({ was in defer { was = true }; return !was }) else { return }
        Thread { [self] in
            while true {
                if let dump = TabletConnection.run(["shell", "dumpsys", "input"]),
                   let match = dump.firstMatch(of: /Viewport INTERNAL:[^\n]*orientation=(\d)/),
                   let value = Int(match.1) {
                    rotation.withLock { $0 = value }
                }
                Thread.sleep(forTimeInterval: 2)
            }
        }.start()
    }
}
