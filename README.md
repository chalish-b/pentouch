# PenTouch

Use an Android tablet with a pen as a screenless drawing tablet for your Mac, over USB.

Nothing is mirrored to the tablet. It shows a black screen with an outline of your drawing area and your buttons, and you look at your Mac's display while you draw. Everything is set up on the Mac; the tablet app has no settings.

<!-- Short clip: a hand drawing and gesturing on the tablet beside Krita's canvas panning, zooming and rotating at once -->

## What it does

The pen reaches Mac apps as a real tablet pen, with pressure, tilt, hover and the side button. You can also switch off clicking with the pen tip so it only moves the pointer, which is useful for rhythm games like osu! where you click with the keyboard.

Your other hand uses the same tablet. By default, two-finger tap undoes and three-finger tap redoes. Two-finger pan, pinch and twist work like a trackpad in any app that supports trackpad gestures.

In Krita, trackpad gestures only pan, zoom or rotate one at a time. PenTouch includes a Krita plugin that takes two-finger motion directly, so you can pan, zoom and rotate the canvas all at once around your fingers, like on a touchscreen.

In the Mac app's Settings window, you can bind two-, three- and four-finger taps, the pen's side button, and a row of on-tablet buttons you add yourself. Each can press a keyboard shortcut, modifier keys on their own, or a mouse button. The side button and on-tablet buttons can either hold what they press while you hold them, or press it once.

<!-- Screenshot: the Settings window -->

You can move and resize the drawing area with your fingers right on the tablet. It keeps your display's shape.

<!-- Photo or screenshot: the tablet while the drawing area is being adjusted -->

All of these settings belong to a profile, so each app or kind of work can have its own setup. You switch profiles by hand from the menu bar.

PenTouch is a single menu bar app. Opening it connects to the tablet and puts the tablet app on it by itself; switching it off closes the tablet app and leaves nothing running. Everything runs over USB, with no Wi-Fi, no account, and no internet permission on the tablet app.

## Why it works this way

- Android tablets and Macs only, over USB only. There is a plugin for Krita only, though other apps can connect through the documented protocol.
- Only fingers press the on-tablet buttons. The pen always draws, even over them.
- No smoothing and no added delay on the pen.
- Few settings, and no separate pressure curve, since drawing apps have their own.

## What you need

- macOS 15 or later (the download is for Apple silicon Macs).
- A tablet with Android 14 or later and an active pen. Tested on one Samsung tablet with an S Pen; others should work, but haven't been tried.
- `adb`, Google's tool for talking to Android devices over USB. With [Homebrew](https://brew.sh) installed, open Terminal and run `brew install android-platform-tools`.
- Krita 5, if you want the Krita plugin.

## Installing

1. Install `adb` with Homebrew (`brew install android-platform-tools`).
2. On your tablet, turn on USB debugging: go to Settings → About tablet → Software information (on Samsung) and tap Build number seven times, then go to Settings → Developer options and turn on USB debugging.
3. Download PenTouch from the [Releases](https://github.com/chalish-b/pentouch/releases) page, unzip it, and move it to Applications.
4. The first time you open it, macOS will block it because it isn't notarized by Apple (that requires a paid developer account). Open it once, then go to System Settings → Privacy & Security and click Open Anyway.
5. Allow PenTouch under Accessibility when asked. It needs that to send pen and key input.
6. Plug in the tablet and allow USB debugging when the tablet asks. PenTouch installs its tablet app and connects.
7. For Krita: download the plugin zip from the same Releases page. In Krita, go to Tools → Scripts → Import Python Plugin from File, pick the zip, turn it on when asked, and restart Krita.

To update later, download the new version the same way. The tablet app updates itself on the next connection.

## Development

Building from source, running tests, and recording sessions are covered in [docs/development.md](docs/development.md).

The tablet-to-Mac wire protocol and the local socket protocol for gesture clients (like the Krita plugin) are in [docs/protocol.md](docs/protocol.md).

## License

MIT. See [LICENSE](LICENSE).
