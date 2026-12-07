#!/bin/bash
# Builds build/MeetingNotes.app: release binary, SwiftPM resource bundles, Info.plist and an
# ad-hoc signature. Paths are derived from this script's own location, so it runs from anywhere.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$ROOT/build/MeetingNotes.app"

swift build --package-path "$ROOT" -c release --product MeetingNotes
BIN_DIR="$(swift build --package-path "$ROOT" -c release --show-bin-path)"

# Only this script's own previous output is replaced.
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/MeetingNotes" "$APP/Contents/MacOS/MeetingNotes"
cp "$ROOT/Packaging/Info.plist" "$APP/Contents/Info.plist"

# The generated Bundle.module accessor looks for <package>_<target>.bundle in Bundle.main's
# resource directory, which inside an .app is Contents/Resources.
shopt -s nullglob
for bundle in "$BIN_DIR"/*.bundle; do
    cp -R "$bundle" "$APP/Contents/Resources/"
done

codesign --force --deep -s - "$APP"
echo "$APP"
