import CoreGraphics
import TabletCore

/// Sends pen events to macOS the way a drawing tablet driver does: proximity events when the pen
/// comes into and leaves range, and mouse events marked as tablet points that carry pressure and
/// tilt. Apps with tablet support (Krita, Photoshop, Clip Studio) read them as a pen; everything
/// else sees an ordinary mouse. Bindings hold mouse buttons down here with `press(_:)`, so the pen
/// drags with them like a mouse would.
public final class PenPoster {
    /// Modifiers held down by bindings: the pen's events carry them, as a mouse's do while modifier
    /// keys are held.
    public var modifiers: CGEventFlags = []
    /// The mouse button a binding holds down.
    private var held: CGMouseButton?
    /// The last pen event posted while the pen is in range, where a press lands.
    private var last: PenEvent?
    /// Where a press lands: where the pen is, or the cursor while the pen is out of range.
    private var here: CGPoint {
        last.map { CGPoint(x: $0.location.x, y: $0.location.y) } ?? CGEvent(source: nil)?.location ?? .zero
    }
    private let source = CGEventSource(stateID: .hidSystemState)

    public init() {}

    public func post(_ e: PenEvent) {
        let location = CGPoint(x: e.location.x, y: e.location.y)
        last = e.kind == .leaveProximity ? nil : e
        switch e.kind {
        case .enterProximity, .leaveProximity:
            postProximity(entering: e.kind == .enterProximity, at: location, eraser: e.eraser)
        case .tipDown: post(.leftMouseDown, e, at: location, button: .left, clicks: Int64(e.clicks))
        case .tipUp: post(.leftMouseUp, e, at: location, button: .left, clicks: Int64(e.clicks))
        case .move, .buttonDown, .buttonUp:
            if e.tip {
                post(.leftMouseDragged, e, at: location, button: .left, clicks: Int64(e.clicks))
            } else if let held {
                post(Self.types(held).dragged, e, at: location, button: held, clicks: 1)
            } else {
                post(.mouseMoved, e, at: location, button: .left, clicks: 0)
            }
        }
    }

    /// Holds a mouse button down where the pen is, until `release(_:)`. The side button and the
    /// tablet's buttons both press here, so the pen drags with what they hold.
    public func press(_ button: PadAction.MouseButton) {
        let button = Self.button(button)
        held = button
        post(Self.types(button).down, last, at: here, button: button, clicks: 1)
    }

    public func release(_ button: PadAction.MouseButton) {
        held = nil
        let button = Self.button(button)
        post(Self.types(button).up, last, at: here, button: button, clicks: 1)
    }

    private static func button(_ button: PadAction.MouseButton) -> CGMouseButton {
        switch button {
        case .left: .left
        case .right: .right
        case .middle: .center
        }
    }

    private static func types(_ button: CGMouseButton) -> (down: CGEventType, up: CGEventType, dragged: CGEventType) {
        switch button {
        case .left: (.leftMouseDown, .leftMouseUp, .leftMouseDragged)
        case .right: (.rightMouseDown, .rightMouseUp, .rightMouseDragged)
        default: (.otherMouseDown, .otherMouseUp, .otherMouseDragged)
        }
    }

    /// The tablet's own button bits: the tip's click, and the mouse button a binding holds.
    private func tabletButtons(_ e: PenEvent?) -> Int64 {
        let side: Int64 = switch held {
        case .left: 1
        case .right: 2
        case .center: 4
        default: 0
        }
        return (e?.tip == true ? 1 : 0) | side
    }

    // Matches what VirtualTablet sends, which Krita, Photoshop and Clip Studio accept.
    private let deviceID: Int64 = 1
    private let wacomPenPointerType: Int64 = 0x0802
    private let capabilities: Int64 = 0x25C7

    private func post(_ type: CGEventType, _ e: PenEvent?, at location: CGPoint, button: CGMouseButton, clicks: Int64) {
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: location, mouseButton: button)
        else { return }
        event.setIntegerValueField(.mouseEventSubtype, value: Int64(CGEventMouseSubtype.tabletPoint.rawValue))
        event.setIntegerValueField(.mouseEventClickState, value: clicks)
        event.setDoubleValueField(.mouseEventPressure, value: e?.pressure ?? 0)
        event.setIntegerValueField(.tabletEventPointX, value: Int64(location.x))
        event.setIntegerValueField(.tabletEventPointY, value: Int64(location.y))
        event.setIntegerValueField(.tabletEventPointButtons, value: tabletButtons(e))
        event.setDoubleValueField(.tabletEventPointPressure, value: e?.pressure ?? 0)
        event.setDoubleValueField(.tabletEventTiltX, value: e?.tiltX ?? 0)
        event.setDoubleValueField(.tabletEventTiltY, value: e?.tiltY ?? 0)
        event.setIntegerValueField(.tabletEventDeviceID, value: deviceID)
        event.flags.formUnion(modifiers)
        event.post(tap: .cghidEventTap)
    }

    private func postProximity(entering: Bool, at location: CGPoint, eraser: Bool) {
        guard let event = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: location, mouseButton: .left)
        else { return }
        event.type = .tabletProximity
        event.setIntegerValueField(.tabletProximityEventDeviceID, value: deviceID)
        event.setIntegerValueField(.tabletProximityEventVendorPointerType, value: wacomPenPointerType)
        event.setIntegerValueField(.tabletProximityEventCapabilityMask, value: capabilities)
        event.setIntegerValueField(.tabletProximityEventPointerType, value: eraser ? 3 : 1)  // NX_TABLET_POINTER_ERASER / PEN
        event.setIntegerValueField(.tabletProximityEventEnterProximity, value: entering ? 1 : 0)
        event.post(tap: .cghidEventTap)
    }
}
