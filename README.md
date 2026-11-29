# Tablet Bridge

Turns an Android tablet with a pen (tested on a Samsung tablet with an S Pen) into a screenless drawing tablet for the Mac, over USB. The pen arrives as a real tablet pen, with pressure, tilt, hover and the side button as a right click, mapped onto a Mac display. Finger gestures on the tablet work like a trackpad: two-finger tap to undo, three-finger tap to redo, and two-finger pan, pinch and twist.

Apps that can apply pan, zoom and rotation at once, like on a touchscreen, can ask for the gestures as raw motion instead of trackpad events. The included Krita plugin does that for Krita's canvas.

It's one menu bar app on the Mac. Opening it turns everything on: it waits for the tablet, installs or updates the tablet app, opens it, and connects. Switching it off or quitting closes the tablet app and leaves nothing connected.

## Layout

- `android/`: the tablet app. A black fullscreen surface that streams every pen and finger sample to the Mac and shows an outline of the area that maps onto the display. It makes no decisions.
- `mac/`: a Swift package.
  - `TabletCore`: the wire protocol, gesture recognition and pen mapping. No macOS input, so it's tested by replaying recorded sessions from `Tests/TabletCoreTests/Fixtures`.
  - `MacInput`: posts gestures and pen events as macOS input.
  - `TabletBridge`: the menu bar app.
  - `tablet-gestures`: the finger gestures alone, read with `getevent` over adb, for use beside VirtualTablet (`tablet-draw.sh`).
- `krita/`: a Krita plugin that takes two-finger gestures as raw motion while the cursor is over a canvas, and pans, zooms and rotates the canvas at once, keeping the image under the fingers.
- `docs/protocol.md`: the messages between the two apps, and for gesture clients like the Krita plugin.
- `scripts/build.sh`: builds both apps and installs `~/Applications/Tablet Bridge.app`.

## Building

```
scripts/build.sh
```

It builds the APK with Android Studio's bundled JDK, then the Mac app with Xcode's `/usr/bin/swift`, because a swiftly toolchain earlier on `PATH` doesn't match the installed SDK. The APK goes inside the Mac app, which installs it on the tablet whenever it changes. If Tablet Bridge is running, the script quits it first and reopens it afterwards.

It also copies the Krita plugin into Krita's plugin folder. Enable it once under Settings → Configure Krita → Python Plugin Manager, and restart Krita; after an update to the plugin, restart Krita again.

Tests: `cd mac && /usr/bin/swift test`.

To record a live session for tuning or a new fixture, start the app with `TABLET_BRIDGE_RECORD=/path/to/file.txt "$HOME/Applications/Tablet Bridge.app/Contents/MacOS/TabletBridge"`.

## Signing

The app needs the Accessibility permission to send input. macOS ties that permission to the app's signature, and an unsigned or ad-hoc signed app looks like a new app after every rebuild. So `build.sh` signs it with a self-signed certificate called "tablet-gestures local signing" in the login keychain. Its private key is only usable by `codesign`. To recreate it on another Mac:

```
cat > cert.conf <<'EOF'
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = tablet-gestures local signing
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -keyout key.pem -out cert.pem -days 7300 -config cert.conf
/usr/bin/openssl pkcs12 -export -inkey key.pem -in cert.pem -name "tablet-gestures local signing" -out id.p12 -passout pass:temp
security import id.p12 -k ~/Library/Keychains/login.keychain-db -P temp -T /usr/bin/codesign
```

Then delete the key files. macOS lists the certificate as untrusted, which doesn't matter: it only has to stay the same.
