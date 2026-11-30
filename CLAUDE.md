# Tablet Bridge

Turns an Android tablet with a pen into a screenless drawing tablet for the Mac. It's made for drawing while looking at the monitor, mainly in Krita.

VirtualTablet is still installed and used now and then. `tablet-draw.sh` runs it with the `tablet-gestures` tool, which reads gestures with `getevent` and shares the recognizer through `GeteventFrames`. Keep that path working.

## Decisions to keep

- **The drawing experience comes first.** Pen input must stay immediate and exact, with no smoothing, dead zones or held-back movement, even when that would fix something elsewhere in macOS. For example, a sliding second tap can turn a Finder double-click into a drag, and that's accepted.
- **The Android app is a thin sensor.** It reports every sample and decides nothing, so tuning never needs a new APK. It keeps `targetSdk` 35 because from 36 on, Android ignores orientation locks on large screens. The S Pen's own hover pointer must stay visible on the tablet; the user asked for it.
- **No app-specific code in the bridge.** Gestures go to every app as trackpad events. Apps that can do better connect as gesture clients and claim raw motion (see `docs/protocol.md`). The user rejected the bridge checking which app is in front, and rejected special cases for named apps. App knowledge belongs in that app's plugin.
- **Raw motion pivots around the fingers, not the cursor.** It starts as soon as the touch can't be a tap, with no rotation snapping or extra thresholds. Add those only if the user asks after using it. In Krita, a gesture that begins with the fingers beyond the canvas's edge pivots around the nearest point on the canvas, set once per gesture so pans still follow the fingers past the edge.
- **The Krita plugin claims the gestures whenever Krita is the active app, wherever the cursor is.** Two-finger gestures always move the active canvas, over dockers too; the user doesn't want to scroll dockers with fingers. This replaced claiming only while the cursor was over a canvas.
- **Tablet buttons are pressed by fingers only.** The pen always draws, even over the button row; the user turned down pen presses. The row sits at the tablet's top-right corner and grows leftwards, and the only layout setting is the list of buttons.
- **Every binding acts like a key, whatever it's bound to.** A shortcut, modifiers on their own and a mouse button all behave the same way. Tablet buttons and the side button hold their binding down from press to release, so a quick tap presses and lets go, and keeping the finger or button down holds it. Finger taps press and let go at once, since they're only recognized as the fingers lift. Don't split this into separate tap and hold kinds of button, or add settings for it: the user rejected that as needless complexity for what is one behavior, as on a keyboard. Don't add special cases for particular keys or mouse buttons either, even where two inputs press the same one at once, like the tip and a side button on Left Click; the user expects what that does. Don't build palm rejection, delays or other guards for button presses before a real problem shows up in use: the row is far from the drawing hand, and in the user's testing, finger presses don't even register while the pen hovers.
- **"Off" leaves nothing behind.** Off, Quit and SIGTERM close the tablet app, remove the port forward, and stop adb's server only if Tablet Bridge started it. The user doesn't want background services, launch agents or anything always on. One switch, in one app.
- **Profiles are switched by hand.** Each profile holds all the settings (taps, pen, tablet buttons, drawing area); only the device and display are global. None is special: "Default" is just the first one, and the only rule is that one always exists. New profiles copy the selected one. Switching from the front app was deferred, not rejected (see `TODO.md`). `Bridge` refuses profile changes while the area is being adjusted, since Done saves the area into whichever profile is selected then.
- **Settings stay minimal.** The gesture speed sliders and the gestures-together switch were removed as unneeded. Don't add settings speculatively.

## Things learned the hard way

- **Never poll on Krita's UI thread.** Anything the plugin runs there competes with the strokes being drawn: a 100 ms check that searched Krita's widget tree was enough to turn curves into straight segments, with the pen and the mouse alike. React to Qt's signals and events instead, and keep expensive lookups to moments when the user isn't drawing, such as the start of a gesture.
- **Krita takes one trackpad gesture at a time.** Its shortcut matcher runs one native gesture and drops scrolling while it's active. That's why raw motion and the plugin exist; no tuning of trackpad events fixes it.
- **Krita's Python API has a quirk in the canvas view position.** `Canvas.setPreferredCenter` and `preferredCenter` convert with zoom only, but Krita applies the value as an offset along the screen's axes, after rotation and mirroring. The plugin therefore corrects the pan in widget coordinates. It pins one image point per gesture, so Krita's snapping of the view to device pixels can't stall slow pans. It also learns the zoom units and the rotation direction from what Krita actually does.
- **The pen's tilt convention** was matched against VirtualTablet's output for the same pen posture.
- **Android reports the pen leaving hover range just before the tip touches down.** The tracker holds hover exits (and lifts) back for a moment, so apps don't see the pen leave and return on every stroke.
- **Raw `getevent` input has kernel quirks:** positions aren't resent for repeated taps in the same spot, and lifts can be lost. These live only in `GeteventFrames`, never in the recognizer.

## Working on it

- **Build with `scripts/build.sh`.** It builds the APK with Android Studio's JDK, uses Xcode's `/usr/bin/swift` (the swiftly toolchain first on `PATH` doesn't work with the installed SDK), installs the app and the Krita plugin, and restarts a running app. The Mac app reinstalls the APK on the tablet whenever its hash changes. Krita only loads plugin changes after a restart.
- **The app is signed with the self-signed "tablet-gestures local signing" certificate** so its Accessibility permission survives rebuilds. Don't switch to ad-hoc signing.
- **The tablet is a real device the user may be drawing on.** Don't run adb, open apps, or send input while they're testing; ask them to run a test instead. They'll happily draw or gesture on request.
- **Diagnose from recordings before changing thresholds or logic.** Run the app with `TABLET_BRIDGE_RECORD=<file>` and ask the user to repeat what went wrong. Real recordings are also test fixtures. Most past fixes came from replaying one.
- **Review before handing work over.** The user tests only after reviews are settled, not while they run.
