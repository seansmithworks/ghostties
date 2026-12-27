import Foundation
import OSLog

/// Registers Ghostties' status-reporting hook into Codex's own
/// `<CODEX_HOME>/hooks.json` (default `~/.codex/hooks.json`) — a file
/// entirely separate from `HookInstaller`'s Claude Code seed, and one Sean
/// may already have other hooks configured in.
///
/// Codex hook trust is PER ARRAY POSITION (`hooks.state."<path>:<event>:
/// <arrayIndex>:<innerIndex>"`, Codex's own `config.toml` key — verified via
/// `codex doctor`/binary strings against codex-cli 0.153.0, never read or
/// written here). Prepending or reordering an existing entry re-indexes it
/// and silently un-trusts it (`exec` skips an untrusted hook with no
/// error). So every edit this type makes is APPEND-ONLY: existing event
/// arrays and their entries are left exactly as parsed, and Ghostties'
/// entry is appended at the end of its event's array (or the array is
/// created if the event has none yet). This type never writes a trust
/// marker and never uses `--dangerously-bypass-hook-trust` — Sean approves
/// the new entry once in Codex's own review UI.
///
/// Add once, self-guarding: `registeredKey` records the first successful
/// registration so a user who removes the hook keeps it removed (Codex
/// launches call `register` every time).
///
/// `command` must be ONE shell string. Codex rejects the whole file when any
/// `command` is an array, which turns off every hook the user has, not just
/// ours (verified with codex-cli 0.178.0). The written string is a silent
/// no-op when the script is gone (`guardedCommand`). `repair` rewrites the
/// arrays older versions wrote, in place, at the same array position, and
/// never a string. It runs at every app launch, not once, because an older
/// build sharing this file can write the arrays back; it writes only when
/// one of our entries needs rewriting. Because Codex trust is keyed to the
/// entry, a rewritten entry may need approving once more in Codex's review
/// UI.
///
/// The read-modify-write behind `register` and `repair` takes no
/// file lock. A Codex process writing to `hooks.json` concurrently (e.g.
/// approving a hook in its own review UI) between this type's read and its
/// atomic replace could have that write silently lost. Acceptable: Codex
/// writes this file rarely (only on a trust decision), so the window is
/// narrow and the loss is recoverable — the user re-approves.
struct CodexHookRegistrar {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.ghostties",
        category: "CodexHookRegistrar"
    )

    /// Set in Ghostties' defaults once the hook has been registered.
    static let registeredKey = "ghostties.codexHookRegistered"

    /// Default location of Codex's hook config file.
    static var defaultHooksJSONPath: String {
        ("~/.codex/hooks.json" as NSString).expandingTildeInPath
    }

    /// Every event Ghostties wants a Codex hook entry for — the Codex
    /// equivalents of what `ghostties-status.sh` is already registered for
    /// under Claude Code (`PermissionRequest` has no Codex analog reported
    /// to `ClaudeStateStore` yet — see `agent-data.md`/plan note "Codex has
    /// no Notification event").
    static let events = [
        "SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse",
        "Stop", "SessionEnd",
    ]

    /// Register Ghostties' hook into `hooksJSONPath`, creating the file
    /// (and its parent directory) if absent. Returns `true` if the file is
    /// now in the desired state (including "already was" — idempotent, not
    /// "just wrote"); `false` on any failure, including a malformed
    /// existing file, which is left untouched rather than overwritten.
    @discardableResult
    static func register(
        hooksJSONPath: String = defaultHooksJSONPath,
        scriptPath: String,
        defaults: UserDefaults = AppDefaults.store
    ) -> Bool {
        if defaults.bool(forKey: registeredKey) {
            return repair(hooksJSONPath: hooksJSONPath, scriptPath: scriptPath)
        }
        guard sync(hooksJSONPath: hooksJSONPath, scriptPath: scriptPath, addMissing: true) else { return false }
        defaults.set(true, forKey: registeredKey)
        return true
    }

    /// Rewrite any of our entries that are in an old form, and nothing else:
    /// never adds an entry, so a removed hook stays removed, and writes
    /// nothing when there is nothing of ours to rewrite.
    @discardableResult
    static func repair(
        hooksJSONPath: String = defaultHooksJSONPath,
        scriptPath: String
    ) -> Bool {
        sync(hooksJSONPath: hooksJSONPath, scriptPath: scriptPath, addMissing: false)
    }

    /// The hook's command line: `ClaudeHookRegistrar.guardedCommand` (path
    /// single-quoted, silent no-op when the script is missing) with the
    /// `codex` argument.
    static func guardedCommand(scriptPath: String) -> String {
        ClaudeHookRegistrar.guardedCommand(scriptPath: scriptPath, args: " codex")
    }

    /// The edit behind `register` and `repair`, in one read-modify-write:
    /// rewrites every array we wrote to the guarded string and, if `addMissing`,
    /// appends our entry to events that have none.
    private static func sync(hooksJSONPath: String, scriptPath: String, addMissing: Bool) -> Bool {
        let fm = FileManager.default
        // Write through a symlinked hooks.json (dotfiles repos) rather than
        // replacing the link with a plain file.
        let path = URL(fileURLWithPath: hooksJSONPath).resolvingSymlinksInPath().path

        var root: [String: Any]
        if fm.fileExists(atPath: path) {
            guard let data = fm.contents(atPath: path) else {
                logger.error("Could not read \(path, privacy: .public)")
                return false
            }
            // Empty file: treat as "no hooks yet", not malformed — some
            // tools touch an empty file as a placeholder.
            if data.isEmpty {
                root = [:]
            } else {
                guard let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    logger.error("hooks.json is not a valid JSON object — leaving untouched")
                    return false
                }
                root = parsed
            }
        } else {
            root = [:]
        }

        // A key that exists with an unexpected shape is the user's, not ours
        // to replace: leave the whole file untouched rather than overwrite it.
        if root["hooks"] != nil, !(root["hooks"] is [String: Any]) {
            logger.error("hooks.json \"hooks\" is not an object — leaving untouched")
            return false
        }
        var hooks = root["hooks"] as? [String: Any] ?? [:]
        for event in events where hooks[event] != nil && !(hooks[event] is [[String: Any]]) {
            logger.error("hooks.json hooks.\(event, privacy: .public) is not an array of objects — leaving untouched")
            return false
        }
        var changed = false

        for event in events {
            var entries = hooks[event] as? [[String: Any]] ?? []
            if containsGhosttiesEntry(entries) {
                if guardExistingCommands(&entries, scriptPath: scriptPath) {
                    hooks[event] = entries
                    changed = true
                }
            } else if addMissing {
                entries.append(ghosttiesEntry(scriptPath: scriptPath))
                hooks[event] = entries
                changed = true
            }
        }

        guard changed else { return true }
        root["hooks"] = hooks

        guard let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else {
            logger.error("Failed to serialize hooks.json")
            return false
        }

        let dir = (path as NSString).deletingLastPathComponent
        if !dir.isEmpty, !fm.fileExists(atPath: dir) {
            do {
                try fm.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            } catch {
                logger.error("Failed to create \(dir, privacy: .public): \(error.localizedDescription)")
                return false
            }
        }

        // Same-directory temp file + rename/replace, matching HookInstaller
        // and ghostties-status.sh — never leaves the destination half-written.
        let tmpPath = path + ".tmp"
        do {
            try data.write(to: URL(fileURLWithPath: tmpPath))
            if fm.fileExists(atPath: path) {
                _ = try fm.replaceItemAt(URL(fileURLWithPath: path), withItemAt: URL(fileURLWithPath: tmpPath))
            } else {
                try fm.moveItem(atPath: tmpPath, toPath: path)
            }
        } catch {
            logger.error("Failed to write hooks.json: \(error.localizedDescription)")
            try? fm.removeItem(atPath: tmpPath)
            return false
        }

        return true
    }

    /// One `{"matcher": "", "hooks": [{"type": "command", "command": "...",
    /// "async": true}]}` entry, invoking the script (guarded) with a trailing
    /// "codex" argument so `ghostties-status.sh` tags every state file it writes
    /// `"agent":"codex"`.
    private static func ghosttiesEntry(scriptPath: String) -> [String: Any] {
        [
            "matcher": "",
            "hooks": [
                [
                    "type": "command",
                    "command": guardedCommand(scriptPath: scriptPath),
                    "async": true,
                ],
            ],
        ]
    }

    /// True if `command` counts as our hook being registered: a command line
    /// (see `ClaudeHookRegistrar.classify`), the `/bin/sh -c` array typed out
    /// by hand as a line, or an array we wrote. Broader than what `repair`
    /// rewrites, which is arrays only.
    private static func isGhosttiesCommand(_ command: Any?) -> Bool {
        if let argv = command as? [String] { return isOurArray(argv) }
        guard let line = command as? String else { return false }
        let shLine = "/bin/sh -c '[ -x \"$1\" ] && \"$1\" codex || true' sh "
        if line.hasPrefix(shLine) {
            let script = line.dropFirst(shLine.count).trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
            return ClaudeHookRegistrar.isScriptWord(script)
        }
        return ClaudeHookRegistrar.classify(line) != nil
    }

    /// Exactly the two array forms we wrote: `[script, "codex"]` and
    /// `["/bin/sh", "-c", <guard>, "sh", script]`.
    private static func isOurArray(_ argv: [String]) -> Bool {
        if let first = argv.first, ClaudeHookRegistrar.isScriptWord(first) {
            return Array(argv.dropFirst()) == ["codex"]
        }
        return argv.count == 5
            && Array(argv.prefix(4)) == ["/bin/sh", "-c", "[ -x \"$1\" ] && \"$1\" codex || true", "sh"]
            && ClaudeHookRegistrar.isScriptWord(argv[4])
    }

    private static func containsGhosttiesEntry(_ entries: [[String: Any]]) -> Bool {
        entries.contains { entry in
            ((entry["hooks"] as? [[String: Any]]) ?? []).contains { isGhosttiesCommand($0["command"]) }
        }
    }

    /// Rewrite every `command` that is one of our old arrays to the guarded
    /// string in place (same array positions), leaving every other key as
    /// parsed. `true` if any changed.
    private static func guardExistingCommands(_ entries: inout [[String: Any]], scriptPath: String) -> Bool {
        let guarded = guardedCommand(scriptPath: scriptPath)
        var changed = false
        for i in entries.indices {
            guard var inner = entries[i]["hooks"] as? [[String: Any]] else { continue }
            var entryChanged = false
            for j in inner.indices {
                guard let argv = inner[j]["command"] as? [String], isOurArray(argv) else { continue }
                inner[j]["command"] = guarded
                entryChanged = true
            }
            if entryChanged {
                entries[i]["hooks"] = inner
                changed = true
            }
        }
        return changed
    }
}
