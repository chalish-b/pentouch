#!/bin/bash
# Builds PenTouch: the Android app, then the Mac menu bar app with that APK inside.
#
#   scripts/build.sh            installs it to ~/Applications, and the Krita plugin if Krita is here
#   scripts/build.sh --package  makes the downloads for a release in dist/ instead
#
# If PenTouch is running, installing quits it first and opens it again after. It installs the new
# APK on the tablet itself when it reconnects.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
dist="$root/dist"
app="$dist/PenTouch.app"
identity="PenTouch local signing"

package=false
case "${1:-}" in
    "") ;;
    --package) package=true ;;
    *) echo "Usage: scripts/build.sh [--package]" >&2; exit 2 ;;
esac

# Android Studio comes with the JDK and the SDK, unless the environment says to use others.
export JAVA_HOME="${JAVA_HOME:-/Applications/Android Studio.app/Contents/jbr/Contents/Home}"
export ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
if [[ ! -x "$JAVA_HOME/bin/java" || ! -d "$ANDROID_HOME" ]]; then
    echo "The Android app needs Android Studio and its SDK. Install Android Studio and open it once, or set JAVA_HOME and ANDROID_HOME." >&2
    exit 1
fi

# macOS ties the Accessibility permission to the app's signature, and an ad-hoc signed app looks
# like a new one after every rebuild. So every build is signed with the same self-signed
# certificate, made here the first time and kept in the login keychain.
if ! security find-identity -p codesigning | grep -qF "\"$identity\""; then
    echo "Making a certificate to sign the app with. macOS will ask for your login password to use it: choose Always Allow."
    keys="$(mktemp -d)"
    trap 'rm -rf "$keys"' EXIT
    cat > "$keys/cert.conf" <<CONF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $identity
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CONF
    /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -keyout "$keys/key.pem" -out "$keys/cert.pem" -days 7300 -config "$keys/cert.conf" 2>/dev/null
    /usr/bin/openssl pkcs12 -export -inkey "$keys/key.pem" -in "$keys/cert.pem" -name "$identity" -out "$keys/id.p12" -passout pass:temp
    security import "$keys/id.p12" -k "$HOME/Library/Keychains/login.keychain-db" -P temp -T /usr/bin/codesign
fi

echo "Building the Android app…"
(cd "$root/android" && ./gradlew assembleRelease -q --console=plain)

echo "Building the Mac app…"
# Passes the SDK to the linker so the binary records its real version: Xcode 27's swift build
# records the minimum macOS instead, and macOS then draws the app in its old, pre-Liquid Glass look.
(cd "$root/mac" && swift build -c release --product PenTouch \
    -Xswiftc -Xclang-linker -Xswiftc -isysroot -Xswiftc -Xclang-linker -Xswiftc "$(xcrun --show-sdk-path)")

rm -rf "$dist"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$root/mac/.build/release/PenTouch" "$app/Contents/MacOS/PenTouch"
cp "$root/mac/Resources/Info.plist" "$app/Contents/Info.plist"
cp "$root/android/app/build/outputs/apk/release/app-release.apk" "$app/Contents/Resources/PenTouch.apk"
codesign --force --sign "$identity" "$app"

if $package; then
    version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")"
    ditto -c -k --keepParent "$app" "$dist/PenTouch-$version.zip"
    # Krita imports a plugin from a zip of these two.
    (cd "$root/krita" && zip -qr "$dist/PenTouch-Krita-plugin-$version.zip" pentouch.desktop pentouch -x '*/__pycache__/*')
    echo "Packaged $dist/PenTouch-$version.zip and its Krita plugin"
    exit
fi

# Quit it cleanly first: overwriting a running app's signed binary gets it killed on the spot,
# which would skip closing the tablet app.
running=false
if pgrep -xq PenTouch; then
    running=true
    osascript -e 'quit app "PenTouch"'
    while pgrep -xq PenTouch; do sleep 0.2; done
fi

installed="$HOME/Applications/PenTouch.app"
mkdir -p "$HOME/Applications"
rm -rf "$installed"
mv "$app" "$installed"

# Krita loads the plugin on its next start, once it's enabled under Settings → Configure Krita →
# Python Plugin Manager.
if [[ -d "$HOME/Library/Application Support/krita" ]]; then
    pykrita="$HOME/Library/Application Support/krita/pykrita"
    mkdir -p "$pykrita/pentouch"
    cp "$root/krita/pentouch.desktop" "$pykrita/"
    cp "$root/krita/pentouch/"*.py "$pykrita/pentouch/"
fi

echo "Installed $installed"
if $running; then open "$installed"; fi
