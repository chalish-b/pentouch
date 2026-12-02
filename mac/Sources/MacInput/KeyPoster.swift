import CoreGraphics
import TabletCore

/// Posts key events, typed into the frontmost app as a keyboard types them. Which keys go down and
/// up is all `Keyboard`'s.
public final class KeyPoster {
    public init() {}

    public func post(_ e: KeyEvent) {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(e.keyCode), keyDown: e.down) else { return }
        if e.isModifier { event.type = .flagsChanged }
        if e.isRepeat { event.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        event.flags = CGEventFlags(e.modifiers)
        event.post(tap: .cghidEventTap)
    }
}

extension CGEventFlags {
    init(_ modifiers: Shortcut.Modifiers) {
        self = []
        if modifiers.contains(.control) { insert(.maskControl) }
        if modifiers.contains(.option) { insert(.maskAlternate) }
        if modifiers.contains(.shift) { insert(.maskShift) }
        if modifiers.contains(.command) { insert(.maskCommand) }
    }
}
