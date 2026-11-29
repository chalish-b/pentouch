import Foundation

/// Runs `adb` commands, optionally pinned to one device.
struct Adb: Sendable {
    let path: String
    /// The device every command goes to, or nil for commands about adb itself.
    var serial: String?

    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    struct Result: Sendable {
        let status: Int32
        let output: String
        let errorOutput: String
        var succeeded: Bool { status == 0 }
    }

    /// Apps started from Finder don't get the shell's PATH, so look where adb is usually installed.
    static func find() -> Adb? {
        let candidates = [
            "/opt/homebrew/bin/adb",
            "/usr/local/bin/adb",
            NSHomeDirectory() + "/Library/Android/sdk/platform-tools/adb",
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }.map { Adb(path: $0) }
    }

    func on(_ serial: String) -> Adb {
        Adb(path: path, serial: serial)
    }

    /// Runs a command, stopping it when the task is cancelled (throwing `CancellationError`) or
    /// when the timeout passes. A command that finished on its own returns its result even if the
    /// task was cancelled meanwhile, so the caller can still record what it did, like a port it
    /// forwarded, for the teardown to undo.
    @discardableResult
    func run(_ arguments: [String], timeout: Duration = .seconds(20)) async throws -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = (serial.map { ["-s", $0] } ?? []) + arguments
        let output = Pipe(), errorOutput = Pipe()
        process.standardOutput = output
        process.standardError = errorOutput
        process.standardInput = FileHandle.nullDevice
        let launch = Launch(process)

        let timer = Task {
            try await Task.sleep(for: timeout)
            launch.stop()
        }
        defer { timer.cancel() }
        let result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Result, Error>) in
                DispatchQueue.global().async {
                    do {
                        guard try launch.start() else { return continuation.resume(throwing: CancellationError()) }
                    } catch {
                        return continuation.resume(throwing: Failure(description: "couldn't run adb: \(error.localizedDescription)"))
                    }
                    // Read both pipes on their own threads, so a full pipe can't stall the process.
                    let group = DispatchGroup()
                    nonisolated(unsafe) var out = Data(), err = Data()
                    DispatchQueue.global().async(group: group) { out = output.fileHandleForReading.readDataToEndOfFile() }
                    DispatchQueue.global().async(group: group) { err = errorOutput.fileHandleForReading.readDataToEndOfFile() }
                    group.wait()
                    process.waitUntilExit()
                    continuation.resume(returning: Result(status: process.terminationStatus,
                                                          output: String(decoding: out, as: UTF8.self),
                                                          errorOutput: String(decoding: err, as: UTF8.self)))
                }
            }
        } onCancel: {
            launch.stop()
        }
        if Task.isCancelled && process.terminationReason == .uncaughtSignal { throw CancellationError() }
        return result
    }
}

/// Starting and stopping a process from different threads: stopping before the start means it
/// never starts, and Foundation only lets a started process be terminated.
private final class Launch: @unchecked Sendable {
    private let process: Process
    private let lock = NSLock()
    private var started = false
    private var stopped = false

    init(_ process: Process) {
        self.process = process
    }

    /// False if it was stopped before it could start.
    func start() throws -> Bool {
        try lock.withLock {
            guard !stopped else { return false }
            try process.run()
            started = true
            return true
        }
    }

    func stop() {
        lock.withLock {
            stopped = true
            if started && process.isRunning { process.terminate() }
        }
    }
}
