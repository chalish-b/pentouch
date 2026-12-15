# PenTouch

Turns an Android tablet with a pen into a screenless drawing tablet for the Mac, over USB. You look at the monitor while one hand draws with the pen, and the other uses finger gestures and buttons on the same tablet. It's made for drawing every day, mainly in Krita, and it's opinionated on purpose: Android and macOS only, USB only, and a plugin for Krita only.

If `AGENTS.local.md` exists, read it too. It holds the maintainer's own setup and working habits, and isn't in the repo.

## Principles

- **The drawing experience comes first.** Pen input stays immediate and exact, with no smoothing, dead zones or held-back movement, even when that would fix something elsewhere in macOS. For example, a sliding second tap can turn a Finder double-click into a drag, and that's accepted.
- **The Android app is a thin sensor.** It reports every sample and decides nothing, so everything is set up on the Mac and tuning never needs a new APK. The pen's own hover pointer stays visible on the tablet.
- **No app-specific code in the bridge.** It doesn't check which app is in front and has no special cases for named apps. Gestures go to every app as trackpad events, and an app that can do better connects as a gesture client and claims raw motion (see `docs/protocol.md`). What's specific to an app belongs in that app's plugin.
- **What apps receive from the pen follows the physical pen.** Position, pressure, tilt and contact always come from the pen itself. Settings and bindings only decide which key or mouse button gets pressed.
- **"Off" leaves nothing behind.** Off, Quit and SIGTERM close the tablet app, remove the port forward, and stop adb's server if PenTouch started it. There are no background services or launch agents: one switch, in one app.
- **Settings stay minimal.** Don't add one speculatively. Gesture speed sliders existed and were removed as unneeded.

## Gestures

- **Raw motion pivots around the fingers, not the cursor**, and starts as soon as the touch can't be a tap. It has no rotation snapping or extra thresholds, because it should feel like a touchscreen.
- **In Krita, two-finger gestures always move the active canvas**, wherever the cursor is, over dockers too. Scrolling dockers with the fingers isn't a goal. A gesture that begins beyond the canvas's edge pivots around the nearest point on the canvas, set once per gesture, so pans still follow the fingers past the edge.

## Buttons and bindings

- **Tablet buttons are pressed by fingers only.** The pen always draws, even over the button row. The row starts at the tablet's top-right corner and grows leftwards, and the only layout setting is the list of buttons.
- **Every binding acts like a key, whatever it's bound to:** a shortcut, modifiers on their own, or a mouse button. A button either holds its binding down until it's let go of, or presses it once as it goes down, chosen with its Hold checkbox. Don't add other modes, or special cases for particular keys or mouse buttons.
- **Defaults follow what an action is for.** Shortcuts start as once, since most are one-off commands like undo. Mouse buttons and modifiers alone start as held, since holding is their point. Finger taps are always once, because they're only recognized as the fingers lift, and the pen's tip always holds.
- **Inputs that press the same key or mouse button share it as one real key.** It goes down with the first and stays down until the last lets go. Each press of a shortcut still does it.
- **No guards for button presses** (palm rejection, delays) until a real problem shows up in use. The row is far from the drawing hand, so there's been nothing to guard against.

## Profiles

- **Each profile holds all the settings;** only the device and the display are global. None is special: "Default" is just the first one, and the only rule is that one always exists.
- **Profiles are switched by hand.** Switching with the front app is a possible follow-up, not a rejected idea.

## Krita

- **Never poll on Krita's UI thread.** Anything the plugin runs there competes with the strokes being drawn: a check every 100 ms was enough to turn curves into straight segments, with the pen and the mouse alike. React to Qt's signals and events instead, and keep expensive lookups to moments when nobody is drawing, such as the start of a gesture.
- **Krita takes one trackpad gesture at a time** and drops scrolling during it. That's why raw motion and the plugin exist, and no tuning of trackpad events fixes it.
- **Krita only loads plugin changes after a restart.**

## Working on it

- **The tablet is a real device someone may be drawing on.** Don't run adb, open apps or send input without asking.
- **Diagnose from recordings before changing thresholds or logic.** Run the app with `PENTOUCH_RECORD=<file>` and have the person repeat what went wrong. The recording replays through the same code the app runs, and can become a test fixture.
- **Keep the same signing certificate between builds, and don't switch to ad-hoc signing.** macOS ties the Accessibility permission to the signature, so a new one means allowing the app again.
- **`targetSdk` stays at 35.** From 36 on, Android ignores orientation locks on large screens.
