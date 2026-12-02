import Foundation

/// A key going down or up, for the Mac to post.
public struct KeyEvent: Equatable, Sendable {
    /// A macOS virtual key code.
    public var keyCode: UInt16
    public var down: Bool
    /// A modifier key, which goes out as a change of the modifiers.
    public var isModifier: Bool
    /// The modifiers down after it, which it carries.
    public var modifiers: Shortcut.Modifiers
    /// A held key going down again by itself, as a keyboard repeats it.
    public var isRepeat = false
}

/// The keys that bindings hold down, as one keyboard. Every input pressing a shortcut presses it
/// here, so a key is down while any input holds it, as a real key is, and comes up only when the
/// last one lets go: two bindings sharing Shift, or the same shortcut, don't let go of it for each
/// other. Every press still does its shortcut: its key goes down again even if another input
/// already holds it, so a tap on redo redoes while a button holds undo.
///
/// A shortcut goes down the way a hand types it: each modifier before the key, and back up after
/// it. Apps that follow held modifiers need the releases; Krita, for one, keeps the color sampler on
/// while it thinks Cmd is still down.
///
/// A held key repeats, as macOS repeats a real one: the last key pressed, until it comes up, and
/// never a modifier. macOS only repeats keys from a keyboard, not posted ones, so its owner times
/// the repeats with `repeatID` and `repeatKey(_:)`.
public struct Keyboard {
    /// Left-hand modifier keys, in the order a hand presses them.
    private static let modifierKeys: [(Shortcut.Modifiers, UInt16)] = [
        (.control, 0x3B), (.option, 0x3A), (.shift, 0x38), (.command, 0x37),
    ]

    /// How many inputs hold each key, by key code.
    private var held: [UInt16: Int] = [:]
    /// The key that repeats, numbered by press, so a late repeat for an earlier press does nothing.
    private var repeating: (key: UInt16, press: Int)?
    private var presses = 0

    /// The modifiers down. Every key, mouse and gesture event carries them, as on a keyboard: with
    /// a button holding Shift, a tap that types A types a capital.
    public var modifiers: Shortcut.Modifiers {
        Self.modifierKeys.reduce(into: []) { if held[$1.1] != nil { $0.insert($1.0) } }
    }

    public init() {}

    /// The press repeating, if a key is held: call `repeatKey(_:)` with it after the repeat delay.
    public var repeatID: Int? { repeating?.press }

    /// The held key going down again, if `press` is still the one repeating.
    public func repeatKey(_ press: Int) -> KeyEvent? {
        guard let repeating, repeating.press == press else { return nil }
        return KeyEvent(keyCode: repeating.key, down: true, isModifier: false, modifiers: modifiers, isRepeat: true)
    }

    /// Holds a shortcut down until `release(_:)`.
    public mutating func press(_ shortcut: Shortcut) -> [KeyEvent] {
        var out: [KeyEvent] = []
        for (modifier, key) in Self.modifierKeys where shortcut.modifiers.contains(modifier) {
            if hold(key) {
                out.append(KeyEvent(keyCode: key, down: true, isModifier: true, modifiers: modifiers))
            }
        }
        if !shortcut.isModifierOnly {
            // A fresh press even if the key is already down, not a repeat: apps drop repeats for
            // actions that shouldn't repeat, and this press should still do its shortcut.
            _ = hold(shortcut.keyCode)
            presses += 1
            repeating = (shortcut.keyCode, presses)
            out.append(KeyEvent(keyCode: shortcut.keyCode, down: true, isModifier: false, modifiers: modifiers))
        }
        return out
    }

    public mutating func release(_ shortcut: Shortcut) -> [KeyEvent] {
        var out: [KeyEvent] = []
        if !shortcut.isModifierOnly, letGo(shortcut.keyCode) {
            // Another key held from before doesn't take over: a keyboard repeats only the last.
            if repeating?.key == shortcut.keyCode { repeating = nil }
            out.append(KeyEvent(keyCode: shortcut.keyCode, down: false, isModifier: false, modifiers: modifiers))
        }
        for (modifier, key) in Self.modifierKeys.reversed() where shortcut.modifiers.contains(modifier) {
            if letGo(key) {
                out.append(KeyEvent(keyCode: key, down: false, isModifier: true, modifiers: modifiers))
            }
        }
        return out
    }

    /// Returns whether the key went down: whether nothing held it yet.
    private mutating func hold(_ key: UInt16) -> Bool {
        held[key, default: 0] += 1
        return held[key] == 1
    }

    /// Returns whether the key came up: whether this was the last input holding it.
    private mutating func letGo(_ key: UInt16) -> Bool {
        guard let count = held[key] else { return false }
        held[key] = count > 1 ? count - 1 : nil
        return count == 1
    }
}
