import CoreGraphics
import TabletCore

/// Does what taps and tablet buttons are bound to: types a shortcut into the frontmost app, or
/// clicks a mouse button where the cursor is.
public final class ActionPoster {
    public init() {}

    public func post(_ action: PadAction) {
        switch action {
        case .shortcut(let shortcut): post(shortcut)
        case .click(let button): click(button)
        }
    }

    private func click(_ button: PadAction.MouseButton) {
        let location = CGEvent(source: nil)?.location ?? .zero
        let (down, up, mouseButton): (CGEventType, CGEventType, CGMouseButton) = switch button {
        case .right: (.rightMouseDown, .rightMouseUp, .right)
        case .middle: (.otherMouseDown, .otherMouseUp, .center)
        }
        for type in [down, up] {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: location, mouseButton: mouseButton)?
                .post(tap: .cghidEventTap)
        }
    }

    // Left-hand modifier keys, in the order a hand presses them.
    private let modifierKeys: [(Shortcut.Modifiers, CGKeyCode, CGEventFlags)] = [
        (.control, 0x3B, .maskControl),
        (.option, 0x3A, .maskAlternate),
        (.shift, 0x38, .maskShift),
        (.command, 0x37, .maskCommand),
    ]

    /// Types a shortcut the way a keyboard does: each modifier goes down before the key and comes
    /// back up after it. Apps that follow held modifiers need the releases; Krita, for one, keeps
    /// the color sampler on while it thinks Cmd is still down.
    private func post(_ shortcut: Shortcut) {
        let modifiers = modifierKeys.filter { shortcut.modifiers.contains($0.0) }
        var flags: CGEventFlags = []
        for (_, key, flag) in modifiers {
            flags.insert(flag)
            post(key, down: true, flags: flags, type: .flagsChanged)
        }
        post(CGKeyCode(shortcut.keyCode), down: true, flags: flags)
        post(CGKeyCode(shortcut.keyCode), down: false, flags: flags)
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
