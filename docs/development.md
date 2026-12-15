# Development

## Building

```
scripts/build.sh
```

It needs Xcode with Swift 6.3 or later, and Android Studio. It builds both apps, installs PenTouch to `~/Applications` with the tablet app inside, and copies the Krita plugin into Krita's plugin folder. The first time, enable the plugin in Krita's Python Plugin Manager and restart Krita. A running PenTouch is quit first and reopened afterwards, and installs the new tablet app by itself.

The first build makes a self-signed certificate, "PenTouch local signing", and keeps it in your login keychain. macOS asks for your login password to use it: choose Always Allow. Every build is signed with it, because macOS ties the Accessibility permission to the app's signature. macOS lists the certificate as untrusted, which doesn't matter: it only has to stay the same.

`scripts/build.sh --package` makes the downloads for a release in `dist/` instead of installing.

## Tests

```
cd mac && swift test
```

Gestures and pen handling live in `TabletCore`, which sends no macOS input, so most tests replay recordings from a real tablet.

To record a session, for tuning or a new test, quit PenTouch and start it like this:

```
PENTOUCH_RECORD=~/Desktop/session.txt ~/Applications/PenTouch.app/Contents/MacOS/PenTouch
```

The recording has every pen and finger sample, and every change on the Mac that affects them, so it replays through the same code the app runs.

## How it fits together

The tablet app reports every pen and finger sample over USB and draws what the Mac tells it to. Everything else happens on the Mac. [protocol.md](protocol.md) describes the messages between the two, and how another app can take two-finger gestures as raw motion, like the Krita plugin does.
