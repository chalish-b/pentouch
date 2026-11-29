/// Turns raw Linux input events from `getevent` into touch frames and pen activity, for the
/// command-line tool that runs beside VirtualTablet.
///
/// The kernel's multitouch protocol only reports what changed, per slot, and can lose events.
/// This is where those quirks are handled, so the recognizer only ever sees whole frames.
public struct GeteventFrames {
    public var touchscreenDevice: String?
    public var penDevice: String?

    private var slot = 0
    private var slots: [Int: Slot] = [:]
    private var palmDown = false
    private var penInRange = false
    /// Whether we saw the panel go from nothing touching to touching, so the current touch session
    /// was watched from its start.
    private var watchedFromEmpty = false

    public init(touchscreenDevice: String? = nil, penDevice: String? = nil) {
        self.touchscreenDevice = touchscreenDevice
        self.penDevice = penDevice
    }

    public mutating func process(_ event: InputEvent) -> TabletInput? {
        if event.device == penDevice {
            if event.type == EventType.key && event.code == EventCode.penInRange {
                penInRange = event.value != 0
            }
            return .pen(time: event.time, inRange: penInRange)
        }
        guard event.device == touchscreenDevice else { return nil }

        switch (event.type, event.code) {
        case (EventType.abs, EventCode.mtSlot):
            slot = Int(event.value)
        case (EventType.abs, EventCode.mtTrackingID):
            slots[slot, default: Slot()].trackingID = event.value == -1 ? nil : Int(event.value)
        case (EventType.abs, EventCode.mtPositionX):
            slots[slot, default: Slot()].x = Double(event.value)
        case (EventType.abs, EventCode.mtPositionY):
            slots[slot, default: Slot()].y = Double(event.value)
        case (EventType.key, EventCode.samsungPalm):
            palmDown = event.value != 0
        case (EventType.key, EventCode.btnTouch):
            if event.value != 0 {
                watchedFromEmpty = true
            } else {
                // Nothing is touching the panel any more. Clearing everything here means a lost
                // lift event can't leave a finger stuck forever.
                for slot in slots.keys { slots[slot]!.trackingID = nil }
                palmDown = false
                watchedFromEmpty = false
            }
        case (EventType.syn, EventCode.synReport):
            let fingers = slots.values.compactMap { slot in
                slot.trackingID.map { Finger(id: $0, position: slot.position) }
            }
            return .touch(TouchFrame(time: event.time, fingers: fingers, watchedFromStart: watchedFromEmpty, canceled: palmDown))
        default:
            break
        }
        return nil
    }
}

/// One multitouch slot. The slot outlives the finger in it: the kernel only sends values that
/// changed, so a new finger landing exactly where the slot's last one lifted arrives without any
/// position at all, and inherits the slot's last known position.
private struct Slot {
    var trackingID: Int?
    var x: Double?
    var y: Double?

    var position: Point? {
        guard let x, let y else { return nil }
        return Point(x: x, y: y)
    }
}
