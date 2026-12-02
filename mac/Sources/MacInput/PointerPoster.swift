import CoreGraphics
import TabletCore

/// Posts pointer events the way a drawing tablet driver does: proximity events when the pen comes
/// into and leaves range, and mouse events marked as tablet points that carry pressure and tilt
/// while the pen is in range. Apps with tablet support (Krita, Photoshop, Clip Studio) read them as
/// a pen; everything else sees an ordinary mouse. With the pen away, a mouse button pressed by a
/// binding goes out as a plain mouse event where the cursor is. What to post is all `Pointer`'s.
public final class PointerPoster {
    /// Mouse events only: a key event posted through it would count as the Mac's own keyboard
    /// (`ModifierKeys.macHolds`).
    private let source = CGEventSource(stateID: .hidSystemState)

    public init() {}

    public func post(_ e: PointerEvent) {
        let location = e.location.map { CGPoint(x: $0.x, y: $0.y) } ?? CGEvent(source: nil)?.location ?? .zero
        switch e.kind {
        case .enterProximity, .leaveProximity:
            postProximity(entering: e.kind == .enterProximity, at: location, eraser: e.pen?.eraser ?? false, modifiers: e.modifiers)
        case .move: post(.mouseMoved, e, at: location, button: .left)
        case .drag(let button): post(Self.types(button).dragged, e, at: location, button: Self.button(button))
        case .down(let button): post(Self.types(button).down, e, at: location, button: Self.button(button))
        case .up(let button): post(Self.types(button).up, e, at: location, button: Self.button(button))
        }
    }

    private static func button(_ button: PointerEvent.Button) -> CGMouseButton {
        switch button {
        case .left: .left
        case .right: .right
        case .middle: .center
        }
    }

    private static func types(_ button: PointerEvent.Button) -> (down: CGEventType, up: CGEventType, dragged: CGEventType) {
        switch button {
        case .left: (.leftMouseDown, .leftMouseUp, .leftMouseDragged)
        case .right: (.rightMouseDown, .rightMouseUp, .rightMouseDragged)
        case .middle: (.otherMouseDown, .otherMouseUp, .otherMouseDragged)
        }
    }

    /// The tablet's own button bits, for the buttons down.
    private static func tabletButtons(_ buttons: Set<PointerEvent.Button>) -> Int64 {
        (buttons.contains(.left) ? 1 : 0) | (buttons.contains(.right) ? 2 : 0) | (buttons.contains(.middle) ? 4 : 0)
    }

    // Matches what VirtualTablet sends, which Krita, Photoshop and Clip Studio accept.
    private let deviceID: Int64 = 1
    private let wacomPenPointerType: Int64 = 0x0802
    private let capabilities: Int64 = 0x25C7

    private func post(_ type: CGEventType, _ e: PointerEvent, at location: CGPoint, button: CGMouseButton) {
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: location, mouseButton: button)
        else { return }
        event.setIntegerValueField(.mouseEventClickState, value: Int64(e.clicks))
        if let pen = e.pen {
            event.setIntegerValueField(.mouseEventSubtype, value: Int64(CGEventMouseSubtype.tabletPoint.rawValue))
            event.setDoubleValueField(.mouseEventPressure, value: pen.pressure)
            event.setIntegerValueField(.tabletEventPointX, value: Int64(location.x))
            event.setIntegerValueField(.tabletEventPointY, value: Int64(location.y))
            event.setIntegerValueField(.tabletEventPointButtons, value: Self.tabletButtons(e.buttons))
            event.setDoubleValueField(.tabletEventPointPressure, value: pen.pressure)
            event.setDoubleValueField(.tabletEventTiltX, value: pen.tiltX)
            event.setDoubleValueField(.tabletEventTiltY, value: pen.tiltY)
            event.setIntegerValueField(.tabletEventDeviceID, value: deviceID)
        }
        event.stamp(e.modifiers)
        event.post(tap: .cghidEventTap)
    }

    private func postProximity(entering: Bool, at location: CGPoint, eraser: Bool, modifiers: Shortcut.Modifiers) {
        guard let event = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: location, mouseButton: .left)
        else { return }
        event.type = .tabletProximity
        event.setIntegerValueField(.tabletProximityEventDeviceID, value: deviceID)
        event.setIntegerValueField(.tabletProximityEventVendorPointerType, value: wacomPenPointerType)
        event.setIntegerValueField(.tabletProximityEventCapabilityMask, value: capabilities)
        event.setIntegerValueField(.tabletProximityEventPointerType, value: eraser ? 3 : 1)  // NX_TABLET_POINTER_ERASER / PEN
        event.setIntegerValueField(.tabletProximityEventEnterProximity, value: entering ? 1 : 0)
        event.stamp(modifiers)
        event.post(tap: .cghidEventTap)
    }
}
