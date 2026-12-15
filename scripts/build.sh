#!/bin/bash
# Builds PenTouch: the Android app, then the Mac menu bar app with that APK inside, signed with
# the local "PenTouch local signing" certificate so macOS keeps its Accessibility permission
# across rebuilds. Installs it to ~/Applications.
#
# If PenTouch is running, it's quit before the new build replaces it and opened again after.
# It installs the new APK on the tablet itself when it reconnects.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
app="$HOME/Applications/PenTouch.app"

echo "Building the Android app…"
(cd "$root/android" && JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home" ./gradlew assembleRelease -q --console=plain)

echo "Building the Mac app…"
# Passes the SDK to the linker so the binary records its real version: Xcode 27's swift build
# records the minimum macOS instead, and macOS then draws the app in its old, pre-Liquid Glass look.
swift_build=(swift build -c release
    -Xswiftc -Xclang-linker -Xswiftc -isysroot -Xswiftc -Xclang-linker -Xswiftc "$(xcrun --show-sdk-path)")
(cd "$root/mac" && "${swift_build[@]}" --product PenTouch)

# Quit it cleanly first: overwriting a running app's signed binary gets it killed on the spot,
# which would skip closing the tablet app.
running=false
if pgrep -xq PenTouch; then
    running=true
    osascript -e 'quit app "PenTouch"'
    while pgrep -xq PenTouch; do sleep 0.2; done
fi

mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$root/mac/.build/release/PenTouch" "$app/Contents/MacOS/PenTouch"
cp "$root/mac/Resources/Info.plist" "$app/Contents/Info.plist"
cp "$root/android/app/build/outputs/apk/release/app-release.apk" "$app/Contents/Resources/PenTouch.apk"
codesign --force --sign "PenTouch local signing" "$app"

# The Krita plugin, which takes two-finger gestures as raw motion, if Krita is here. Krita loads
# it on its next start, once it's enabled under Settings → Configure Krita → Python Plugin Manager.
if [[ -d "$HOME/Library/Application Support/krita" ]]; then
    pykrita="$HOME/Library/Application Support/krita/pykrita"
    mkdir -p "$pykrita/pentouch"
    cp "$root/krita/pentouch.desktop" "$pykrita/"
    cp "$root/krita/pentouch/"*.py "$pykrita/pentouch/"
fi

echo "Installed $app"
if $running; then open "$app"; fi
