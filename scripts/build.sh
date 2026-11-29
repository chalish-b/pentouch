#!/bin/bash
# Builds Tablet Bridge: the Android app, then the Mac menu bar app with that APK inside, signed with
# the local "tablet-gestures local signing" certificate so macOS keeps its Accessibility permission
# across rebuilds. Installs it to ~/Applications.
#
# The Mac app installs the APK on the tablet itself whenever it changes, so after this script just
# quit and reopen Tablet Bridge.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
app="$HOME/Applications/Tablet Bridge.app"

echo "Building the Android app…"
(cd "$root/android" && JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home" ./gradlew assembleRelease -q --console=plain)

echo "Building the Mac app…"
# Xcode's own Swift: a swiftly toolchain earlier on PATH may not match the installed SDK.
(cd "$root/mac" && /usr/bin/swift build -c release --product TabletBridge)

mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$root/mac/.build/release/TabletBridge" "$app/Contents/MacOS/TabletBridge"
cp "$root/mac/Resources/Info.plist" "$app/Contents/Info.plist"
cp "$root/android/app/build/outputs/apk/release/app-release.apk" "$app/Contents/Resources/TabletBridge.apk"
codesign --force --sign "tablet-gestures local signing" "$app"

echo "Installed $app"
