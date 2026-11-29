import Foundation

/// Runs `adb` commands.
struct Adb: Sendable {
    let path: String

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
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }.map(Adb.init)
    }

    /// Runs a command, stopping it when the task is cancelled or the timeout passes.
    @discardableResult
    func run(_ arguments: [String], timeout: Duration = .seconds(20)) async throws -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let output = Pipe(), errorOutput = Pipe()
        process.standardOutput = output
        process.standardError = errorOutput
        process.standardInput = FileHandle.nullDevice

        let timer = Task {
            try await Task.sleep(for: timeout)
            process.terminate()
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Result, Error>) in
                // Read both pipes on their own threads, so a full pipe can't stall the process.
                DispatchQueue.global().async {
                    do {
                        try process.run()
                    } catch {
                        continuation.resume(throwing: Failure(description: "couldn't run adb: \(error.localizedDescription)"))
                        return
                    }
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
            process.terminate()
        }
    }
}
