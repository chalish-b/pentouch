#!/bin/bash
# Builds Tablet Bridge: the Android app, then the Mac menu bar app with that APK inside, signed with
# the local "tablet-gestures local signing" certificate so macOS keeps its Accessibility permission
# across rebuilds. Installs it to ~/Applications.
#
# If Tablet Bridge is running, it's quit before the new build replaces it and opened again after.
# It installs the new APK on the tablet itself when it reconnects.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
app="$HOME/Applications/Tablet Bridge.app"

echo "Building the Android app…"
(cd "$root/android" && JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home" ./gradlew assembleRelease -q --console=plain)

echo "Building the Mac app…"
# Passes the SDK to the linker so the binary records its real version: Xcode 27's swift build
# records the minimum macOS instead, and macOS then draws the app in its old, pre-Liquid Glass look.
swift_build=(swift build -c release
    -Xswiftc -Xclang-linker -Xswiftc -isysroot -Xswiftc -Xclang-linker -Xswiftc "$(xcrun --show-sdk-path)")
(cd "$root/mac" && "${swift_build[@]}" --product TabletBridge)
# The gestures-only tool that tablet-draw.sh runs beside VirtualTablet.
(cd "$root/mac" && "${swift_build[@]}" --product tablet-gestures)

# Quit it cleanly first: overwriting a running app's signed binary gets it killed on the spot,
# which would skip closing the tablet app.
running=false
if pgrep -xq TabletBridge; then
    running=true
    osascript -e 'quit app "Tablet Bridge"'
    while pgrep -xq TabletBridge; do sleep 0.2; done
fi

mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$root/mac/.build/release/TabletBridge" "$app/Contents/MacOS/TabletBridge"
cp "$root/mac/Resources/Info.plist" "$app/Contents/Info.plist"
cp "$root/android/app/build/outputs/apk/release/app-release.apk" "$app/Contents/Resources/TabletBridge.apk"
codesign --force --sign "tablet-gestures local signing" "$app"

# The Krita plugin, which takes two-finger gestures as raw motion, if Krita is here. Krita loads
# it on its next start, once it's enabled under Settings → Configure Krita → Python Plugin Manager.
if [[ -d "$HOME/Library/Application Support/krita" ]]; then
    pykrita="$HOME/Library/Application Support/krita/pykrita"
    mkdir -p "$pykrita/tabletbridge"
    cp "$root/krita/tabletbridge.desktop" "$pykrita/"
    cp "$root/krita/tabletbridge/"*.py "$pykrita/tabletbridge/"
fi

echo "Installed $app"
if $running; then open "$app"; fi
