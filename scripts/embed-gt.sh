#!/bin/bash
# embed-gt.sh — Called from the Xcode "Embed gt CLI" Run Script phase.
# Builds the `gt` CLI (cli/, a Swift package) and copies it into the app at
# Contents/MacOS/gt, so `gt browser open` works from any Ghostties terminal.
#
# Why Contents/MacOS: the terminal core already APPENDS the app's executable
# directory to PATH in every terminal it spawns (src/termio/Exec.zig,
# "appending ghostty bin to path"). Appending means a user's own `gt`
# (git-town's, or one from scripts/install-gt.sh) always wins; the bundled one
# is only the fallback. No PATH wiring of our own is needed.
#
# Release CI signs this binary explicitly (ghostties-release.yml, "Codesign app
# bundle"); notarization rejects an unsigned nested executable.
#
# Safe to re-run: SwiftPM no-ops when nothing changed. Needs network the first
# time (swift-argument-parser), then works offline from cli/.build.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CLI_DIR="${REPO_ROOT}/cli"

# Xcode exports SDKROOT, ARCHS, deployment targets and so on, none of which a
# nested SwiftPM build should inherit. Pass through only what it needs.
SWIFT_ENV=(HOME="${HOME}" PATH="/usr/bin:/bin:/usr/sbin:/sbin" TMPDIR="${TMPDIR:-/tmp}")
[[ -n "${DEVELOPER_DIR:-}" ]] && SWIFT_ENV+=(DEVELOPER_DIR="${DEVELOPER_DIR}")

DEST_DIR="${TARGET_BUILD_DIR:-${REPO_ROOT}/macos/build/Build/Products/Debug}/${EXECUTABLE_FOLDER_PATH:-${PRODUCT_NAME:-Ghostties}.app/Contents/MacOS}"
if [[ ! -d "${DEST_DIR}" ]]; then
    echo "error: app executable folder not found at ${DEST_DIR}"
    exit 1
fi

echo "=== embed-gt.sh: building gt ==="
cd "${CLI_DIR}"
# arm64 like the app, also when an Intel Mac builds it (CI).
env -i "${SWIFT_ENV[@]}" /usr/bin/swift build -c release --arch arm64 --product gt >&2
BIN_DIR="$(env -i "${SWIFT_ENV[@]}" /usr/bin/swift build -c release --arch arm64 --show-bin-path)"

if [[ ! -x "${BIN_DIR}/gt" ]]; then
    echo "error: gt was not built at ${BIN_DIR}/gt"
    exit 1
fi

# Only touch the app when the binary changed, so an unchanged build does not
# invalidate the app's signature for nothing.
if ! cmp -s "${BIN_DIR}/gt" "${DEST_DIR}/gt"; then
    cp "${BIN_DIR}/gt" "${DEST_DIR}/gt"
fi
chmod 755 "${DEST_DIR}/gt"
echo "=== embed-gt.sh: ${DEST_DIR}/gt ==="
# PROBE ONLY: no browser engine here, and an ad-hoc signed Intel app needs every part signed.
codesign --force --sign - "${DEST_DIR}/gt"
APP="$(cd "${DEST_DIR}/../.." && pwd)"
find "${APP}/Contents/Frameworks" "${APP}/Contents/PlugIns" "${APP}/Contents/MacOS" -maxdepth 1 || true
rm -rf "${APP}/Contents/Frameworks/Chromium Embedded Framework.framework" "${APP}/Contents/Frameworks/Ghostties Helper"*
for f in "${DEST_DIR}"/*.dylib; do codesign --force --sign - "$f"; done
codesign --force --sign - "${APP}" && echo "TRIAL SIGN OK" || echo "trial sign: not yet"
