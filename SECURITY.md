# Security Policy

## Reporting a vulnerability

**Please don't open a public issue for a security problem.**

Report it through GitHub's private vulnerability reporting (Security tab, then Report a vulnerability):
[Report a vulnerability](https://github.com/SeanSmithWorks/ghostties/security/advisories/new)

I'll acknowledge within a few days. This is a personal project, not a company with
an on-call rotation, so don't expect an SLA.

## What's in scope

Ghostties adds a workspace sidebar, the `gt` CLI, and an MCP server on top of
Ghostty. In-scope issues include:

- The `gt` CLI reading or writing outside its intended paths
- The MCP server exposing data or actions it shouldn't
- Task and session files leaking data across projects
- Problems with the update mechanism (Sparkle), signing, or notarization
- The embedded browser panel escaping its sandbox
- The loopback control endpoint the app runs for `gt browser` and `gt thread` (bound to 127.0.0.1 and guarded by a per-launch token)
- The private local file and folder serving behind `gt browser open`

## What's out of scope here

**Vulnerabilities in the terminal itself** (the emulator, parser, renderer, font
handling, shell integration) belong to upstream Ghostty. Report those to
[ghostty-org/ghostty](https://github.com/ghostty-org/ghostty/security) so every
Ghostty user gets the fix, not just Ghostties users. If a fix lands upstream,
Ghostties picks it up when it merges.

Third-party components (Chromium Embedded Framework, Sparkle) should be reported to
their own projects. If a known CVE affects a version Ghostties pins, that *is* worth
telling me about. I'll bump it.

## Supported versions

Only the most recent release gets fixes. Ghostties is pre-1.0 and ships from a
single release channel; there are no maintained older branches.
