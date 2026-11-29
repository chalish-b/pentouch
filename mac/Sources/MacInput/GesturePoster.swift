import CoreGraphics
import TabletCore

/// Turns gestures into macOS input: shortcuts for taps, and the same scroll, magnify and rotate
/// events a Magic Trackpad sends, so any app with trackpad support pans, zooms and rotates.
/// Pan, zoom and rotate go to whatever is under the cursor, which is wherever the pen last hovered;
/// the undo and redo shortcuts go to the frontmost app.
public final class GesturePoster {
    /// Multipliers on the fingers' own zoom and rotation; negative flips the direction.
    public var zoomScale = 1.0
    public var rotateScale = 1.0
    private var scrollRemainder = (x: 0.0, y: 0.0)
    /// Where pan, zoom and rotate happen while the fingers are followed together.
    private var anchor: CGPoint?

    public init() {}

    /// `screen` turns a pan in the gesture's pixels into screen points.
    public func post(_ gesture: Gesture, screen: (_ dx: Double, _ dy: Double) -> (x: Double, y: Double)) {
        switch gesture {
        case .focus:
            break  // needs a position on screen: see `focus(at:)`
        case .tap(2): shortcut(key: keyZ, modifiers: [keyCommand])              // undo
        case .tap(3): shortcut(key: keyZ, modifiers: [keyCommand, keyShift])    // redo
        case .tap: break

        case .panBegan:
            scrollRemainder = (0, 0)
        case .panEnded:
            scrollRemainder = (0, 0)
            anchor = nil
        case .pan(let dx, let dy):
            let delta = screen(dx, dy)
            scroll(x: delta.x, y: delta.y)

        case .zoomBegan: trackpadGesture(hidZoom, phase: phaseBegan)
        case .zoom(let scale): trackpadGesture(hidZoom, phase: phaseChanged, zoom: (scale - 1) * zoomScale)
        case .zoomEnded: trackpadGesture(hidZoom, phase: phaseEnded)

        // The tablet measures clockwise, trackpad rotation is counter-clockwise.
        case .rotateBegan: trackpadGesture(hidRotate, phase: phaseBegan)
        case .rotate(let degrees): trackpadGesture(hidRotate, phase: phaseChanged, rotate: -degrees * rotateScale)
        case .rotateEnded: trackpadGesture(hidRotate, phase: phaseEnded)
        }
    }

    // MARK: - Events

    private let keyZ: CGKeyCode = 0x06
    private let keyCommand: CGKeyCode = 0x37
    private let keyShift: CGKeyCode = 0x38
    private let modifierFlags: [CGKeyCode: CGEventFlags] = [0x37: .maskCommand, 0x38: .maskShift]

    /// Types a shortcut the way a keyboard does: each modifier goes down before the key and comes
    /// back up after it. Apps that follow held modifiers need the releases; Krita, for one, keeps
    /// the color sampler on while it thinks Cmd is still down.
    private func shortcut(key: CGKeyCode, modifiers: [CGKeyCode]) {
        var flags: CGEventFlags = []
        for modifier in modifiers {
            flags.insert(modifierFlags[modifier]!)
            post(modifier, down: true, flags: flags, type: .flagsChanged)
        }
        post(key, down: true, flags: flags)
        post(key, down: false, flags: flags)
        for modifier in modifiers.reversed() {
            flags.remove(modifierFlags[modifier]!)
            post(modifier, down: false, flags: flags, type: .flagsChanged)
        }
    }

    /// Moves the cursor to the point between the fingers. Apps zoom and rotate around the cursor,
    /// so this is what keeps the canvas under the fingers when they pan, zoom and rotate together.
    public func focus(at point: CGPoint) {
        anchor = point
        CGWarpMouseCursorPosition(point)
    }

    private func post(_ key: CGKeyCode, down: Bool, flags: CGEventFlags, type: CGEventType? = nil) {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down) else { return }
        if let type { event.type = type }
        event.flags = flags
        event.post(tap: .cghidEventTap)
    }

    /// Pixel scrolling, with the content following the fingers. Scroll events only carry whole
    /// pixels, so the fractions are carried over to the next event.
    private func scroll(x: Double, y: Double) {
        scrollRemainder.x += x
        scrollRemainder.y += y
        let wx = scrollRemainder.x.rounded(.towardZero), wy = scrollRemainder.y.rounded(.towardZero)
        guard wx != 0 || wy != 0 else { return }
        scrollRemainder.x -= wx
        scrollRemainder.y -= wy
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(wy), wheel2: Int32(wx), wheel3: 0)
        else { return }
        if let anchor { event.location = anchor }
        event.post(tap: .cghidEventTap)
    }

    // Trackpad gestures have no public API. These are the private CGEvent fields macOS itself uses
    // for them (the same ones tools like Mac Mouse Fix rely on).
    private let fieldEventType = CGEventField(rawValue: 55)!
    private let fieldGestureType = CGEventField(rawValue: 110)!
    private let fieldZoom = CGEventField(rawValue: 113)!
    private let fieldRotate = CGEventField(rawValue: 114)!
    private let fieldPhase = CGEventField(rawValue: 132)!
    private let eventTypeGesture: Int64 = 29
    private let hidZoom: Int64 = 8
    private let hidRotate: Int64 = 5
    private let phaseBegan: Int64 = 1
    private let phaseChanged: Int64 = 2
    private let phaseEnded: Int64 = 4

    private func trackpadGesture(_ type: Int64, phase: Int64, zoom: Double = 0, rotate: Double = 0) {
        guard let event = CGEvent(source: nil) else { return }
        event.setIntegerValueField(fieldEventType, value: eventTypeGesture)
        event.setIntegerValueField(fieldGestureType, value: type)
        event.setIntegerValueField(fieldPhase, value: phase)
        if type == hidZoom { event.setDoubleValueField(fieldZoom, value: zoom) }
        if type == hidRotate { event.setDoubleValueField(fieldRotate, value: rotate) }
        if let anchor { event.location = anchor }
        event.post(tap: .cghidEventTap)
    }
}
