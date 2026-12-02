import CoreGraphics
import TabletCore

/// Turns gestures into the same scroll, magnify and rotate events a Magic Trackpad sends, so any
/// app with trackpad support pans, zooms and rotates. They go to whatever is under the cursor,
/// which is wherever the pen last hovered.
public final class GesturePoster {
    /// Multipliers on the fingers' own zoom and rotation; negative flips the direction.
    public var zoomScale = 1.0
    public var rotateScale = 1.0
    private var scrollRemainder = (x: 0.0, y: 0.0)

    public init() {}

    /// `screen` turns a pan in the gesture's pixels into screen points. `modifiers` are the ones
    /// bindings hold; the ones held on the Mac's keyboard are added (`stamp`).
    public func post(_ gesture: Gesture, modifiers: Shortcut.Modifiers = [],
                     screen: (_ dx: Double, _ dy: Double) -> (x: Double, y: Double)) {
        switch gesture {
        // Trackpad events can't carry these: they only go to apps that ask for raw gestures.
        case .transformBegan, .transform, .transformEnded: break
        // What a tap types is up to whoever binds it.
        case .tap: break

        case .panBegan, .panEnded:
            scrollRemainder = (0, 0)
        case .pan(let dx, let dy):
            let delta = screen(dx, dy)
            scroll(x: delta.x, y: delta.y, modifiers)

        case .zoomBegan: trackpadGesture(hidZoom, phase: phaseBegan, modifiers)
        case .zoom(let scale): trackpadGesture(hidZoom, phase: phaseChanged, zoom: (scale - 1) * zoomScale, modifiers)
        case .zoomEnded: trackpadGesture(hidZoom, phase: phaseEnded, modifiers)

        // The tablet measures clockwise, trackpad rotation is counter-clockwise.
        case .rotateBegan: trackpadGesture(hidRotate, phase: phaseBegan, modifiers)
        case .rotate(let degrees): trackpadGesture(hidRotate, phase: phaseChanged, rotate: -degrees * rotateScale, modifiers)
        case .rotateEnded: trackpadGesture(hidRotate, phase: phaseEnded, modifiers)
        }
    }

    // MARK: - Events

    /// Pixel scrolling, with the content following the fingers. Scroll events only carry whole
    /// pixels, so the fractions are carried over to the next event.
    private func scroll(x: Double, y: Double, _ modifiers: Shortcut.Modifiers) {
        scrollRemainder.x += x
        scrollRemainder.y += y
        let wx = scrollRemainder.x.rounded(.towardZero), wy = scrollRemainder.y.rounded(.towardZero)
        guard wx != 0 || wy != 0 else { return }
        scrollRemainder.x -= wx
        scrollRemainder.y -= wy
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(wy), wheel2: Int32(wx), wheel3: 0)
        else { return }
        event.stamp(modifiers)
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

    private func trackpadGesture(_ type: Int64, phase: Int64, zoom: Double = 0, rotate: Double = 0, _ modifiers: Shortcut.Modifiers) {
        guard let event = CGEvent(source: nil) else { return }
        event.setIntegerValueField(fieldEventType, value: eventTypeGesture)
        event.setIntegerValueField(fieldGestureType, value: type)
        event.setIntegerValueField(fieldPhase, value: phase)
        if type == hidZoom { event.setDoubleValueField(fieldZoom, value: zoom) }
        if type == hidRotate { event.setDoubleValueField(fieldRotate, value: rotate) }
        event.stamp(modifiers)
        event.post(tap: .cghidEventTap)
    }
}
