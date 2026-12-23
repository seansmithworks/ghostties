# gt: Ghostties task CLI

Terminal-native read/write for `.ghostties/tasks/*.md`, the same task files the Ghostties sidebar app reads. Task commands edit those files directly and don't need the app. `gt browser` and `gt thread` talk to the running app, so it must be open. `gt` also ships inside the Ghostties app (see Bundled copy); the MCP server is built from source here and is not in the Homebrew cask or the DMG.

## Build

```sh
cd cli
swift build -c release
```

The binary is at `.build/release/gt`.

## Install

```sh
cp .build/release/gt /usr/local/bin/gt
```

### Bundled copy

The Ghostties app ships its own `gt` at `Ghostties.app/Contents/MacOS/gt`, and every Ghostties terminal has that folder **appended** to `PATH` (by the terminal core, after your shell startup files run). Because it is appended, a `gt` you installed yourself, git-town's included, always comes first; the bundled one is only the fallback. `which -a gt` lists them in that order. `gt browser open` works from the bundled copy with no install step.

> **Name conflict:** [git-town](https://www.git-town.com) also installs a `gt` binary. If you use git-town, install under a different name instead:
>
> ```sh
> cp .build/release/gt /usr/local/bin/ghostties-gt
> ```

## Requirements

- macOS 13+
- Swift 5.9+ (to build)

## Tasks directory discovery

`gt` walks up from the current directory looking for `.ghostties/tasks/`, git-style. If none is found, `gt new` creates one in the current directory.

## Subcommands

```
gt new <title> [--source <name>] [--branch <name>] [--project <name>] [--lane <lane>]
  Create a task. Prints the new file path. Default lane: backlog.

gt list [--lane <lane>] [--source <name>] [--project <name>]
  Print tasks sorted by lane priority (needs-you > running > review > inbox > backlog > done).
  Colorized when stdout is a tty.

gt focus <id>
  Write the task id to .ghostties/.focus. The app watches this file.

gt notes append <id> "<text>"
  Append a timestamped bullet to the task's ## Notes section.

gt done <id>
  Move the task to the done lane and stamp `completed:` in frontmatter.

gt browser [open] <url|file|folder> [--no-fallback]      (alias: gt b)
  Open a page in the browser beside this terminal. `open` is optional.
  http, https and about: URLs open as is. Bare domains get https; localhost
  and other loopback hosts get http. A file is served from its own folder, and a
  folder serves its index.html (or a listing). Broad folders are refused: /, /Users,
  your home folder, Desktop, Documents, Downloads and Library.
  Outside a Ghostties terminal it opens your default browser; --no-fallback fails instead.
  Needs the app running.

gt thread --name <name> [--worktree <slug>] [--brief-file <path>] [--cwd <folder>] [--] [brief...]   (alias: gt t)
  Open a background Claude tab nested under the caller's dispatcher in the sidebar.
  The brief is the trailing text, or --brief-file (gt reads the file itself). Put
  the brief after `--` if it starts with a dash. --cwd must be an existing folder
  under your home folder; default is the current folder. Prints the new session id.
  Needs the app running.

gt mcp install [--target <name>] [--scope <user|project|local>] [--force] [--dry-run]
  Register the Ghostties MCP server with an agent. Only claude-code (the default)
  is wired today; codex, cursor and aider fail with a "not yet" error.

gt smoke
  Offline self-check: create, verify and clean up a temp task file.
```

## Task id resolution

Every subcommand that takes an id accepts the full id (the filename stem) or an unambiguous prefix:

```sh
gt focus sea-14          # unambiguous prefix, ok
gt focus sea-1           # ambiguous, errors with list of candidates
```

## Lane names

Six lanes match the sidebar IA: `inbox`, `backlog`, `running`, `needs-you`, `review`, `done`. The alias `graveyard` is accepted as input (it maps to `done`); on-disk status is always `done` for compatibility with the macOS app parser.

## Exit codes

- `0`: success
- `1`: usage error
- `2`: task or directory not found
- `3`: ambiguous id

## Testing

Run the full test suite:

```sh
cd cli
swift test
```

Individual test targets:

```sh
swift test --filter GhosttiesCoreTests   # parser, store, directory discovery, cross-surface schema
swift test --filter GhosttiesMCPTests    # JSON-RPC protocol + the MCP tool handlers
```

`GhosttiesCoreTests/CrossSurfaceCoherenceTests.swift` asserts that task files written by this CLI (and the MCP server) match the exact frontmatter schema the macOS sidebar's `TaskFixtureParser` reads. If that test fails, do not commit. The three-surface architecture has drifted.

CI runs both test targets and compiles the macOS app on every pull request and every push to `main`. See `.github/workflows/test-ghostties.yml`.

## File format

Each task is a single markdown file with YAML-ish frontmatter. Example:

```markdown
---
title: Fix CEF build on arm64
source: github
source-id: gh-287
branch: cef-build
project: ghostties
created: 2026-04-22T22:35:00Z
status: running
---

## Goal

...

## Notes

- [2026-04-23 10:14] re-ran download-cef.sh; arm64 slice verified

## Activity

- 2026-04-22T22:35:00Z, Agent started from gh-287
```
