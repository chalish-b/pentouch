# Tablet ↔ Mac protocol

The Android app is a thin sensor: it reports every pen and finger sample, and the Mac decides what they mean. All recognition, mapping and settings live on the Mac, so tuning never needs a new APK.

## Transport

The Android app listens on the abstract Unix socket `tabletbridge`. The Mac reaches it over USB with `adb forward tcp:<port> localabstract:tabletbridge` and connects to `127.0.0.1:<port>`. One Mac connection at a time. The app keeps the screen awake only while a Mac is connected, and closes itself when that connection ends; the Mac opens it again with `am start` on its next connection.

adb accepts the TCP connection even before the app listens, then closes it. So the Mac treats a connection as established only once it has received `hello`, and retries otherwise.

## Framing

Every message is `type: u8`, `length: u16`, then `length` bytes of payload. Numbers are big-endian; floats are IEEE 754 single precision. A reader skips messages with an unknown type, and ignores extra payload bytes past the fields it knows, so either side can add fields at the end.

Times are Android's `uptime` clock in nanoseconds (`MotionEvent.getEventTimeNanos`), the same clock for pen and fingers. Positions are in pixels of the app's fullscreen view, in its current orientation (always landscape).

## Tablet → Mac

### `hello` (1)

Sent first on every connection, and again whenever the view changes size.

| Field | Type | |
|---|---|---|
| version | u16 | Protocol version, currently 1 |
| width | u16 | View width in pixels |
| height | u16 | View height in pixels |
| xdpi | f32 | Physical pixels per inch, horizontally |
| ydpi | f32 | Physical pixels per inch, vertically |

### `touch` (2)

One frame of finger input: every finger on the screen after this event, so a lifted finger is simply absent. A `MotionEvent` with batched history sends one frame per historical sample first.

| Field | Type | |
|---|---|---|
| time | i64 | ns |
| flags | u8 | bit 0 `began`: the first finger of a touch session just landed (`ACTION_DOWN`). bit 1 `canceled`: Android withdrew this touch, e.g. as a palm (`ACTION_CANCEL`, or a lift flagged `FLAG_CANCELED`). |
| count | u8 | Number of fingers |
| fingers | count × (id: u8, x: f32, y: f32) | Android pointer ids, stable while the finger stays down |

### `pen` (3)

One pen sample. Batched history is sent as separate samples, oldest first.

| Field | Type | |
|---|---|---|
| time | i64 | ns |
| action | u8 | 0 hover enter, 1 hover move, 2 hover exit, 3 down, 4 move, 5 up, 6 cancel. A side-button press or release is sent as a move (4) while touching, otherwise a hover move (1). |
| x, y | f32 | |
| pressure | f32 | 0–1 while touching, 0 while hovering |
| tilt | f32 | Radians from perpendicular (`AXIS_TILT`) |
| orientation | f32 | Radians, direction the pen's top points, clockwise from up (`AXIS_ORIENTATION`) |
| buttons | u8 | bit 0: side button held |
| tool | u8 | 1 pen tip, 2 eraser |

## Mac → tablet

### `layout` (17)

What the tablet shows: the outline of the part of the view that maps onto the Mac display, and the buttons along its top edge. Sent whenever any of it changes, including a button being pressed or let go. The Mac decides everything here; the tablet only draws it, and keeps reporting every touch, buttons included. Until the first one arrives, the tablet shows nothing.

| Field | Type | |
|---|---|---|
| flags | u8 | bit 0 `adjusting`: the area is being moved and resized, so it's drawn lit up, as something to drag |
| area | 4 × f32 | left, top, right, bottom, in view pixels. Zero width or height shows no outline. |
| count | u8 | Number of buttons |
| buttons | count × (frame: 4 × f32, flags: u8, length: u8, title: `length` bytes of UTF-8) | `frame` is left, top, right, bottom in view pixels. Flags bit 0: pressed. Bit 1: inactive, drawn dimmed (the user's buttons while the area is adjusted). |
| caption | length: u8, then `length` bytes of UTF-8 | Shown in the middle of the area, e.g. how to adjust it. Empty shows nothing. |

# Gesture clients

Separate from the tablet link above, this is how Mac apps can take two-finger gestures as raw motion. By default Tablet Bridge sends gestures to every app as trackpad events: scrolling, pinching and rotating, one at a time. Trackpad events can't carry all three at once around a point, so an app that can apply them itself connects here and claims the gestures. While it holds a claim, each new two-finger gesture goes to it as raw motion instead of as trackpad events, panning, zooming and rotating at once around the point between the fingers. Tablet Bridge knows nothing about which apps those are.

Tablet Bridge listens on the Unix socket `~/Library/Application Support/Tablet Bridge/gestures.sock` while it runs. Messages both ways are JSON objects, one per line. Positions are global screen points (top-left origin of the main display, as Cocoa's flipped and Qt's global coordinates are).

## Client → Tablet Bridge

`{"t": "claim", "on": true}` claims the gestures, `{"t": "claim", "on": false}` gives them back. A client claims while it wants them, typically while its app is active, so gestures in other apps stay trackpad gestures. Claim on events such as the app gaining or losing focus rather than by polling: polling on an app's UI thread competes with its input. When several clients claim, the latest to do so gets them. The choice is made once per touch session, when the first finger lands, and a closed connection drops its claim.

## Tablet Bridge → client

- `{"t": "begin", "x": …, "y": …}`: a two-finger gesture started, with the point between the fingers.
- `{"t": "move", "fx": …, "fy": …, "tx": …, "ty": …, "s": …, "r": …}`: the point between the fingers moved from `f` to `t`, the fingers spread by factor `s`, and twisted `r` degrees clockwise. Applied as a touchscreen would, what was under `f` ends up under `t`. If the client falls behind, Tablet Bridge merges the moves it couldn't send yet into one.
- `{"t": "end"}`: the fingers lifted, or the pen came into range.

Finger taps (undo and redo, unless set otherwise) do what they're bound to as usual, claimed or not.
