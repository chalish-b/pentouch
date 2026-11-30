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

    /// The flags macOS gives events while these modifiers are down.
    public static func flags(_ modifiers: Shortcut.Modifiers) -> CGEventFlags {
        CGEventFlags(modifierKeys.filter { modifiers.contains($0.0) }.map(\.2))
    }

    // `press` and `release` type a shortcut the way a keyboard does: each modifier goes down before
    // the key and comes back up after it. Apps that follow held modifiers need the releases; Krita,
    // for one, keeps the color sampler on while it thinks Cmd is still down.

    /// Holds a shortcut down until `release(_:)`.
    public func press(_ shortcut: Shortcut) {
        var flags: CGEventFlags = []
        for (modifier, key, flag) in Self.modifierKeys where shortcut.modifiers.contains(modifier) {
            flags.insert(flag)
            post(key, down: true, flags: flags, type: .flagsChanged)
        }
        if !shortcut.isModifierOnly { post(CGKeyCode(shortcut.keyCode), down: true, flags: flags) }
    }

    public func release(_ shortcut: Shortcut) {
        let modifiers = Self.modifierKeys.filter { shortcut.modifiers.contains($0.0) }
        var flags = Self.flags(shortcut.modifiers)
        if !shortcut.isModifierOnly { post(CGKeyCode(shortcut.keyCode), down: false, flags: flags) }
        for (_, key, flag) in modifiers.reversed() {
            flags.remove(flag)
            post(key, down: false, flags: flags, type: .flagsChanged)
        }
    }

    private func post(_ key: CGKeyCode, down: Bool, flags: CGEventFlags, type: CGEventType? = nil) {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down) else { return }
        if let type { event.type = type }
        event.flags = flags
        event.post(tap: .cghidEventTap)
    }
}
