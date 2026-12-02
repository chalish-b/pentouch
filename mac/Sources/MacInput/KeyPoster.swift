import CoreGraphics
import TabletCore

/// Posts key events, typed into the frontmost app as a keyboard types them. Which keys go down and
/// up is all `Keyboard`'s; the modifiers held on the Mac's own keyboard are added (`stamp`).
public final class KeyPoster {
    public init() {}

    public func post(_ e: KeyEvent) {
        // A modifier key the Mac's keyboard holds too is already down, and stays down after.
        if e.isModifier && ModifierKeys.macHolds(CGKeyCode(e.keyCode)) { return }
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(e.keyCode), keyDown: e.down) else { return }
        if e.isModifier { event.type = .flagsChanged }
        if e.isRepeat { event.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        event.stamp(e.modifiers)
        event.post(tap: .cghidEventTap)
    }
}
