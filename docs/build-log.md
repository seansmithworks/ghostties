# Build journal: Ghostties

**Started:** 2026-12-03
**Last updated:** 2026-12-03 (all-SF type: terminal default and UI ramp)
**Branch:** main

Ghostties is a fork of Ghostty that adds a multi-agent workspace sidebar to the macOS app. This file is the raw making-of record: decisions with their reasoning, real commit hashes and real numbers. It is not the published article, which goes through an editing pass later.

---

## All-SF type, one native family on even numbers: 2026-12-03

**Commits:** `4219cc6ac` (terminal default, PR #309), `80bbd885d` (UI type ramp, PR #312)

Ghostties now uses one type family: SF Pro for the app UI, SF Mono for the terminal. No third-party fonts are bundled.

### Terminal: SF Mono 14 on an even 20pt line

PR #309 added a Terminal Type panel to the DialKit inspector (Debug builds only) that drives Ghostty's real config path: each dial change loads a one-shot override last and calls reloadConfig(), so every open surface re-renders live. Nothing is written to any Ghostty config file. The panel covers font family and size, cell height, padding, ink opacity, weights, thicken, letter spacing and ligatures, each one a real Ghostty config key.

The panel is how the default was picked, on live terminals rather than mockups. The shipped default is SF Mono 14 with +22% cell height, which makes the line an even 20pt: the terminal row of the type ramp below. Padding is a balanced 24pt, faint 0.7, thicken 10. It loads under the user's own config, so a user-set font-family still wins.

SF Mono is addressed by its system name (`.AppleSystemUIFontMonospaced`), since the plain name matches nothing on a stock Mac, and weights resolve through Core Text to the family's own style name. A config reload now re-applies window padding through the same function as surface init and every resize, so a reload matches a fresh launch.

### UI: one SF ramp, enforced by a lint test

PR #312 replaced the ad-hoc font sizes across the app UI with eight roles, every size and line height even: title 24/32, heading 16/24, body 14/20, label 12/16, caption 10/16, monoCaption 10/16, monoLabel 12/16, terminal 14/20. Each role exposes a SwiftUI Font, an NSFont and its line height, and `.typeRamp()` applies font plus line spacing together. That second part is the point of the title's "honoured": before this, line heights were whatever the system picked, so even sizes did not produce an even grid. Icon sizes go through one door, `Font.icon()`.

The migration folded every `.system(size:)`, `ofSize:` and `.font(.caption)` in the Ghostties feature folder into a role. Half sizes snapped (10.5 and 11 to label 12, 12.5 and 13 to body 14, 9 to caption 10), bold and semibold folded to medium outside heading, and tracking was removed. Derived sizes that used to multiply (composer section headers, theme cards) now pick a role instead.

The ramp is only worth having if it stays true, so FontSizeLintTests scans the feature folder and fails on any font size set outside TypeRamp.swift, with no allowlist. It also asserts every role's size and line height is even. The first real catch was in the migration itself: the composer list still computed its header height as a fraction of the title size, which the ramp had replaced with a fixed label role, so the list's height math no longer matched what drew. Height now comes from the label role. Tests that pinned the old dial defaults moved with the ramp (sidebar row subtitle 11 to 12, composer rows 18 to 16), and the default-dial tip-over window shifted from 500/499 to 490/489 because the list is 10pt shorter. DESIGN.md's type section was replaced with the ramp.

---

## Post beats

- Ghostties is all SF: SF Pro for the UI, SF Mono 14 on an even 20pt line for the terminal.
- The default was tuned on live terminals with a debug panel, not picked from a mockup.
- Even sizes are not enough: the UI needed line heights actually applied, so one body line is 20pt and three are 60.
- The type ramp is enforced by a test with no allowlist, so a stray font size fails the build instead of waiting for a design review.
