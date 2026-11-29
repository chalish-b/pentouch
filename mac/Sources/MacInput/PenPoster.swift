import AppKit
import CoreGraphics
import TabletCore

/// Sends pen events to macOS the way a drawing tablet driver does: proximity events when the pen
/// comes into and leaves range, and mouse events marked as tablet points that carry pressure and
/// tilt. Apps with tablet support (Krita, Photoshop, Clip Studio) read them as a pen; everything
/// else sees an ordinary mouse. The side button is the right mouse button.
public final class PenPoster {
    private let source = CGEventSource(stateID: .hidSystemState)
    private var lastClick: (time: TimeInterval, location: Point, count: Int64)?

    public init() {}

    public func post(_ e: PenEvent) {
        let location = CGPoint(x: e.location.x, y: e.location.y)
        switch e.kind {
        case .enterProximity, .leaveProximity:
            postProximity(entering: e.kind == .enterProximity, at: location, eraser: e.eraser)
            return
        case .tipDown: post(.leftMouseDown, e, at: location, button: .left, clicks: click(at: e.location))
        case .tipUp: post(.leftMouseUp, e, at: location, button: .left, clicks: lastClick?.count ?? 1)
        case .buttonDown: post(.rightMouseDown, e, at: location, button: .right, clicks: 1)
        case .buttonUp: post(.rightMouseUp, e, at: location, button: .right, clicks: 1)
        case .move:
            if e.tip {
                post(.leftMouseDragged, e, at: location, button: .left, clicks: lastClick?.count ?? 1)
            } else if e.button {
                post(.rightMouseDragged, e, at: location, button: .right, clicks: 1)
            } else {
                post(.mouseMoved, e, at: location, button: .left, clicks: 0)
            }
        }
    }

    /// Counts quick taps in the same spot as double and triple clicks, like a mouse.
    private func click(at location: Point) -> Int64 {
        let now = ProcessInfo.processInfo.systemUptime
        var count: Int64 = 1
        if let last = lastClick, now - last.time < NSEvent.doubleClickInterval,
           hypot(location.x - last.location.x, location.y - last.location.y) < 6 {
            count = last.count + 1
        }
        lastClick = (now, location, count)
        return count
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
        event.setIntegerValueField(.tabletEventPointButtons, value: (e.tip ? 1 : 0) | (e.button ? 2 : 0))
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
