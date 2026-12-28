# Agent Development Guide

A file for [guiding coding agents](https://agents.md/).

## The fork

This is a fork of `ghostty-org/ghostty` that adds a multi-agent workspace sidebar.

- **Origin**: `SeanSmithWorks/ghostties` — all PRs go here
- **Upstream**: `ghostty-org/ghostty` — read-only reference. **NEVER** open PRs against upstream.

Ghostties is macOS-only. Upstream's Linux and FreeBSD GTK app is not built,
shipped, or tested here.

## Commands

> **The build needs Zig 0.17.1** (`build.zig.zon` enforces it; upstream moved
> to 0.17 in the 2026-12-03 sync). It lives at `~/.local/zig-0.17.1` (not on
> `PATH`; the default `zig` is 0.15.2 and Homebrew's is 0.16, both too old).
> Xcode needs `macos/GhosttyKit.xcframework` (gitignored). A fresh worktree
> lacks it; build it first (about 4 minutes), then run `xcodebuild`:
>
> ```sh
> PATH=$HOME/.local/zig-0.17.1:$PATH zig build -Doptimize=Debug -Demit-macos-app=false -Demit-xcframework=true -Dxcframework-target=native
> ```
>
> Keep `-Dxcframework-target=native`. The default `universal` writes
> `macos-arm64_x86_64/`, which the verify scripts don't find. Don't copy a
> framework from another worktree; it may be stale. The Debug app also needs
> `zig-out/share` (vim, zsh, terminfo) copied or symlinked into a fresh worktree.

- **Build + launch Dev (terminal)**:
  `xcodebuild -project macos/Ghostties.xcodeproj -scheme Ghostties -configuration Debug -derivedDataPath macos/build ARCHS=arm64 ONLY_ACTIVE_ARCH=YES`,
  then `open "macos/build/Build/Products/Debug/Ghostties Dev.app"`. From inside a
  Ghostties terminal, prefix `env -u GHOSTTIES_SESSION_ID -u GHOSTTIES_LAUNCHER`.
  Agents build and launch it for Sean; never hand him steps.
- **Try a draft without building it**: CI keeps the app each branch build makes for
  three days. `scripts/open-draft-app.sh <run id>` downloads it and opens it.
  It has its own bundle ID, threads and settings (`Ghostties (com.seansmithdesign.ghostties.draft)`),
  so it runs beside the installed app and Dev. Like Dev, it shares the Ghostty config,
  `~/.ghostties` and the Claude hooks. All drafts share its one ID, so quit one before
  opening the next, and delete its folder when done.
- **Xcode** is only for when it's really required (something the terminal genuinely can't do), never the default path.
- **Build (release, CLI)**:
  `xcodebuild -project macos/Ghostties.xcodeproj -scheme Ghostties -configuration Release -derivedDataPath macos/build ARCHS=arm64 ONLY_ACTIVE_ARCH=YES`
- **Clean rebuild**: `rm -rf macos/build`, then the command above
- **Launch built app**: `open macos/build/Build/Products/Release/Ghostties.app`
- **Test (macOS app)**: the `xcodebuild test` command in [TESTING.md](TESTING.md)
- **Test (Swift package)**: `cd cli && swift test --parallel`
- **DialKit inspector** (live-tunes Dev; start it before Dev): `bash scripts/open-dialkit.sh` (starts detached, returns at once; `--foreground` for humans)
- **Browser (CEF)**: `bash scripts/download-cef.sh` — ~300MB, only needed for
  the embedded browser
- **Formatting**: `zig fmt .` · `swiftlint lint --strict --fix` · `prettier -w .`

Zig-only commands, not verified here; they need zig 0.17.1 on `PATH`:
`zig build run -Doptimize=ReleaseFast` (build + launch),
`zig build -Demit-macos-app=false` (Zig only, skips the app bundle),
`zig build test` (slow; prefer `-Dtest-filter=<name>`).

See [TESTING.md](TESTING.md) for what each suite covers and the two xcodebuild
flags you need from the command line.

Editing docs? [docs/INFORMATION-ARCHITECTURE.md](docs/INFORMATION-ARCHITECTURE.md)
says who each file is for and how each one is meant to stay true. Do not add a new
document without answering the questions in it.

## Checks

- Run `python3 -I scripts/check-repo.py`, `bash scripts/check-test-defaults.sh` and `cd cli && swift test --filter RepoGuardTests`. They cover links, local paths, versions and site copy; test defaults; and font, spacing, radius, colour and hook-script rules.
- A failure usually means a past bug is back: fix the code, not the guard. If you removed literals and `allowlistHasNoSlack` fails, lower that file's number instead.
- `legacyAllowlist` in `ColorLiteralLintTests.swift` may only shrink. Never raise it to get a pass.
- Rules live in those two scripts and `cli/Tests/RepoGuardTests/`.

## Directory structure

- `src/` — shared Zig core (upstream's terminal)
- `macos/` — the macOS app
- `cli/` — Swift package: `gt` CLI, `ghostties-mcp` server, `GhosttiesCore`
- `macos/Sources/Features/Ghostties/` — workspace sidebar (the fork's main addition)
- `macos/Sources/Features/Terminal/` — upstream terminal, integration points
- `macos/Tests/Workspace/` — sidebar unit tests

## Module naming

- `PRODUCT_MODULE_NAME = Ghostty` — all Swift code uses `import Ghostty` (do NOT change)
- `PRODUCT_NAME = Ghostties` — the `.app` bundle name
- Xcode project, scheme and target: `Ghostties`
- Test targets keep upstream's names: `GhosttyTests` / `GhosttyUITests`

## Issues and PRs

Don't open issues or pull requests unless you've been asked to. When you are,
always target `SeanSmithWorks/ghostties` — never upstream.
