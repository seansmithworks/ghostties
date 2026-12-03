# Build journal — Ghostties

**Started:** 2026-12-03
**Last updated:** 2026-12-03 (all-SF type: terminal default and UI ramp)
**Branch:** main

Ghostties is a fork of Ghostty that adds a multi-agent workspace sidebar to the macOS app. This file is the raw making-of record: decisions with their reasoning, real commit hashes, real numbers, and the dead ends. It is not the published article, which goes through an editing pass later.

---

## All-SF type — one native family, even numbers: 2026-12-03

**Commits:** `4219cc6ac` (terminal default, PR #309), `80bbd885d` (UI type ramp, PR #312)

### Terminal: SF Mono 14 on an even 20pt line

PR #309 started as a tuning tool and ended as a default. The first half added a Terminal Type panel to the DialKit inspector (Debug builds only) that drives Ghostty's real config path: each dial change loads a one-shot override last and calls reloadConfig(), so every open surface re-renders live. Nothing is written to any Ghostty config file. The panel grew from font family and size to cell height, padding, ink opacity, weights, thicken, letter spacing and ligature toggles, each one a real Ghostty config key.

Tuning it surfaced two bugs worth keeping. First, "SF Mono" matches no installed family on a stock Mac, because the system copy is hidden. Two presets that claimed to be SF Mono were silently rendering the built-in JetBrains Mono. The fix was to use the system names (`.AppleSystemUIFontMonospaced`, `.AppleSystemUIFont`), checked against `ghostty +list-fonts`. The same failure mode applied to weights: Ghostty matches style names exactly and drops a missing style to the built-in face, and SF Mono spells it "Semibold" where Monaspace spells it "SemiBold". Weights now resolve through Core Text to the family's own style name, or fall back to `default`. Second, a config reload never re-applied window padding to an open terminal when padding balance was off, so switching a preset back to Stock left 32pt padding instead of 20. Padding now goes through one function used by both surface init and every resize, so a reload matches a fresh launch.

### Geist Mono: tried, shipped, reverted the same day

The look was first shipped as the default with SF Mono, then switched to a bundled Geist Mono, including font files, the licence text and tests. It was reverted within the same PR, before merge. The reason was the one-family rule: the app UI is SF, and a second family in the terminal meant bundling and licensing a font to get a look that SF Mono already delivered. The revert removed the font files, the Xcode project entries, the notices and the Geist tests, and dropped Geist Mono from the dial. The one piece kept was moving the ink palettes into ChromeTheme, which was a real cleanup rather than a Geist artifact.

The last commit in the PR fixed the line height. SF Mono 14 with the earlier +24% cell height did not land on a whole even number, so the default became +22%, which makes the line an even 20pt. That is the terminal row of the type ramp below. The shipped default is SF Mono 14, balanced 24pt padding, faint 0.7, thicken 10, loaded under the user's own config; a user-set font-family drops the font default.

### UI: one SF ramp, enforced by a lint test

PR #312 replaced the ad-hoc font sizes across the app UI with eight roles, every size and line height even: title 24/32, heading 16/24, body 14/20, label 12/16, caption 10/16, monoCaption 10/16, monoLabel 12/16, terminal 14/20. Each role exposes a SwiftUI Font, an NSFont and its line height, and `.typeRamp()` applies font plus line spacing together. That second part is the point of the title's "honoured": before this, line heights were whatever the system picked, so even sizes did not produce an even grid. Icon sizes go through one door, `Font.icon()`.

The migration folded every `.system(size:)`, `ofSize:` and `.font(.caption)` in the Ghostties feature folder into a role. Half sizes snapped (10.5 and 11 to label 12, 12.5 and 13 to body 14, 9 to 10 to caption), bold and semibold folded to medium outside heading, and tracking was removed. Derived sizes that used to multiply (composer section headers, theme cards) now pick a role instead.

The ramp is only worth having if it stays true, so FontSizeLintTests scans the feature folder and fails on any font size set outside TypeRamp.swift, with no allowlist. It also asserts every role's size and line height is even. The first real catch was in the migration itself: the composer list still computed its header height as a fraction of the title size, which the ramp had replaced with a fixed label role, so the list's height math no longer matched what drew. Height now comes from the label role. Tests that pinned the old dial defaults moved with the ramp (sidebar row subtitle 11 to 12, composer rows 18 to 16), and the default-dial tip-over window shifted from 500/499 to 490/489 because the list is 10pt shorter. DESIGN.md's type section was replaced with the ramp.

---

## Post beats

- A font that wasn't the font: "SF Mono" matched nothing on a stock Mac, so presets labelled SF Mono rendered JetBrains Mono until a font listing proved it. Same silent fallback for weight names.
- Geist Mono shipped and was reverted inside one PR, to keep a single native family. The look was achievable without the dependency.
- Even sizes are not enough: the 20pt terminal line needed a cell-height tweak (+24% to +22%), and the UI needed line heights actually applied, not just sizes.
- The type ramp is enforced by a test with no allowlist, so a stray font size fails the build instead of waiting for a design review.
