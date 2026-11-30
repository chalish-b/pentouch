import CoreGraphics
import TabletCore

/// Presses what taps, tablet buttons and the side button are bound to: a shortcut, typed into the
/// frontmost app, or a mouse button where the cursor is. The pen's mouse buttons are `PenPoster`'s.
public final class ActionPoster {
    public init() {}

    /// Presses it and lets go at once.
    public func post(_ action: PadAction) {
        switch action {
        case .shortcut(let shortcut): press(shortcut); release(shortcut)
        case .click(let button): click(button)
        }
    }

    private func click(_ button: PadAction.MouseButton) {
        let location = CGEvent(source: nil)?.location ?? .zero
        let (down, up, mouseButton): (CGEventType, CGEventType, CGMouseButton) = switch button {
        case .left: (.leftMouseDown, .leftMouseUp, .left)
        case .right: (.rightMouseDown, .rightMouseUp, .right)
        case .middle: (.otherMouseDown, .otherMouseUp, .center)
        }
        for type in [down, up] {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: location, mouseButton: mouseButton)?
                .post(tap: .cghidEventTap)
        }
    }

    // Left-hand modifier keys, in the order a hand presses them.
    private static let modifierKeys: [(Shortcut.Modifiers, CGKeyCode, CGEventFlags)] = [
        (.control, 0x3B, .maskControl),
        (.option, 0x3A, .maskAlternate),
        (.shift, 0x38, .maskShift),
        (.command, 0x37, .maskCommand),
    ]

    /// Modifiers held down by shortcuts pressed and not yet let go. Every key event carries them,
    /// as on a keyboard: with a button holding Shift, a tap that types A types a capital.
    public private(set) var held: CGEventFlags = []

    // `press` and `release` type a shortcut the way a keyboard does: each modifier goes down before
    // the key and comes back up after it. Apps that follow held modifiers need the releases; Krita,
    // for one, keeps the color sampler on while it thinks Cmd is still down.

    /// Holds a shortcut down until `release(_:)`.
    public func press(_ shortcut: Shortcut) {
        for (modifier, key, flag) in Self.modifierKeys where shortcut.modifiers.contains(modifier) {
            held.insert(flag)
            post(key, down: true, flags: held, type: .flagsChanged)
        }
        if !shortcut.isModifierOnly { post(CGKeyCode(shortcut.keyCode), down: true, flags: held) }
    }

    public func release(_ shortcut: Shortcut) {
        if !shortcut.isModifierOnly { post(CGKeyCode(shortcut.keyCode), down: false, flags: held) }
        for (modifier, key, flag) in Self.modifierKeys.reversed() where shortcut.modifiers.contains(modifier) {
            held.remove(flag)
            post(key, down: false, flags: held, type: .flagsChanged)
        }
    }

    private func post(_ key: CGKeyCode, down: Bool, flags: CGEventFlags, type: CGEventType? = nil) {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down) else { return }
        if let type { event.type = type }
        event.flags = flags
        event.post(tap: .cghidEventTap)
    }
}
