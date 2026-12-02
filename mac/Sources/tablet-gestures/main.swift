import ApplicationServices
import Foundation
import MacInput
import TabletCore

struct Settings {
    var dryRun = false
    var verbose = false
    var replay: String?
    /// Multipliers on top of the defaults; negative values flip a direction.
    var panScale = 1.0
    var zoomScale = 1.0
    var rotateScale = 1.0

    static let usage = """
    Usage: tablet-gestures [options]

    Turns finger gestures on an Android tablet (connected with adb) into Mac input:
      two-finger tap      undo (Cmd+Z)
      three-finger tap    redo (Cmd+Shift+Z)
      two-finger drag     pan (trackpad scrolling)
      pinch               zoom (trackpad pinch)
      twist               rotate (trackpad rotation)
    Fingers are ignored while the pen is in range or a palm is on the screen.

    Options:
      --pan-scale X       pan speed multiplier (default 1, negative flips direction)
      --zoom-scale X      zoom speed multiplier (default 1)
      --rotate-scale X    rotation speed multiplier (default 1, negative flips direction)
      --dry-run           print gestures instead of sending them to the Mac
      --verbose           print gestures while sending them
      --replay FILE       print the gestures in a recorded `getevent -t` or `-lt` capture
    """

    init(arguments: [String]) {
        var args = arguments.makeIterator()
        func number(_ flag: String) -> Double {
            guard let value = args.next().flatMap(Double.init), value.isFinite else { Self.fail("\(flag) needs a number") }
            return value
        }
        while let arg = args.next() {
            switch arg {
            case "--dry-run": dryRun = true
            case "--verbose": verbose = true
            case "--replay":
                guard let file = args.next() else { Self.fail("--replay needs a file") }
                replay = file
            case "--pan-scale": panScale = number(arg)
            case "--zoom-scale": zoomScale = number(arg)
            case "--rotate-scale": rotateScale = number(arg)
            case "-h", "--help": print(Self.usage); exit(0)
            default: Self.fail("unknown option \(arg)")
            }
        }
        // Pan so the canvas moves with the fingers: the tablet's surface is mapped onto the whole
        // display, so one panel pixel along its long side covers this many screen points.
        let display = CGDisplayBounds(CGMainDisplayID())
        panScale *= max(display.width, display.height) / Self.panelLongSide
    }

    /// Long side of the tablet's touch panel, in panel pixels.
    static let panelLongSide = 2304.0

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("tablet-gestures: \(message)\n\n\(usage)\n".utf8))
        exit(2)
    }
}

/// Prints a line per gesture: taps directly, and each pan, zoom or rotation as a total when it ends.
struct GestureLog {
    private var pan = (x: 0.0, y: 0.0)
    private var zoom = 1.0
    private var rotation = 0.0

    mutating func log(_ gesture: Gesture) {
        switch gesture {
        case .tap(let n): say("\(n)-finger tap")
        case .panBegan: pan = (0, 0)
        case .pan(let dx, let dy): pan.x += dx; pan.y += dy
        case .panEnded: say(String(format: "pan %+.0f, %+.0f px", pan.x, pan.y))
        case .zoomBegan: zoom = 1
        case .zoom(let scale): zoom *= scale
        case .zoomEnded: say(String(format: "zoom ×%.2f", zoom))
        case .rotateBegan: rotation = 0
        case .rotate(let degrees): rotation += degrees
        case .rotateEnded: say(String(format: "rotate %+.0f°", rotation))
        case .transformBegan, .transform, .transformEnded: break  // only for apps that ask for raw motion
        }
    }

    private func say(_ text: String) {
        let time = Date.now.formatted(date: .omitted, time: .standard)
        print("[\(time)] \(text)")
    }
}

let settings = Settings(arguments: Array(CommandLine.arguments.dropFirst()))
setvbuf(stdout, nil, _IOLBF, 0)

if let path = settings.replay {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { Settings.fail("can't read \(path)") }
    var parser = GeteventParser()
    var frames: GeteventFrames?
    var recognizer = GestureRecognizer()
    var log = GestureLog()
    for line in text.split(whereSeparator: \.isNewline) {
        guard let event = parser.parse(line) else { continue }
        if frames == nil {
            frames = GeteventFrames(touchscreenDevice: parser.touchscreenDevice, penDevice: parser.penDevice)
        }
        guard let input = frames!.process(event) else { continue }
        recognizer.process(input).forEach { log.log($0) }
    }
    exit(0)
}

if !settings.dryRun && !AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) {
    Settings.fail("""
        needs Accessibility access to send input. Allow the app you're running this from (e.g. Terminal) \
        in System Settings → Privacy & Security → Accessibility, then run it again.
        """)
}

let rotation = RotationWatcher()
let keys = KeyPoster()
var keyboard = Keyboard()
/// This tool has no settings: taps are always undo and redo.
let taps: [Int: Shortcut] = [2: .undo, 3: .redo]
let poster: GesturePoster? = settings.dryRun ? nil : {
    let poster = GesturePoster()
    poster.zoomScale = settings.zoomScale
    poster.rotateScale = settings.rotateScale
    return poster
}()
var log = GestureLog()

@MainActor func handle(_ gesture: Gesture) {
    if poster != nil, case .tap(let fingers) = gesture, let shortcut = taps[fingers] {
        for e in keyboard.press(shortcut) + keyboard.release(shortcut) { keys.post(e) }
    }
    poster?.post(gesture) { dx, dy in
        let d = screenDelta(dx, dy, rotation: rotation.current)
        return (d.dx * settings.panScale, d.dy * settings.panScale)
    }
    if settings.dryRun || settings.verbose { log.log(gesture) }
}

// On Ctrl+C or a kill from a launcher script, stop adb with us instead of leaving it attached.
let quitSignals = [SIGINT, SIGTERM].map { number in
    signal(number, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
    source.setEventHandler {
        TabletConnection.stop()
        exit(0)
    }
    source.resume()
    return source
}

print("Waiting for the tablet…")
while true {
    var parser = GeteventParser()
    var frames = GeteventFrames()
    var recognizer = GestureRecognizer()
    do {
        for try await line in TabletConnection.lines() {
            let event = parser.parse(line)
            // getevent lists its devices before any events; pick up the touchscreen and pen from that.
            if frames.touchscreenDevice == nil, let device = parser.touchscreenDevice {
                frames.touchscreenDevice = device
                print("Connected, listening for gestures.")
                if poster != nil { rotation.start() }
            }
            if frames.penDevice == nil { frames.penDevice = parser.penDevice }
            guard let event, let input = frames.process(event) else { continue }
            recognizer.process(input).forEach(handle)
        }
    } catch {
        print("Lost the tablet connection: \(error.localizedDescription)")
    }
    // Close a zoom or rotation the disconnect interrupted, so the app isn't left mid-gesture.
    recognizer.finish().forEach(handle)
    print("Tablet disconnected, waiting for it to come back…")
    try? await Task.sleep(for: .seconds(2))
}
