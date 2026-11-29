import AppKit
import CryptoKit
import Foundation
import Observation
import TabletCore

/// The on/off switch. On: wait for the tablet, install or update the tablet app, open it, and
/// stream the pen and fingers into the Mac, reconnecting whenever the cable comes back. Off: close
/// the tablet app, remove the port forward, and stop adb's server if this app started it, so
/// nothing stays connected to the tablet.
@MainActor @Observable
final class Bridge {
    enum Status: Equatable {
        case off
        case waitingForTablet
        case unauthorized
        case installing
        case starting
        case connected(String)
    }

    private(set) var status = Status.off
    /// The last thing that went wrong, until the next successful connection.
    private(set) var problem: String?
    private(set) var accessibilityTrusted = AXIsProcessTrusted()

    var isOn: Bool {
        get { status != .off || run != nil }
        set {
            if newValue { turnOn() } else { Task { await turnOff() } }
        }
    }

    // Settings, kept between launches.
    var panSpeed: Double { didSet { save(panSpeed, "panSpeed") } }
    var zoomSpeed: Double { didSet { save(zoomSpeed, "zoomSpeed") } }
    var rotateSpeed: Double { didSet { save(rotateSpeed, "rotateSpeed") } }
    /// 0 for the main display.
    var displayID: CGDirectDisplayID { didSet { UserDefaults.standard.set(Int(displayID), forKey: "displayID"); updateDisplay() } }

    private let pipeline = InputPipeline()
    private var run: Task<Void, Never>?
    private var adb: Adb?
    private var startedAdbServer = false
    private var forwardedPort: Int?

    private static let package = "com.chalish.tabletbridge"

    init() {
        let defaults = UserDefaults.standard
        panSpeed = defaults.object(forKey: "panSpeed") as? Double ?? 1
        zoomSpeed = defaults.object(forKey: "zoomSpeed") as? Double ?? 1
        rotateSpeed = defaults.object(forKey: "rotateSpeed") as? Double ?? 1
        displayID = CGDirectDisplayID(defaults.integer(forKey: "displayID"))
        pushSpeeds()
        updateDisplay()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateDisplay() }
        }
    }

    private func save(_ value: Double, _ key: String) {
        UserDefaults.standard.set(value, forKey: key)
        pushSpeeds()
    }

    private func pushSpeeds() {
        pipeline.setSpeeds(pan: panSpeed, zoom: zoomSpeed, rotate: rotateSpeed)
    }

    // MARK: - Displays

    struct Display: Identifiable, Hashable {
        let id: CGDirectDisplayID
        let name: String
    }

    var displays: [Display] {
        NSScreen.screens.compactMap { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return nil }
            return Display(id: id, name: screen.localizedName)
        }
    }

    private func updateDisplay() {
        let id = displays.contains { $0.id == displayID } ? displayID : CGMainDisplayID()
        let b = CGDisplayBounds(id)
        pipeline.setDisplay(Rect(x: b.minX, y: b.minY, width: b.width, height: b.height))
    }

    // MARK: - Accessibility

    /// Sending pen and gesture input needs the Accessibility permission. Asks for it once, then
    /// keeps checking until it's granted.
    func checkAccessibility() {
        accessibilityTrusted = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        guard !accessibilityTrusted else { return }
        Task {
            while !AXIsProcessTrusted() { try? await Task.sleep(for: .seconds(1)) }
            accessibilityTrusted = true
        }
    }

    func openAccessibilitySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    // MARK: - On and off

    func turnOn() {
        guard run == nil else { return }
        guard let adb = Adb.find() else {
            problem = "Couldn't find adb. Install it with: brew install android-platform-tools"
            return
        }
        self.adb = adb
        problem = nil
        status = .waitingForTablet
        run = Task { await connectLoop(adb) }
    }

    func turnOff() async {
        guard let run else { return }
        run.cancel()
        await run.value
        self.run = nil
        await withCheckedContinuation { done in
            pipeline.queue.async { [pipeline] in
                pipeline.detach()
                done.resume()
            }
        }
        if let adb {
            _ = try? await adb.run(["shell", "am", "force-stop", Self.package], timeout: .seconds(5))
            if let port = forwardedPort { _ = try? await adb.run(["forward", "--remove", "tcp:\(port)"], timeout: .seconds(5)) }
            if startedAdbServer { _ = try? await adb.run(["kill-server"], timeout: .seconds(5)) }
        }
        forwardedPort = nil
        startedAdbServer = false
        status = .off
    }

    private func connectLoop(_ adb: Adb) async {
        if let result = try? await adb.run(["start-server"]),
           (result.output + result.errorOutput).contains("daemon started successfully") {
            startedAdbServer = true
        }
        while !Task.isCancelled {
            do {
                try await waitForTablet(adb)
                try await installIfChanged(adb)
                status = .starting
                let port = try await forward(adb)
                try await adb.run(["shell", "am", "start", "-n", "\(Self.package)/.MainActivity"])
                let name = await deviceName(adb)
                try await stream(port: port) { [weak self] in
                    self?.status = .connected(name)
                    self?.problem = nil
                }
            } catch is CancellationError {
                return
            } catch {
                problem = "\(error)"
            }
            if Task.isCancelled { return }
            if let port = forwardedPort {
                _ = try? await adb.run(["forward", "--remove", "tcp:\(port)"], timeout: .seconds(5))
                forwardedPort = nil
            }
            status = .waitingForTablet
            try? await Task.sleep(for: .seconds(1))
        }
    }

    private func waitForTablet(_ adb: Adb) async throws {
        while true {
            try Task.checkCancellation()
            let state = (try? await adb.run(["get-state"], timeout: .seconds(5)))
            let text = ((state?.output ?? "") + (state?.errorOutput ?? "")).trimmingCharacters(in: .whitespacesAndNewlines)
            if state?.succeeded == true && text == "device" { return }
            status = text.contains("unauthorized") ? .unauthorized : .waitingForTablet
            try await Task.sleep(for: .seconds(1))
        }
    }

    /// Installs the tablet app bundled with this one, unless the tablet already has the same APK.
    private func installIfChanged(_ adb: Adb) async throws {
        guard let apk = Bundle.main.url(forResource: "TabletBridge", withExtension: "apk"),
              let data = try? Data(contentsOf: apk) else {
            throw Adb.Failure(description: "The tablet app is missing from this app's bundle. Rebuild with scripts/build.sh.")
        }
        let local = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let path = try await adb.run(["shell", "pm", "path", Self.package]).output
            .split(whereSeparator: \.isNewline).first { $0.hasPrefix("package:") }?.dropFirst("package:".count)
        if let path {
            let installed = try await adb.run(["shell", "sha256sum", String(path)]).output.split(separator: " ").first
            if installed.map(String.init) == local { return }
        }
        status = .installing
        let result = try await adb.run(["install", "-r", apk.path], timeout: .seconds(120))
        guard result.output.contains("Success") else {
            throw Adb.Failure(description: "Couldn't install the tablet app: \((result.errorOutput + result.output).trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    private func forward(_ adb: Adb) async throws -> UInt16 {
        let result = try await adb.run(["forward", "tcp:0", "localabstract:\(Wire.socketName)"])
        guard let port = UInt16(result.output.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw Adb.Failure(description: "adb couldn't forward a port to the tablet: \(result.errorOutput)")
        }
        forwardedPort = Int(port)
        return port
    }

    private func deviceName(_ adb: Adb) async -> String {
        for command in [["shell", "settings", "get", "global", "device_name"], ["shell", "getprop", "ro.product.model"]] {
            let name = (try? await adb.run(command))?.output.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !name.isEmpty && name != "null" { return name }
        }
        return "tablet"
    }

    /// Connects to the tablet app, retrying while it starts up, then streams until the connection
    /// ends (the cable comes out, or the app is closed).
    private func stream(port: UInt16, onConnected: @escaping @MainActor () -> Void) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if try await streamOnce(port: port, onConnected: onConnected) { return }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw Adb.Failure(description: "The tablet app didn't answer. Check that it opened on the tablet.")
    }

    /// One connection attempt. Returns whether the tablet app answered.
    private func streamOnce(port: UInt16, onConnected: @escaping @MainActor () -> Void) async throws -> Bool {
        let link = TabletLink(port: port, queue: pipeline.queue)
        let pipeline = self.pipeline
        let answered = await withTaskCancellationHandler {
            await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
                // Only touched on the pipeline's queue.
                let connected = Flag()
                link.start(onMessage: { message in
                    if !connected.value {
                        connected.value = true
                        pipeline.attach(link)
                        Task { @MainActor in onConnected() }
                    }
                    pipeline.handle(message)
                }, onEnd: { answered in
                    if connected.value { pipeline.detach() }
                    done.resume(returning: answered)
                })
                // A connection that never says hello isn't the app; give up on it after a moment.
                pipeline.queue.asyncAfter(deadline: .now() + 2) {
                    if !connected.value { link.cancel() }
                }
            }
        } onCancel: {
            link.cancel()
        }
        try Task.checkCancellation()
        return answered
    }
}

private final class Flag: @unchecked Sendable {
    var value = false
}
