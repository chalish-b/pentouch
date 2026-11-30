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
        /// More than one device is plugged in and none has been chosen.
        case chooseDevice
        case unauthorized
        case installing
        case starting
        case connected(String)
        case stopping
    }

    private(set) var status = Status.off
    /// The last thing that went wrong, until the next successful connection.
    private(set) var problem: String?
    /// Why apps can't ask for gestures as raw motion, if they can't. Unrelated to the tablet.
    private(set) var clientsProblem: String?
    private(set) var accessibilityTrusted = AXIsProcessTrusted()
    private(set) var displays: [Display] = []

    var isOn: Bool {
        get { session != nil && status != .stopping }
        set {
            if newValue { turnOn() } else { Task { await turnOff() } }
        }
    }

    /// Devices plugged in over USB, while switched on.
    private(set) var devices: [Device] = []
    /// The serial of the device to use, or empty to use whichever one is plugged in. Choosing
    /// another device while connected switches over to it.
    var deviceChoice: String {
        didSet {
            UserDefaults.standard.set(deviceChoice, forKey: "device")
            if let name = devices.first(where: { $0.id == deviceChoice })?.name {
                UserDefaults.standard.set(name, forKey: "deviceName")
            }
            if let active = activeSerial, active != deviceChoice, status != .stopping {
                Task {
                    await turnOff()
                    if !quitting { turnOn() }
                }
            }
        }
    }
    /// The chosen device's name, remembered for when it isn't plugged in.
    var deviceChoiceName: String { UserDefaults.standard.string(forKey: "deviceName") ?? deviceChoice }

    /// The display's UUID, or empty for the main display.
    var displayChoice: String {
        didSet {
            UserDefaults.standard.set(displayChoice, forKey: "display")
            updateDisplay()
        }
    }

    /// Each with its own taps, pen button, tablet buttons and drawing area. Saved as they change.
    private(set) var profiles: Profiles {
        didSet {
            guard profiles != oldValue else { return }
            if let data = try? JSONEncoder().encode(profiles) { UserDefaults.standard.set(data, forKey: "profiles") }
            if profiles.settings != oldValue.settings { pipeline.setSettings(profiles.settings) }
        }
    }

    /// The selected profile's settings, the ones in use.
    var settings: PadSettings {
        get { profiles.settings }
        set { profiles.settings = newValue }
    }

    /// The selected profile's name.
    var profileName: String {
        get { profiles.name }
        set { profiles.name = newValue }
    }

    /// The selected profile. Switching applies its settings straight away.
    var profileID: UUID {
        get { profiles.selectedID }
        set { if canChangeProfile { profiles.select(newValue) } }
    }

    /// Whether the selected profile can change: not while the area is being adjusted, since Done
    /// saves the area into whichever profile is selected then.
    var canChangeProfile: Bool { !adjustingArea }

    /// Adds a copy of the selected profile and switches to it.
    func addProfile() {
        if canChangeProfile { profiles.addCopy() }
    }

    func deleteProfile(_ id: UUID) {
        if canChangeProfile { profiles.delete(id) }
    }

    /// The drawing area is being adjusted on the tablet, as the input pipeline last said.
    private(set) var adjustingArea = false

    private let pipeline = InputPipeline()
    /// Set once the app starts quitting, so nothing switches the bridge back on.
    var quitting = false
    /// The device the session is using, once it picked one.
    private var activeSerial: String?
    /// Names already asked for, by serial: asking takes an adb command.
    private var deviceNames: [String: String] = [:]
    /// From switching on until the session's teardown has finished.
    private var session: Task<Void, Never>?

    private static let package = "com.chalish.tabletbridge"

    init() {
        let defaults = UserDefaults.standard
        displayChoice = defaults.string(forKey: "display") ?? ""
        deviceChoice = defaults.string(forKey: "device") ?? ""
        profiles = Self.loadProfiles(defaults)
        pipeline.setSettings(profiles.settings)
        pipeline.watchAdjusting { [weak self] change in
            Task { @MainActor in
                guard let self else { return }
                switch change {
                case .started:
                    self.adjustingArea = true
                case .ended(let saved):
                    self.adjustingArea = false
                    if let saved { self.settings.area = saved.placement }
                }
            }
        }
        updateDisplay()
        pipeline.startGestureClients { [weak self] problem in
            Task { @MainActor in self?.clientsProblem = problem }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateDisplay() }
        }
    }

    /// The saved profiles. Settings saved before there were profiles become the first one, which is
    /// saved straight away so it keeps its id. The old settings stay where they were, for an older
    /// build to read.
    private static func loadProfiles(_ defaults: UserDefaults) -> Profiles {
        if let saved = defaults.data(forKey: "profiles") {
            if let profiles = try? JSONDecoder().decode(Profiles.self, from: saved) { return profiles }
            // Kept aside rather than overwritten at the next change, in case a later version can
            // read it.
            defaults.set(saved, forKey: "unreadableProfiles")
        }
        var profiles = Profiles()
        if let saved = defaults.data(forKey: "settings") {
            if let settings = try? JSONDecoder().decode(PadSettings.self, from: saved) {
                profiles = Profiles(settings: settings)
            } else {
                defaults.set(saved, forKey: "unreadableSettings")
            }
        }
        if let data = try? JSONEncoder().encode(profiles) { defaults.set(data, forKey: "profiles") }
        return profiles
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

    // MARK: - Drawing area

    /// Lets the fingers move and resize the drawing area on the tablet, until Done there or
    /// `finishAdjustingArea()`.
    func adjustArea() {
        pipeline.startAdjusting()
    }

    func finishAdjustingArea() {
        pipeline.finishAdjusting()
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
        // Before anything else talks to adb, so this knows whether it was the one to start the
        // server. Not cancellable: switching off mid-way would lose that, and the teardown needs it.
        let started = await Task.detached { try? await adb.run(["start-server"]) }.value
        if let started, (started.output + started.errorOutput).contains("daemon started successfully") {
            resources.startedAdbServer = true
        }
        let watcher = Task { await watchDevices(adb) }
        await connectLoop(adb, &resources)
        watcher.cancel()
        await watcher.value
        devices = []
        activeSerial = nil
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
        while !Task.isCancelled {
            do {
                let device = adb.on(try await waitForTablet())
                r.serial = device.serial
                activeSerial = device.serial
                try await installIfChanged(device)
                show(.starting)
                r.forwardedPort = try await forward(device)
                try await device.run(["shell", "am", "start", "-n", "\(Self.package)/.MainActivity"])
                let name = deviceNames[device.serial!] ?? "tablet"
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

    // MARK: - Devices

    struct Device: Identifiable, Hashable {
        /// The serial number.
        let id: String
        let name: String
        /// False until USB debugging is allowed on the device.
        let authorized: Bool
    }

    /// Keeps `devices` up to date. Only USB counts: wireless connections and emulators are left
    /// alone, and the same tablet over Wi-Fi as well as USB can't confuse it.
    private func watchDevices(_ adb: Adb) async {
        while !Task.isCancelled {
            if let result = try? await adb.run(["devices", "-l"], timeout: .seconds(5)) {
                var found: [Device] = []
                for line in result.output.split(whereSeparator: \.isNewline).dropFirst() {
                    let fields = line.split(whereSeparator: \.isWhitespace)
                    guard fields.count >= 2, fields.contains(where: { $0.hasPrefix("usb:") }) else { continue }
                    let serial = String(fields[0]), authorized = fields[1] == "device"
                    let model = fields.first { $0.hasPrefix("model:") }.map { $0.dropFirst(6).replacingOccurrences(of: "_", with: " ") }
                    if authorized && deviceNames[serial] == nil {
                        deviceNames[serial] = await deviceName(adb.on(serial))
                    }
                    found.append(Device(id: serial, name: deviceNames[serial] ?? model ?? serial, authorized: authorized))
                }
                if found != devices { devices = found }
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    /// The device to connect to: the chosen one if it's plugged in, or the only one plugged in if
    /// none was chosen. A chosen device that's missing is waited for, rather than switching to
    /// whatever else is plugged in, and a device still waiting for USB debugging to be allowed
    /// counts as plugged in, so the other one isn't taken for the only one.
    private var selectedDevice: Device? {
        let device = deviceChoice.isEmpty ? (devices.count == 1 ? devices[0] : nil) : devices.first { $0.id == deviceChoice }
        return device?.authorized == true ? device : nil
    }

    /// Whether the menu should offer a choice of devices.
    var offersDeviceChoice: Bool {
        devices.count > 1 || (!deviceChoice.isEmpty && !devices.isEmpty && !devices.contains { $0.id == deviceChoice })
    }

    /// Waits until there's a device to use and returns its serial.
    private func waitForTablet() async throws -> String {
        while true {
            if let device = selectedDevice { return device.id }
            if deviceChoice.isEmpty && devices.count > 1 {
                show(.chooseDevice)
            } else if devices.contains(where: { !$0.authorized }) {
                show(.unauthorized)
            } else {
                show(.waitingForTablet)
            }
            try await Task.sleep(for: .milliseconds(300))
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
