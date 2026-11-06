#!/usr/bin/env bash
# Builds SpeakerScribe.app into ./build (Apple silicon, release, ad-hoc signed).
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release --arch arm64
BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path)"

APP="build/SpeakerScribe.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN_DIR/SpeakerScribe" "$APP/Contents/MacOS/SpeakerScribe"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# SwiftPM resource bundles from dependencies (looked up via Bundle.main.resourceURL).
find "$BIN_DIR" -maxdepth 1 -name "*.bundle" -exec cp -R {} "$APP/Contents/Resources/" \;

codesign --force --deep --sign - "$APP"
echo "Built $APP"
echo "Run it with: open \"$APP\"   (or drag it into /Applications)"
