import AppKit
import CryptoKit
import Foundation
import Observation
import TabletCore

/// The on/off switch. On: wait for the tablet, install or update the tablet app, open it, and
/// stream the pen and fingers into the Mac, reconnecting whenever the cable comes back. Off: close
/// the tablet app, remove the port forward, and stop adb's server if this app started it, so
/// nothing stays connected to the tablet.
///
/// Each time it's switched on, one session task does all of that and owns what it sets up. Its
/// teardown is part of the task, so switching off, quitting and a SIGTERM all just cancel it and
/// wait for it to finish.
@MainActor @Observable
final class Bridge {
    enum Status: Equatable {
        case off
        case waitingForTablet
        case unauthorized
        case installing
        case starting
        case connected(String)
        case stopping
    }

    private(set) var status = Status.off
    /// The last thing that went wrong, until the next successful connection.
    private(set) var problem: String?
    private(set) var accessibilityTrusted = AXIsProcessTrusted()
    private(set) var displays: [Display] = []

    var isOn: Bool {
        get { session != nil && status != .stopping }
        set {
            if newValue { turnOn() } else { Task { await turnOff() } }
        }
    }

    // Settings, kept between launches.
    var panSpeed: Double { didSet { save(panSpeed, "panSpeed") } }
    var zoomSpeed: Double { didSet { save(zoomSpeed, "zoomSpeed") } }
    var rotateSpeed: Double { didSet { save(rotateSpeed, "rotateSpeed") } }
    /// The display's UUID, or empty for the main display.
    var displayChoice: String {
        didSet {
            UserDefaults.standard.set(displayChoice, forKey: "display")
            updateDisplay()
        }
    }

    private let pipeline = InputPipeline()
    /// From switching on until the session's teardown has finished.
    private var session: Task<Void, Never>?

    private static let package = "com.chalish.tabletbridge"

    init() {
        let defaults = UserDefaults.standard
        panSpeed = defaults.object(forKey: "panSpeed") as? Double ?? 1
        zoomSpeed = defaults.object(forKey: "zoomSpeed") as? Double ?? 1
        rotateSpeed = defaults.object(forKey: "rotateSpeed") as? Double ?? 1
        displayChoice = defaults.string(forKey: "display") ?? ""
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
        /// Stays the same across reconnects and restarts, unlike the display's number.
        let id: String
        let name: String
        let number: CGDirectDisplayID
    }

    private func updateDisplay() {
        displays = NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
                  let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue(),
                  let id = CFUUIDCreateString(nil, uuid) as String? else { return nil }
            return Display(id: id, name: screen.localizedName, number: number)
        }
        let number = displays.first { $0.id == displayChoice }?.number ?? CGMainDisplayID()
        let b = CGDisplayBounds(number)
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
        if status == .stopping, let session {
            // Switched back on while switching off: start again once off.
            Task {
                await session.value
                turnOn()
            }
            return
        }
        guard session == nil else { return }
        guard let adb = Adb.find() else {
            problem = "Couldn't find adb. Install it with: brew install android-platform-tools"
            return
        }
        problem = nil
        status = .waitingForTablet
        session = Task { await run(adb) }
    }

    func turnOff() async {
        guard let session else { return }
        if status != .stopping {
            status = .stopping
            session.cancel()
        }
        await session.value
    }

    /// What a session set up, for its teardown to undo.
    private struct Resources {
        var startedAdbServer = false
        var serial: String?
        var forwardedPort: UInt16?
    }

    private func run(_ adb: Adb) async {
        var resources = Resources()
        await connectLoop(adb, &resources)
        // The loop only ends when cancelled. The teardown runs outside that cancellation, so its
        // adb commands still run.
        let done = resources
        await Task.detached { await Self.tearDown(adb, done) }.value
        status = .off
        session = nil
    }

    nonisolated private static func tearDown(_ adb: Adb, _ r: Resources) async {
        if let serial = r.serial {
            let device = adb.on(serial)
            _ = try? await device.run(["shell", "am", "force-stop", package], timeout: .seconds(5))
            if let port = r.forwardedPort { _ = try? await device.run(["forward", "--remove", "tcp:\(port)"], timeout: .seconds(5)) }
        }
        if r.startedAdbServer { _ = try? await adb.run(["kill-server"], timeout: .seconds(5)) }
    }

    /// Shows progress, unless the session is already being switched off.
    private func show(_ status: Status) {
        if self.status != .stopping { self.status = status }
    }

    private func connectLoop(_ adb: Adb, _ r: inout Resources) async {
        // Not cancellable: switching off mid-way would lose whether this started the server, and
        // the teardown needs that to stop it.
        let started = await Task.detached { try? await adb.run(["start-server"]) }.value
        if let started, (started.output + started.errorOutput).contains("daemon started successfully") {
            r.startedAdbServer = true
        }
        while !Task.isCancelled {
            do {
                let device = adb.on(try await waitForTablet(adb))
                r.serial = device.serial
                try await installIfChanged(device)
                show(.starting)
                r.forwardedPort = try await forward(device)
                try await device.run(["shell", "am", "start", "-n", "\(Self.package)/.MainActivity"])
                let name = await deviceName(device)
                try await stream(port: r.forwardedPort!, name: name)
            } catch is CancellationError {
                return
            } catch {
                problem = "\(error)"
            }
            if Task.isCancelled { return }
            if let port = r.forwardedPort, let serial = r.serial {
                _ = try? await adb.on(serial).run(["forward", "--remove", "tcp:\(port)"], timeout: .seconds(5))
                r.forwardedPort = nil
            }
            show(.waitingForTablet)
            try? await Task.sleep(for: .seconds(1))
        }
    }

    /// Waits for a tablet on USB and returns its serial. Wireless connections and emulators don't
    /// count, and the same tablet over Wi-Fi as well as USB can't confuse it.
    private func waitForTablet(_ adb: Adb) async throws -> String {
        while true {
            let result = try await adb.run(["devices", "-l"], timeout: .seconds(5))
            var unauthorized = false
            for line in result.output.split(whereSeparator: \.isNewline).dropFirst() {
                let fields = line.split(whereSeparator: \.isWhitespace)
                guard fields.count >= 2, fields.contains(where: { $0.hasPrefix("usb:") }) else { continue }
                if fields[1] == "device" { return String(fields[0]) }
                if fields[1] == "unauthorized" { unauthorized = true }
            }
            show(unauthorized ? .unauthorized : .waitingForTablet)
            try await Task.sleep(for: .seconds(1))
        }
    }

    /// Installs the tablet app bundled with this one, unless the tablet already has the same APK.
    private func installIfChanged(_ device: Adb) async throws {
        guard let apk = Bundle.main.url(forResource: "TabletBridge", withExtension: "apk"),
              let data = try? Data(contentsOf: apk) else {
            throw Adb.Failure(description: "The tablet app is missing from this app's bundle. Rebuild with scripts/build.sh.")
        }
        let local = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let path = try await device.run(["shell", "pm", "path", Self.package]).output
            .split(whereSeparator: \.isNewline).first { $0.hasPrefix("package:") }?.dropFirst("package:".count)
        if let path {
            let installed = try await device.run(["shell", "sha256sum", String(path)]).output.split(separator: " ").first
            if installed.map(String.init) == local { return }
        }
        show(.installing)
        let result = try await device.run(["install", "-r", apk.path], timeout: .seconds(120))
        guard result.output.contains("Success") else {
            throw Adb.Failure(description: "Couldn't install the tablet app: \((result.errorOutput + result.output).trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    private func forward(_ device: Adb) async throws -> UInt16 {
        let result = try await device.run(["forward", "tcp:0", "localabstract:\(Wire.socketName)"])
        guard let port = UInt16(result.output.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw Adb.Failure(description: "adb couldn't forward a port to the tablet: \(result.errorOutput)")
        }
        return port
    }

    private func deviceName(_ device: Adb) async -> String {
        for command in [["shell", "settings", "get", "global", "device_name"], ["shell", "getprop", "ro.product.model"]] {
            let name = (try? await device.run(command))?.output.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !name.isEmpty && name != "null" { return name }
        }
        return "tablet"
    }

    /// Connects to the tablet app, retrying while it starts up, then streams until the connection
    /// ends (the cable comes out, or the app is closed).
    private func stream(port: UInt16, name: String) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if try await streamOnce(port: port, name: name) { return }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw Adb.Failure(description: "The tablet app didn't answer. Check that it opened on the tablet.")
    }

    /// One connection attempt. Returns whether the tablet app answered.
    private func streamOnce(port: UInt16, name: String) async throws -> Bool {
        let link = TabletLink(port: port, queue: pipeline.queue)
        let pipeline = self.pipeline
        let answered = await withTaskCancellationHandler {
            await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
                link.start(TabletLink.Handlers(
                    connected: { [weak self] in
                        pipeline.attach(link)
                        Task { @MainActor in self?.connected(to: name) }
                    },
                    message: { pipeline.handle($0) },
                    ended: { answered in
                        if answered { pipeline.detach() }
                        done.resume(returning: answered)
                    }))
            }
        } onCancel: {
            link.cancel()
        }
        try Task.checkCancellation()
        return answered
    }

    private func connected(to name: String) {
        // Ignore a connection that finished arriving after the switch went off.
        guard status == .starting else { return }
        status = .connected(name)
        problem = nil
    }
}
