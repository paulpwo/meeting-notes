#!/bin/bash
# Builds build/MeetingNotes.app: release binary, SwiftPM resource bundles, Info.plist and an
# ad-hoc signature. Paths are derived from this script's own location, so it runs from anywhere.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# APP_OUTPUT builds somewhere else (a test copy) without replacing build/MeetingNotes.app.
APP="${APP_OUTPUT:-$ROOT/build/MeetingNotes.app}"

swift build --package-path "$ROOT" -c release --product MeetingNotes
BIN_DIR="$(swift build --package-path "$ROOT" -c release --show-bin-path)"

# Only this script's own previous output is replaced.
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/MeetingNotes" "$APP/Contents/MacOS/MeetingNotes"
cp "$ROOT/Packaging/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/Packaging/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

# Sparkle (in-app updates): the framework SwiftPM resolved, next to the binary's @rpath.
SPARKLE_FW="$(find "$ROOT/.build" -path '*Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework' -maxdepth 8 -type d | head -1)"
if [[ -z "$SPARKLE_FW" ]]; then echo "Sparkle.framework not found in .build" >&2; exit 1; fi
mkdir -p "$APP/Contents/Frameworks"
cp -R "$SPARKLE_FW" "$APP/Contents/Frameworks/"
# The binary loads @rpath/Sparkle.framework; point @rpath at Contents/Frameworks.
install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP/Contents/MacOS/MeetingNotes" 2>/dev/null || true

# About panel: the author's name and email, from AUTHOR_NAME / AUTHOR_EMAIL or the git identity,
# so no personal address is hardcoded in the repository.
AUTHOR_NAME="${AUTHOR_NAME:-$(git -C "$ROOT" config user.name || git -C "$ROOT" log -1 --format=%an || true)}"
AUTHOR_EMAIL="${AUTHOR_EMAIL:-$(git -C "$ROOT" config user.email || git -C "$ROOT" log -1 --format=%ae || true)}"
/usr/libexec/PlistBuddy -c "Add :NSHumanReadableCopyright string © $(date +%Y) $AUTHOR_NAME" "$APP/Contents/Info.plist"
cat > "$APP/Contents/Resources/Credits.html" <<HTML
<!DOCTYPE html><html><head><meta charset="utf-8"><style>
body { font: 12px -apple-system, sans-serif; text-align: center; color: #888; }
a { color: #E8705F; text-decoration: none; }
</style></head><body>
<p>Creada por <b>$AUTHOR_NAME</b><br><a href="mailto:$AUTHOR_EMAIL">$AUTHOR_EMAIL</a></p>
<p>Graba, transcribe y resume tus reuniones en este Mac.</p>
</body></html>
HTML

# The generated Bundle.module accessor looks for <package>_<target>.bundle in Bundle.main's
# resource directory, which inside an .app is Contents/Resources.
shopt -s nullglob
for bundle in "$BIN_DIR"/*.bundle; do
    cp -R "$bundle" "$APP/Contents/Resources/"
done

# Release builds pass the tag ("v1.2.3" or "1.2.3") as APP_VERSION. A local build takes the newest
# tag of the checkout. The build number is the commit count, as in the release pipeline, so the
# updater compares a local build with the releases correctly: it never offers the version this
# build already is, and it still offers newer ones.
APP_VERSION="${APP_VERSION:-$(git -C "$ROOT" describe --tags --abbrev=0 2>/dev/null || echo 0.1.0)}"
BUILD_NUMBER="${BUILD_NUMBER:-$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || echo 1)}"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${APP_VERSION#v}" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"

# Sign with a stable identity when one exists: macOS keeps the microphone and system-audio
# permissions only while the signature's identity stays the same, so an ad-hoc signature ("-")
# makes it ask again after every build. Override with SIGN_IDENTITY="<name>" or SIGN_IDENTITY=-.
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development|Developer ID Application/ {print $2; exit}')}"
# HARDENED=1 adds the hardened runtime and the entitlements notarization needs (Developer ID).
SIGN_FLAGS=()
if [[ "${HARDENED:-0}" == "1" ]]; then
    SIGN_FLAGS=(--options runtime --timestamp --entitlements "$ROOT/Packaging/MeetingNotes.entitlements")
fi
codesign --force --deep "${SIGN_FLAGS[@]+"${SIGN_FLAGS[@]}"}" -s "${IDENTITY:--}" "$APP"
echo "signed with: ${IDENTITY:--}" >&2
echo "$APP"
