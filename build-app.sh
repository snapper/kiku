#!/usr/bin/env bash
# Builds SpeakerScribe.app into ./build (Apple silicon, release, ad-hoc signed).
set -euo pipefail
cd "$(dirname "$0")"

# Guard against the Info.plist and the in-app version drifting apart.
CODE_VERSION="$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' Sources/SpeakerScribe/App/AppInfo.swift)"
PLIST_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
if [[ "$CODE_VERSION" != "$PLIST_VERSION" ]]; then
  echo "Version mismatch: AppInfo.swift says $CODE_VERSION, Info.plist says $PLIST_VERSION" >&2
  exit 1
fi
echo "Building SpeakerScribe $CODE_VERSION from $(pwd)"

swift build -c release --arch arm64
BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path)"

APP="build/SpeakerScribe.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN_DIR/SpeakerScribe" "$APP/Contents/MacOS/SpeakerScribe"
# Local MCP server, launched by MCP clients (Claude Desktop / Claude Code), not by the app.
cp "$BIN_DIR/speakerscribe-mcp" "$APP/Contents/MacOS/speakerscribe-mcp"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# SwiftPM resource bundles from dependencies (looked up via Bundle.main.resourceURL).
find "$BIN_DIR" -maxdepth 1 -name "*.bundle" -exec cp -R {} "$APP/Contents/Resources/" \;

# Sign the helper first, then the bundle.
codesign --force --sign - "$APP/Contents/MacOS/speakerscribe-mcp"
codesign --force --deep --sign - "$APP"
echo "Built $APP (version $CODE_VERSION)"
echo "Run it with: open \"$APP\"   (or drag it into /Applications)"
echo "MCP server: $APP/Contents/MacOS/speakerscribe-mcp  (Settings → MCP server has copy-paste config)"
