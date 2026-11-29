import CoreGraphics
import TabletCore

/// Sends pen events to macOS the way a drawing tablet driver does: proximity events when the pen
/// comes into and leaves range, and mouse events marked as tablet points that carry pressure and
/// tilt. Apps with tablet support (Krita, Photoshop, Clip Studio) read them as a pen; everything
/// else sees an ordinary mouse. The side button is a mouse button, the right one unless told
/// otherwise, or none.
public final class PenPoster {
    public var sideButton: CGMouseButton? = .right
    /// The mouse button the side button holds down, chosen when it went down, so a change of
    /// setting mid-press can't leave a mouse button held down.
    private var held: CGMouseButton?
    private let source = CGEventSource(stateID: .hidSystemState)

    public init() {}

    public func post(_ e: PenEvent) {
        let location = CGPoint(x: e.location.x, y: e.location.y)
        switch e.kind {
        case .enterProximity, .leaveProximity:
            postProximity(entering: e.kind == .enterProximity, at: location, eraser: e.eraser)
            return
        case .tipDown: post(.leftMouseDown, e, at: location, button: .left, clicks: Int64(e.clicks))
        case .tipUp: post(.leftMouseUp, e, at: location, button: .left, clicks: Int64(e.clicks))
        case .buttonDown:
            held = sideButton
            if held == .right { post(.rightMouseDown, e, at: location, button: .right, clicks: 1) }
            if held == .center { post(.otherMouseDown, e, at: location, button: .center, clicks: 1) }
        case .buttonUp:
            if held == .right { post(.rightMouseUp, e, at: location, button: .right, clicks: 1) }
            if held == .center { post(.otherMouseUp, e, at: location, button: .center, clicks: 1) }
            held = nil
        case .move:
            if e.tip {
                post(.leftMouseDragged, e, at: location, button: .left, clicks: Int64(e.clicks))
            } else if e.button && held == .right {
                post(.rightMouseDragged, e, at: location, button: .right, clicks: 1)
            } else if e.button && held == .center {
                post(.otherMouseDragged, e, at: location, button: .center, clicks: 1)
            } else {
                post(.mouseMoved, e, at: location, button: .left, clicks: 0)
            }
        }
    }

    /// The tablet's own button bits: the tip, and the side button as the mouse button it holds.
    private func tabletButtons(_ e: PenEvent) -> Int64 {
        let side: Int64 = switch held {
        case .right: 2
        case .center: 4
        default: 0
        }
        return (e.tip ? 1 : 0) | (e.button ? side : 0)
    }

    // Matches what VirtualTablet sends, which Krita, Photoshop and Clip Studio accept.
    private let deviceID: Int64 = 1
    private let wacomPenPointerType: Int64 = 0x0802
    private let capabilities: Int64 = 0x25C7

    private func post(_ type: CGEventType, _ e: PenEvent, at location: CGPoint, button: CGMouseButton, clicks: Int64) {
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: location, mouseButton: button)
        else { return }
        event.setIntegerValueField(.mouseEventSubtype, value: Int64(CGEventMouseSubtype.tabletPoint.rawValue))
        event.setIntegerValueField(.mouseEventClickState, value: clicks)
        event.setDoubleValueField(.mouseEventPressure, value: e.pressure)
        event.setIntegerValueField(.tabletEventPointX, value: Int64(location.x))
        event.setIntegerValueField(.tabletEventPointY, value: Int64(location.y))
        event.setIntegerValueField(.tabletEventPointButtons, value: tabletButtons(e))
        event.setDoubleValueField(.tabletEventPointPressure, value: e.pressure)
        event.setDoubleValueField(.tabletEventTiltX, value: e.tiltX)
        event.setDoubleValueField(.tabletEventTiltY, value: e.tiltY)
        event.setIntegerValueField(.tabletEventDeviceID, value: deviceID)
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
