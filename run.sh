#!/bin/bash
# One pickup answers everything: old and new stand-in, a control, and a backtrace.
echo "macOS $(sw_vers -productVersion) $(sw_vers -buildVersion) $(uname -m)"
xcode=$(ls -d /Applications/Xcode_26*.app 2>/dev/null | sort -V | tail -1)
[ -n "$xcode" ] && export DEVELOPER_DIR="$xcode/Contents/Developer"
echo "SDK $(xcrun --show-sdk-version)"
flags=(-fno-builtin -mmacosx-version-min=13.0 -I . -arch "$(uname -m)")
for v in old new; do
  clang -O2 "${flags[@]}" zone-$v.c check.c -o check-$v || exit 1
  clang -O0 -fno-optimize-sibling-calls -fno-omit-frame-pointer "${flags[@]}" zone-$v.c check.c crash.c -o trace-$v || exit 1
  clang -O0 -fno-optimize-sibling-calls "${flags[@]}" zone-$v.c info.c -o info-$v || exit 1
done
bad=0
cases() { for c in allocate fork-control fork-quiet fork fork-exec fork-nano posix-spawn late-install turned-off; do
  "./$1" none $c; s=$?; echo "  $c: $s"; [ "$1" = check-new ] && [ $s != 0 ] && bad=1; done; }
echo "=== no stand-in"; ./info-old 0
echo "=== OLD stand-in"; ./info-old 1; cases check-old
echo "=== OLD, where it crashes, no busy threads"; ./trace-old none fork-quiet
echo "=== OLD, where it crashes, busy threads"; ./trace-old none fork
echo "=== NEW stand-in"; ./info-new 1; cases check-new
for i in 1 2 3 4 5; do ./check-new none fork || bad=1; ./check-new none fork-exec || bad=1; done
echo "NEW: 5 more rounds of fork and fork-exec, bad=$bad"
sleep 20
for f in $(ls -t ~/Library/Logs/DiagnosticReports/*.ips 2>/dev/null | head -2); do
  echo "=== $(basename "$f")"
  python3 -I - "$f" <<'P'
import json, sys
d = json.loads(open(sys.argv[1]).read().split("\n", 1)[1])
print(d["osVersion"]["train"], d["exception"], d.get("termination"))
for t in d["threads"]:
    if t.get("triggered"):
        for f in t["frames"][:12]:
            print("  ", d["usedImages"][f["imageIndex"]].get("name"), f.get("symbol"), f.get("symbolLocation"))
P
done
if [ "$(uname -m)" = arm64 ]; then
  [ -d "vendor/cef/Release/Chromium Embedded Framework.framework" ] || bash scripts/download-cef.sh >cef.log 2>&1 || tail -5 cef.log
  F="$PWD/vendor/cef/Release/Chromium Embedded Framework.framework"
  echo "=== forks after CEF loaded, no stand-in"; ./info-new 0 "$F/Chromium Embedded Framework"
  echo "=== forks after CEF loaded, NEW stand-in"; ./info-new 1 "$F/Chromium Embedded Framework"
  echo "=== whole check, NEW"; ./check-new "$F" || bad=1
fi
echo "bad=$bad"; exit $bad
