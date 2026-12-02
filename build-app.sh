#!/usr/bin/env bash
# Builds kiku.app into ./build (Apple silicon, release, ad-hoc signed).
#   ./build-app.sh            build only
#   ./build-app.sh --install  build, then replace /Applications/kiku.app and launch it
set -euo pipefail
cd "$(dirname "$0")"

INSTALL=0
for arg in "$@"; do
  case "$arg" in
    --install) INSTALL=1 ;;
    *) echo "Unknown option: $arg (use --install)" >&2; exit 2 ;;
  esac
done

# Folders from before the rename (SpeakerScribe → kiku). They only appear if a newer copy was
# unpacked over an older folder, and their duplicate code breaks the build in confusing ways.
STALE=(Sources/SpeakerScribe Sources/SpeakerScribeCore Sources/speakerscribe-mcp Tests/SpeakerScribeCoreTests)
FOUND=()
for f in "${STALE[@]}"; do [[ -e "$f" ]] && FOUND+=("$f"); done
if (( ${#FOUND[@]} )); then
  echo "Found folders left over from an older version (pre-rename):" >&2
  printf '  %s\n' "${FOUND[@]}" >&2
  echo "Remove them with:  rm -rf ${FOUND[*]}" >&2
  echo "(Tip: use 'git pull', or unpack new versions into an empty folder.)" >&2
  exit 1
fi

# Apple's FoundationModels framework defines its own `Transcript`; in files that import it, ours
# must be written `KikuCore.Transcript` or the build fails with "ambiguous for type lookup".
CLASH=$(grep -lE '^import FoundationModels' -r Sources | xargs grep -HnE '(^|[^.[:alnum:]_])Transcript([^[:alnum:]_.]|$)' 2>/dev/null | grep -vE '^\S+:[0-9]+:\s*//' || true)
if [[ -n "$CLASH" ]]; then
  echo "Write KikuCore.Transcript (not Transcript) in files that import FoundationModels:" >&2
  echo "$CLASH" >&2
  exit 1
fi

# Guard against the Info.plist and the in-app version drifting apart.
CODE_VERSION="$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' Sources/Kiku/App/AppInfo.swift)"
PLIST_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
if [[ "$CODE_VERSION" != "$PLIST_VERSION" ]]; then
  echo "Version mismatch: AppInfo.swift says $CODE_VERSION, Info.plist says $PLIST_VERSION" >&2
  exit 1
fi
echo "Building kiku $CODE_VERSION from $(pwd)"

swift build -c release --arch arm64
BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path)"

APP="build/kiku.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN_DIR/Kiku" "$APP/Contents/MacOS/Kiku"
# Local MCP server, launched by MCP clients (Claude Desktop / Claude Code), not by the app.
cp "$BIN_DIR/kiku-mcp" "$APP/Contents/MacOS/kiku-mcp"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# App icon: compile the PNG iconset into an .icns (iconutil ships with macOS).
iconutil -c icns Resources/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"

# SwiftPM resource bundles from dependencies (looked up via Bundle.main.resourceURL).
find "$BIN_DIR" -maxdepth 1 -name "*.bundle" -exec cp -R {} "$APP/Contents/Resources/" \;

# Sign the helper first, then the bundle.
codesign --force --sign - "$APP/Contents/MacOS/kiku-mcp"
codesign --force --deep --sign - "$APP"
# macOS caches app icons by bundle id and path; re-register so a changed icon shows up
# (a copy that is already running keeps its old icon until it is quit).
touch "$APP"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
[[ -x "$LSREGISTER" ]] && "$LSREGISTER" -f "$APP" >/dev/null 2>&1 || true
if (( INSTALL )); then
  DEST="/Applications/kiku.app"
  if pgrep -xq Kiku; then
    echo "Quitting the running kiku…"
    osascript -e 'tell application id "com.tincrane.kiku" to quit' >/dev/null 2>&1 || true
    for _ in {1..20}; do pgrep -xq Kiku || break; sleep 0.25; done
  fi
  rm -rf "$DEST"
  cp -R "$APP" "$DEST"
  [[ -x "$LSREGISTER" ]] && "$LSREGISTER" -f "$DEST" >/dev/null 2>&1 || true
  echo "Installed $DEST (version $CODE_VERSION)"
  open "$DEST"
  exit 0
fi

if pgrep -xq Kiku; then
  echo "Note: kiku is still running. Quit it (⌘Q) before opening the new build, or you'll see the old one."
fi

echo "Built $APP (version $CODE_VERSION)"
echo "Run it with: open \"$APP\"   (or drag it into /Applications)"
echo "MCP server: $APP/Contents/MacOS/kiku-mcp  (Settings → MCP server has copy-paste config)"
