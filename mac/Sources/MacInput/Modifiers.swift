import CoreGraphics
import Foundation
import TabletCore

// The Mac's own keyboard and the bridge's bindings work as two keyboards whose modifier keys work
// together, the way two keyboards plugged into one Mac do: Shift held on either makes ⌘Z typed on
// the other ⇧⌘Z, and a click on the trackpad a Shift-click. A key held on both is one key: pressing
// it on the second keyboard, or letting go of it there while the first still holds it, changes
// nothing, so no app hears it.
//
// macOS doesn't do this for events an app posts. Each event reaches the apps with the modifiers it
// carries and nothing else: the bridge's only with what it puts on them, and the Mac's own only with
// what its keyboard holds. So every event the bridge posts adds what the Mac's keyboard holds
// (`stamp`), and while bindings hold a modifier, `ModifierTap` adds it to the Mac's own events.

/// The modifier keys, as the flags an event carries for them.
enum ModifierKeys {
    /// Each modifier key's code, the modifier it is, whether it's the left one of its pair (which
    /// bindings press), and its flags: the modifier's, and the bit beside it that says which key of
    /// the pair is down.
    static let keys: [(code: CGKeyCode, modifier: Shortcut.Modifiers, left: Bool, flags: CGEventFlags)] = [
        (0x3B, .control, true, CGEventFlags.maskControl.union(CGEventFlags(rawValue: 0x1))),
        (0x3E, .control, false, CGEventFlags.maskControl.union(CGEventFlags(rawValue: 0x2000))),
        (0x3A, .option, true, CGEventFlags.maskAlternate.union(CGEventFlags(rawValue: 0x20))),
        (0x3D, .option, false, CGEventFlags.maskAlternate.union(CGEventFlags(rawValue: 0x40))),
        (0x38, .shift, true, CGEventFlags.maskShift.union(CGEventFlags(rawValue: 0x2))),
        (0x3C, .shift, false, CGEventFlags.maskShift.union(CGEventFlags(rawValue: 0x4))),
        (0x37, .command, true, CGEventFlags.maskCommand.union(CGEventFlags(rawValue: 0x8))),
        (0x36, .command, false, CGEventFlags.maskCommand.union(CGEventFlags(rawValue: 0x10))),
    ]

    /// Every flag that's a modifier key's, Caps Lock included.
    static let mask = keys.reduce(CGEventFlags.maskAlphaShift) { $0.union($1.flags) }

    /// Whether the Mac's own keyboard holds this key. macOS keeps the keys down apart from the
    /// modifiers apps post, so this is the keyboard's alone, never the bindings'. That holds as long
    /// as the bridge posts modifier keys only as `flagsChanged` events, which don't touch it.
    static func macHolds(_ code: CGKeyCode) -> Bool {
        CGEventSource.keyState(.hidSystemState, key: code)
    }

    /// What the Mac's own keyboard holds now. Asked of macOS each time rather than followed from its
    /// events, so it can't go stale. Caps Lock is a lock, not a key held, so it's taken from the
    /// flags every event carries.
    static var mac: CGEventFlags {
        keys.reduce(CGEventSource.flagsState(.hidSystemState).intersection(.maskAlphaShift)) {
            macHolds($1.code) ? $0.union($1.flags) : $0
        }
    }
}

extension CGEventFlags {
    /// The modifiers as the left-hand keys bindings press for them.
    init(_ modifiers: Shortcut.Modifiers) {
        self = ModifierKeys.keys.reduce([]) { $1.left && modifiers.contains($1.modifier) ? $0.union($1.flags) : $0 }
    }
}

extension CGEvent {
    /// Gives an event the bridge posts the modifiers bindings hold and the ones held on the Mac's
    /// keyboard, and marks it as the bridge's, so `ModifierTap` leaves it be.
    func stamp(_ modifiers: Shortcut.Modifiers) {
        flags = flags.subtracting(ModifierKeys.mask).union(CGEventFlags(modifiers)).union(ModifierKeys.mac)
        setIntegerValueField(.eventSourceUserData, value: ModifierTap.tag)
    }
}

/// Adds the modifiers bindings hold to the Mac's own input, the way a second keyboard's would be:
/// with a tablet button holding Shift, keys typed on the Mac's keyboard come out shifted, and clicks
/// are Shift-clicks. Every event on the Mac waits for it, the pen's included, so it's only on while
/// a binding holds a modifier; the rest of the time input reaches the apps without passing through.
public final class ModifierTap: @unchecked Sendable {
    /// In the user data of every event this process posts.
    static let tag = Int64(getpid())

    private let lock = NSLock()
    /// What bindings hold, and the tap, once it's made.
    private var held: CGEventFlags = []
    private var tap: CFMachPort?
    private var runLoop: CFRunLoop?

    public init() {}

    /// Makes the tap ahead of the first modifier a binding holds, so making it doesn't hold up input.
    public func prepare() {
        lock.withLock {
            guard tap == nil, let tap = make() else { return }
            CGEvent.tapEnable(tap: tap, enable: !held.isEmpty)
        }
    }

    /// Call before posting, with what bindings hold.
    public func hold(_ modifiers: Shortcut.Modifiers) {
        let flags = CGEventFlags(modifiers)
        // Under the lock, so the tap's own switching back on after a timeout can't undo it.
        lock.withLock {
            guard flags != held else { return }
            held = flags
            // Made here if `prepare()` couldn't, say before the Accessibility permission was given.
            guard let tap = tap ?? (flags.isEmpty ? nil : make()) else { return }
            CGEvent.tapEnable(tap: tap, enable: !flags.isEmpty)
        }
    }

    /// Removes the tap.
    public func stop() {
        hold([])
        lock.withLock {
            guard let tap, let runLoop else { return }
            CFMachPortInvalidate(tap)
            CFRunLoopStop(runLoop)
            self.tap = nil
            self.runLoop = nil
        }
    }

    /// Makes the tap, on, on a thread of its own. Nil if macOS refuses it, as it does without the
    /// Accessibility permission.
    private func make() -> CFMachPort? {
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: CGEventMask.max, callback: Self.callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return nil }
        let started = DispatchSemaphore(value: 0)
        nonisolated(unsafe) let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        let thread = Thread { [self] in
            runLoop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(runLoop, source, .commonModes)
            started.signal()
            CFRunLoopRun()
        }
        thread.qualityOfService = .userInteractive
        thread.name = "TabletBridge.modifiers"
        thread.start()
        started.wait()
        self.tap = tap
        return tap
    }

    private static let callback: CGEventTapCallBack = { _, type, event, info in
        let me = Unmanaged<ModifierTap>.fromOpaque(info!).takeUnretainedValue()
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // macOS turns a tap off if it's slow to answer; it's still needed while a binding holds.
            me.lock.withLock {
                if let tap = me.tap, !me.held.isEmpty { CGEvent.tapEnable(tap: tap, enable: true) }
            }
        default:
            let held = me.lock.withLock { me.held }
            guard event.getIntegerValueField(.eventSourceUserData) != tag else { break }
            // The Mac's keyboard pressing or letting go of a key a binding holds changes nothing.
            if type == .flagsChanged,
               let key = ModifierKeys.keys.first(where: { Int64($0.code) == event.getIntegerValueField(.keyboardEventKeycode) }),
               held.isSuperset(of: key.flags) {
                return nil
            }
            event.flags.formUnion(held)
        }
        return Unmanaged.passUnretained(event)
    }
}
