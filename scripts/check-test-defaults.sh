#!/bin/bash
# check-test-defaults.sh — fails if a test can reach the app's real defaults
# domain, or changes state the whole test process shares. Run by CI (test-ghostties.yml); takes no build and no arguments.
#
# Why: hosted tests run inside the app, so UserDefaults.standard IS the real
# domain of any live build sharing the bundle ID. A test's write reaches that
# build's windows at their next redraw; every test run flipped a running capture
# build's Approve/Deny off this way. Reading .standard to prove it didn't change
# is fine. Tests write AppDefaults / SidebarDialTuning, or a private suite
# (withDials, PrivateDefaultsTestCase), never .standard.
#
# Production gets the same line, because code under test writes too: settings
# go through AppDefaults.store, and an @AppStorage names its store. In the
# sidebar code a `defaults:` parameter defaults to it, so a caller that passes
# nothing does not read the real domain.
#
# Tests run concurrently in one process, so none may change the working
# directory or GHOSTTIES_STATE_DIR.
#
# Usage: scripts/check-test-defaults.sh [root]   (root defaults to the repo)
set -uo pipefail

ROOT="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
cd "$ROOT" || exit 2

fail=0
report() {
  echo "error: $1"
  echo "$2" | sed 's/^/  /'
  fail=1
}

check() { # check <message> <regex> <paths...>
  local message="$1" regex="$2"; shift 2
  local hits status
  hits="$(grep -rnE --include='*.swift' "$regex" "$@")"
  status=$?
  # 1 is no match; above that grep itself failed, and said why on stderr.
  if [[ "$status" -gt 1 ]]; then
    report "grep failed ($status) while checking: $message" "$*"
  fi
  hits="$(printf '%s' "$hits" | grep -vE '^[^:]+:[0-9]+: *//')"
  [[ -z "$hits" ]] || report "$message" "$hits"
}

TESTS=(macos/Tests macos/GhosttyUITests)
ALL_TESTS=(macos/Tests cli/Tests)
SOURCES=macos/Sources

# A folder that moved would otherwise pass in silence.
for dir in "${TESTS[@]}" cli/Tests "$SOURCES" "$SOURCES/Features/Ghostties"; do
  if [[ -z "$(find "$dir" -type f -name '*.swift' 2>/dev/null | head -n 1)" ]]; then
    report "nothing to check: folder missing or holds no Swift files" "$dir"
  fi
done

check "tests must not write UserDefaults.standard; use AppDefaults, withDials or PrivateDefaultsTestCase" \
  'UserDefaults\.standard\.(set|setValue|setPersistentDomain|removeObject|removePersistentDomain|register|setVolatileDomain|removeVolatileDomain|addSuite|synchronize)\b' \
  "${TESTS[@]}"
check "tests must not hold UserDefaults.standard in a variable or pass it on; a write through it is invisible here" \
  '(^|[^=!])= *(UserDefaults)?\.standard *($|[^.[:alnum:]])|[(,:] *(UserDefaults)?\.standard *([,)]|$)|UserDefaults\(\)' \
  "${TESTS[@]}"
check "tests must not run defaults(1) against a real domain; UI tests pass launch arguments" \
  '/usr/bin/defaults|"defaults"|CFPreferencesSet' \
  "${TESTS[@]}"
check "tests must not open a real Ghostties domain as a suite" \
  'suiteName: *"com\.(seansmithdesign\.ghostties|mitchellh\.ghostty)(\.(dev|debug|demo|capture))?"' \
  "${TESTS[@]}"

check "settings go through AppDefaults.store, not UserDefaults.standard" \
  'UserDefaults\.standard\.(set|setValue|removeObject)\b' \
  "$SOURCES"
check "an @AppStorage must name its store (AppDefaults.store, or a dial's SidebarDialTuning.store)" \
  '@AppStorage\([^,]*\)( |$)' \
  "$SOURCES"

check "a defaults: parameter defaults to AppDefaults.store, not UserDefaults.standard" \
  'defaults: *UserDefaults\?? *= *(UserDefaults)?\.standard\b' \
  "$SOURCES/Features/Ghostties"

check "tests must not change the working directory; every other test shares it" \
  'changeCurrentDirectoryPath' \
  "${ALL_TESTS[@]}"
check "tests must not set GHOSTTIES_STATE_DIR; pass the directory in" \
  '(un)?setenv\( *"GHOSTTIES_STATE_DIR"' \
  "${ALL_TESTS[@]}"

if [[ "$fail" -ne 0 ]]; then
  echo "check-test-defaults: FAILED (see macos/Tests/Ghostties/GhosttiesTestIsolation.swift)"
  exit 1
fi
echo "check-test-defaults: ok"
