#!/usr/bin/env bash
# Asserts a built app puts a stand-in malloc zone in place at launch, by the
# name Chromium looks for (macos/Sources/Helpers/CEF/EarlyMallocZone.h).
# Without it the first browser to open can crash the app.
# Usage: assert-early-malloc-zone.sh <path-to-.app>
set -euo pipefail

executable="${1:?usage: $0 <path-to-.app>}/Contents/MacOS/ghostty"
if [[ ! -f "$executable" ]]; then
    echo "error: executable not found at $executable" >&2
    exit 1
fi

# Not piped into `grep -q`, which can end before `strings` does.
if ! grep -qxF DelegatingDefaultZoneForPartitionAlloc <<<"$(strings -a "$executable")"; then
    echo "error: $executable has no stand-in malloc zone; was it built without CEF?" >&2
    exit 1
fi
echo "OK: the stand-in malloc zone is in $executable"
