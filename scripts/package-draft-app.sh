#!/bin/bash
# package-draft-app.sh — turn CI's `build-for-testing` product into an app Sean
# can download and open, so trying a draft pull request builds nothing on his Mac.
#
# Usage: scripts/package-draft-app.sh <Ghostties Dev.app> <out.zip> [label]
#
# Build it with GHOSTTIES_DEV_BUNDLE_SUFFIX=.draft: its own bundle ID, so it
# runs beside the installed app and Dev, and WorkspacePersistence gives it its
# own folder. (Never a suffix ending in `.dev`; see scripts/build-capture.sh.)
# What Dev shares with the installed app it shares too: the Ghostty config,
# ~/.ghostties (tasks, the Claude hook script) and Claude's own settings.
#
# Signed ad hoc, with no certificate and no secret, so it is NOT notarized:
# downloaded in a browser, macOS stops it until System Settings > Privacy &
# Security > Open Anyway. `gh run download` leaves it unmarked and it just opens.
set -euo pipefail

SRC="$1"
OUT="$2"
LABEL="${3:-}"
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"

ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$SRC/Contents/Info.plist")"
if [[ "$ID" != *.draft ]]; then
  echo "error: $ID is not a .draft build; it would share another app's data" >&2
  exit 1
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
APP="$WORK/Ghostties Draft.app"
ditto "$SRC" "$APP"

# What build-for-testing puts in for the tests.
rm -rf "$APP/Contents/PlugIns/"*.xctest
rm -rf "$APP/Contents/Frameworks/"{XC*,Testing,_Testing*}.framework
rm -rf "$APP/Contents/Frameworks/"{libXCTest*,lib_Testing*}.dylib

PLIST="$APP/Contents/Info.plist"
plist() {
  /usr/libexec/PlistBuddy -c "Delete :$1" "$PLIST" >/dev/null 2>&1 || true
  /usr/libexec/PlistBuddy -c "Add :$1 $2 $3" "$PLIST"
}
plist CFBundleDisplayName string "Ghostties Draft"
plist CFBundleName string "Ghostties Draft"
# An update would replace the draft with the release.
plist SUEnableAutomaticChecks bool false
# The build badge says which draft this is.
if [[ -n "$LABEL" ]]; then
  plist GhosttyDevThreadName string "$(printf %s "$LABEL" | tr -cd 'A-Za-z0-9._/-')"
fi

# Debug symbols are most of our own code's size, and nobody debugs a download.
find "$APP/Contents/MacOS" -type f -perm +111 -exec strip -S {} \; 2>/dev/null

# Inside out. embed-cef.sh signed the browser engine and its helpers.
find "$APP/Contents/MacOS" -type f -perm +111 ! -name ghostty -exec codesign --force --sign - {} \;
# Xcode leaves Sparkle's headers out, which breaks the signature it came with.
codesign --force --sign - "$APP/Contents/Frameworks/Sparkle.framework"
codesign --force --sign - "$APP/Contents/PlugIns/DockTilePlugin.plugin"
codesign --force --sign - --entitlements "$REPO_ROOT/macos/GhosttyDebug.entitlements" "$APP"
codesign --verify --deep --strict "$APP"

mkdir -p "$(dirname "$OUT")"
rm -f "$OUT"
# A zip inside the artifact's own: uploading the bundle itself would lose its
# symlinks and executable bits.
ditto -c -k --sequesterRsrc --keepParent "$APP" "$OUT"
echo "$(basename "$OUT"): $(du -sh "$APP" | cut -f1) unpacked, $(du -h "$OUT" | cut -f1) to download"
