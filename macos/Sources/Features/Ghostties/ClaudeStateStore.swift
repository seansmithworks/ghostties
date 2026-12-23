import Combine
import CryptoKit
import Foundation
import GhosttiesCore

/// Raw on-disk shape written by `ghostties-status.sh` to
/// `~/.ghostties/state/<GHOSTTIES_SESSION_ID>.json`: `{"ghosttiesSessionId",
/// "updatedAt","hook"}`, where `hook` is the Claude Code hook payload
/// verbatim. `updatedAt` is unix seconds (`date +%s`).
struct ClaudeHookWrapper: Decodable {
    let ghosttiesSessionId: String
    let updatedAt: Double
    let hook: ClaudeHookPayload

    /// `"claude"` or `"codex"` — written by `ghostties-status.sh` from its
    /// invocation argument (`ghostties-status.sh codex` for a Codex hook,
    /// unset/absent for Claude). Absent on every file written before this
    /// field existed, which is always a Claude session.
    let agent: String?

    /// `$GHOSTTIES_LAUNCHER` at spawn time (e.g. `cco`, `devdesk`), written by
    /// `ghostties-status.sh`. Absent for a shell-hosted `claude` with no
    /// wrapper, or a state file predating this field.
    let launcher: String?
}

/// The union of hook payload keys `ClaudeStateStore.derive(from:)` cares
/// about, across every event Sean's `~/.claude/settings.json` registers
/// (`UserPromptSubmit`, `PreToolUse`, `PostToolUse`, `Stop`, `Notification`,
/// `PermissionRequest`, `SessionEnd`). Unlisted keys in the real payload
/// (e.g. `background_tasks`) are ignored by `Decodable`, not an error.
/// `tool_input` is decoded only as the narrow `ToolInputSummary` below. Measured shapes: `docs/plans/session-row-status/gate-evidence.md`.
struct ClaudeHookPayload: Decodable {
    let hookEventName: String
    let toolName: String?
    let notificationType: String?
    let sessionId: String?
    let cwd: String?
    /// The agent CLI's own transcript/rollout file for this conversation.
    /// Claude Code always includes it; Codex's hook payload includes it too
    /// (`gate-evidence.md`/spike 2026-09-13). Used by `AgentResume` to
    /// gate a Claude resume on the transcript still existing.
    let transcriptPath: String?
    /// The few `tool_input` fields the session popover shows for a
    /// `PermissionRequest`. Nil when the payload has no `tool_input`.
    let toolInput: ToolInputSummary?
    /// `UserPromptSubmit`'s `prompt` — real user text. Held in memory only
    /// by `SessionSummary`; never persisted, logged, or written to a fixture.
    let prompt: String?
    /// `PreToolUse`/`PostToolUse`'s `tool_use_id`, used only to count each
    /// edit once when `refresh()` re-reads an unchanged file.
    let toolUseId: String?
    /// `PostToolUseFailure`'s `is_interrupt`: the failure was a user abort.
    let isInterrupt: Bool?
    /// `Notification`'s `message` text (identifies a notification-origin prompt).
    let message: String?
    /// The user turn this event belongs to: every event of one turn shares
    /// it, so it tells two turns apart, never two prompts within one turn.
    let promptId: String?

    enum CodingKeys: String, CodingKey {
        case isInterrupt = "is_interrupt"
        case message
        case promptId = "prompt_id"
        case hookEventName = "hook_event_name"
        case toolName = "tool_name"
        case toolInput = "tool_input"
        case prompt
        case toolUseId = "tool_use_id"
        case notificationType = "notification_type"
        case sessionId = "session_id"
        case cwd
        case transcriptPath = "transcript_path"
    }

    /// The pre-existing fields decode exactly as the synthesized conformance
    /// did: a wrongly-typed value throws and the state file is skipped. Only
    /// the fields added for the popover (`tool_input`, `prompt`,
    /// `tool_use_id`) are tolerant — a wrongly-typed one becomes nil instead
    /// of failing the payload (and the session's state with it).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hookEventName = try c.decode(String.self, forKey: .hookEventName)
        toolName = try c.decodeIfPresent(String.self, forKey: .toolName)
        notificationType = try c.decodeIfPresent(String.self, forKey: .notificationType)
        sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId)
        cwd = try c.decodeIfPresent(String.self, forKey: .cwd)
        transcriptPath = try c.decodeIfPresent(String.self, forKey: .transcriptPath)
        toolInput = try? c.decodeIfPresent(ToolInputSummary.self, forKey: .toolInput)
        prompt = try? c.decodeIfPresent(String.self, forKey: .prompt)
        toolUseId = try? c.decodeIfPresent(String.self, forKey: .toolUseId)
        isInterrupt = try? c.decodeIfPresent(Bool.self, forKey: .isInterrupt)
        message = try? c.decodeIfPresent(String.self, forKey: .message)
        promptId = try? c.decodeIfPresent(String.self, forKey: .promptId)
    }
}

/// The subset of a hook's `tool_input` object the session popover renders:
/// `command` + `description` (Bash), `file_path` (Edit/Write/Read-style
/// tools). Every field is optional and decoding never throws — a missing,
/// non-object, or wrongly-typed `tool_input` yields an all-nil summary rather
/// than failing the whole hook payload (and with it the session's state).
struct ToolInputSummary: Decodable, Equatable {
    let command: String?
    let description: String?
    let filePath: String?
    /// First of the other single-target keys tools use in place of
    /// `file_path` (Glob/Grep `pattern`, Notebook `notebook_path`, `path`,
    /// WebFetch `url`), for the "first arg" of a non-Bash tool line.
    let firstArgument: String?
    /// `AskUserQuestion`'s `questions[].question` strings, in order. Empty for
    /// every other tool.
    let questions: [String]
    /// Stable SHA-256 of the whole `tool_input` (sorted keys), so two prompts
    /// that differ only in fields the summary drops (an Edit's new_string)
    /// still fingerprint differently. Empty when there was no object.
    let digest: String

    private struct Question: Decodable { let question: String? }

    private enum Keys: String, CodingKey {
        case command, description, questions
        case filePath = "file_path"
        case path, pattern, url
        case notebookPath = "notebook_path"
    }

    init(command: String? = nil, description: String? = nil, filePath: String? = nil, firstArgument: String? = nil,
         questions: [String] = [], digest: String = "") {
        self.questions = questions
        self.digest = digest
        self.command = command
        self.description = description
        self.filePath = filePath
        self.firstArgument = firstArgument
    }

    init(from decoder: Decoder) throws {
        guard let c = try? decoder.container(keyedBy: Keys.self) else {
            self.init()
            return
        }
        let digest = (try? decoder.singleValueContainer().decode(CanonicalJSON.self))
            .map { SHA256.hash(data: Data($0.canonical.utf8)).map { String(format: "%02x", $0) }.joined() } ?? ""
        func string(_ key: Keys) -> String? {
            guard let value = try? c.decodeIfPresent(String.self, forKey: key), !value.isEmpty else { return nil }
            return value
        }
        self.init(
            command: string(.command),
            description: string(.description),
            filePath: string(.filePath),
            firstArgument: string(.notebookPath) ?? string(.path) ?? string(.pattern) ?? string(.url),
            questions: (try? c.decodeIfPresent([Question].self, forKey: .questions))?
                .compactMap { $0.question }.filter { !$0.isEmpty } ?? [],
            digest: digest
        )
    }
}

/// Minimal JSON value with a canonical (sorted-key) serialization, used only
/// to digest a hook's `tool_input`.
private enum CanonicalJSON: Decodable {
    case null, bool(Bool), number(Double), string(String), array([CanonicalJSON]), object([String: CanonicalJSON])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([CanonicalJSON].self) { self = .array(v) }
        else { self = .object(try c.decode([String: CanonicalJSON].self)) }
    }

    var canonical: String {
        switch self {
        case .null: return "null"
        case .bool(let v): return v ? "true" : "false"
        case .number(let v): return String(v)
        case .string(let v): return "\(v.count):\(v)"
        case .array(let v): return "[" + v.map(\.canonical).joined(separator: ",") + "]"
        case .object(let v):
            return "{" + v.keys.sorted().map { "\($0.count):\($0)=" + v[$0]!.canonical }.joined(separator: ",") + "}"
        }
    }
}

/// What a session is doing right now, for the popover's "what's happening"
/// block. Lives ONLY in memory in `ClaudeStateStore.summaries`, separate from
/// `states` (whose contents feed the indicator caches): it is built from the
/// hook stream as events are ingested, because the state file is
/// last-event-wins and the prompt is overwritten by the next tool event.
/// Never persisted -- `prompt` is real user text.
struct SessionSummary: Equatable {
    /// The last `UserPromptSubmit` prompt, whitespace collapsed. nil until one
    /// has been seen (e.g. after an app relaunch, mid-turn).
    private(set) var prompt: String?
    /// Latest `PreToolUse`, as "running npm test" / "editing config.ts".
    private(set) var currentStep: String?
    /// True after `Stop`, until the next prompt.
    private(set) var isDone = false
    private(set) var updatedAt = Date.distantPast

    /// A repeated read of the same file (`refresh()` re-decodes every file on
    /// every directory change) must not double-count.
    private var lastEventKey: String?

    static let maxPromptLength = 400
    static let maxCommandLength = 80

    init() {}

    /// Test/fixture seam: an already-built summary.
    init(prompt: String?, currentStep: String? = nil, isDone: Bool = false, updatedAt: Date = Date()) {
        self.prompt = prompt
        self.currentStep = currentStep
        self.isDone = isDone
        self.updatedAt = updatedAt
    }

    /// Fold one hook event in. Idempotent for a repeated read of the same
    /// file. `updatedAt` is unix SECONDS, so two events in one second are
    /// told apart by `tool_use_id`, not the timestamp.
    mutating func ingest(_ hook: ClaudeHookPayload, updatedAt: Date) {
        let key = "\(updatedAt.timeIntervalSince1970)|\(hook.hookEventName)|\(hook.toolUseId ?? "")"
        guard key != lastEventKey else { return }

        switch hook.hookEventName {
        case "UserPromptSubmit":
            self = SessionSummary()
            let text = hook.prompt.map(Self.collapse) ?? ""
            prompt = text.isEmpty ? nil : String(text.prefix(Self.maxPromptLength))
        case "PreToolUse":
            isDone = false
            currentStep = Self.step(tool: hook.toolName, input: hook.toolInput)
        case "PostToolUse":
            // Nothing to record, but the session is still alive: refresh `updatedAt`.
            break
        case "Stop":
            isDone = true
            currentStep = nil
        default:
            return
        }
        lastEventKey = key
        self.updatedAt = updatedAt
    }

    static func collapse(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func firstLine(_ command: String) -> String {
        let line = command.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let trimmed = collapse(line)
        return trimmed.count > maxCommandLength ? String(trimmed.prefix(maxCommandLength)) + "…" : trimmed
    }

    private static func basename(_ path: String?) -> String? {
        path.map { ($0 as NSString).lastPathComponent }.flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func step(tool: String?, input: ToolInputSummary?) -> String? {
        guard let tool, !tool.isEmpty else { return nil }
        switch tool {
        case "Bash":
            return input?.command.map { "running " + firstLine($0) } ?? "running a command"
        case "Edit", "Write", "MultiEdit":
            return basename(input?.filePath).map { "editing " + $0 } ?? "editing"
        case "Read":
            return basename(input?.filePath).map { "reading " + $0 } ?? "reading"
        case "Grep", "Glob":
            return "searching"
        case "Task", "Agent":
            return "running a subagent"
        default:
            return tool.lowercased()
        }
    }
}

/// A permission or tool-use identity carried by a `needsPermission` state.
///
/// `toolUseId` is `String?`, not `String`, because `PermissionRequest`
/// carries no `tool_use_id` of its own (gate-evidence E2), and because the
/// state file is last-event-wins, the preceding `PreToolUse`'s id has
/// already been overwritten by the time this event lands on disk. Pairing
/// a permission prompt back to its triggering tool call is a Phase 4
/// concern (in-memory PreToolUse tracking), not this phase's.
struct StructuredPrompt: Equatable {
    let toolName: String
    let toolUseId: String?
    /// What the tool is about to do — carried here and nowhere else, so it
    /// exists only while the state is `.needsPermission`.
    var toolInput: ToolInputSummary? = nil
    /// A `Notification`-origin prompt's message text (no tool fields exist).
    var message: String? = nil
    /// The hook's `prompt_id`; see `ClaudeStateStore.resolve`.
    var promptId: String? = nil
}

/// Decoded, derived state for one Ghostties session, keyed by
/// `ghosttiesSessionId` (== `AgentSession.id` == `GHOSTTIES_SESSION_ID`).
struct ClaudeState: Equatable {
    typealias Kind = AgentReportedState

    let ghosttiesSessionId: UUID
    let claudeSessionId: String
    let cwd: String
    let state: Kind
    let structuredPrompt: StructuredPrompt?
    let updatedAt: Date
}

/// A row-facing summary of why a session needs the user's attention.
/// `ClaudeStateStore.attention(for:)` is what Phases 3-5 will consume;
/// nothing reads it yet in this phase.
enum AttentionPayload: Equatable {
    case freeform
    case permission(toolName: String, toolUseId: String?)
}

/// Reads Claude Code's own idea of session state from
/// `~/.ghostties/state/<id>.json`, written by the `ghostties-status.sh`
/// hook (seeded by `HookInstaller`), and exposes it as a small in-memory
/// map so `SessionCoordinator.indicatorState(for:)` can consult it as a
/// pure dictionary lookup — no filesystem access on the render path.
///
/// One instance is global (`.shared`), not per-window, because
/// `~/.ghostties/state/` is a single global directory regardless of how
/// many `SessionCoordinator`s (one per window) are alive.
@MainActor
final class ClaudeStateStore {
    static let shared = ClaudeStateStore(directoryURL: ClaudeStateStore.defaultDirectoryURL)

    /// How stale a state file can be before `state(for:)`/`attention(for:)`
    /// stop trusting it and fall back to today's output-based heuristics.
    /// A crashed or force-quit Claude process leaves its last hook event on
    /// disk forever otherwise.
    static let staleInterval: TimeInterval = 30 * 60

    private let directoryURL: URL
    private var states: [UUID: ClaudeState] = [:]
    /// In-memory "what's happening" per session; see `SessionSummary`. Kept
    /// apart from `states` on purpose -- nothing that feeds the indicator
    /// caches reads it, so ingesting summaries cannot change what they publish.
    private var summaries: [UUID: SessionSummary] = [:]
    /// What `promptsDidChange` compares against: each pending prompt's identity.
    private var pendingPrompts: [UUID: String] = [:]
    private var watcher: TaskFileWatcher?

    /// Fires after every `refresh()` rebuilds `states`, so a live consumer
    /// (the session popover) can re-derive instead of trusting a snapshot.
    let didRefresh = PassthroughSubject<Void, Never>()

    /// Fires when a pending prompt changes, even though the session's
    /// indicator stays `.needsAttention`: the only thing that tells the
    /// sidebar rows to redraw what they ask.
    let promptsDidChange = PassthroughSubject<Void, Never>()

    nonisolated static var defaultDirectoryURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".ghostties", isDirectory: true)
            .appendingPathComponent("state", isDirectory: true)
    }

    init(directoryURL: URL) {
        self.directoryURL = directoryURL
        ensureDirectory()
        let watcher = TaskFileWatcher(url: directoryURL) { [weak self] in
            self?.refresh()
        }
        self.watcher = watcher
        watcher.start()
    }

    // MARK: - Reads (pure, in-memory)

    /// The most recent Claude-derived state for a session, or nil if there is
    /// none, it has gone terminal (`.ended`), or it is stale (older than
    /// `staleInterval`). Callers fall through to today's heuristics on nil.
    func state(for id: UUID) -> ClaudeState? {
        guard let state = states[id] else { return nil }
        if state.state == .ended { return nil }
        guard Date().timeIntervalSince(state.updatedAt) <= Self.staleInterval else { return nil }
        return state
    }

    /// What the session's agent last said it was doing, however long ago. For
    /// a caller that knows by other means that the agent is still there.
    func lastReport(for id: UUID) -> ClaudeState.Kind? { states[id]?.state }

    /// Whether Claude Code is running in this session right now: a state
    /// exists and has not ended. Unlike `state(for:)` there is no age limit,
    /// so a session idle for hours still counts.
    func isClaudeAlive(for id: UUID) -> Bool {
        guard let state = states[id] else { return false }
        return state.state != .ended
    }

    /// Attention payload for a session, or nil unless the session's current
    /// state is `needsInput`/`needsPermission`. Not consumed anywhere yet —
    /// Phases 3-5 read this to render the second row line / Approve button.
    func attention(for id: UUID) -> AttentionPayload? {
        guard let state = state(for: id) else { return nil }
        switch state.state {
        case .needsInput:
            return .freeform
        case .needsPermission:
            guard let prompt = state.structuredPrompt else {
                return .permission(toolName: "", toolUseId: nil)
            }
            return .permission(toolName: prompt.toolName, toolUseId: prompt.toolUseId)
        case .busy, .idle, .ended:
            return nil
        }
    }

    /// The session's summary, or nil if no prompt has been seen this run or
    /// it has gone stale. The popover shows no summary block on nil.
    func summary(for id: UUID) -> SessionSummary? {
        guard let summary = summaries[id], summary.prompt != nil,
              Date().timeIntervalSince(summary.updatedAt) <= Self.staleInterval else { return nil }
        return summary
    }

    // MARK: - Writes

    /// Delete the state files for a session. Called from `SessionCoordinator
    /// .setStatus(_:for:)`'s terminal branch, the same seam that already
    /// clears both indicator caches, so a closed session's Claude state
    /// cannot outlive the session that owned it.
    func removeState(for id: UUID) {
        states.removeValue(forKey: id)
        summaries.removeValue(forKey: id)
        let fm = FileManager.default
        try? fm.removeItem(at: directoryURL.appendingPathComponent("\(id.uuidString).json"))
        try? fm.removeItem(at: directoryURL.appendingPathComponent("\(id.uuidString).todos.json"))
        try? fm.removeItem(at: directoryURL.appendingPathComponent("\(id.uuidString).permission.json"))
    }

    /// Delete `*.json` state files, and orphaned `*.tmp` files, older than
    /// 24h. `*.json` catches state left behind by a Claude process that
    /// crashed or was force-quit without a `SessionEnd` hook firing. `*.tmp`
    /// catches `ghostties-status.sh`'s `<dest>.<pid>.tmp` if the process dies
    /// between its `printf` and `mv -f` — `refresh()` and this sweep both
    /// filter on `.json`, so a `.tmp` is otherwise never noticed, let alone
    /// deleted, and it carries the same tool-name/prompt-text content as the
    /// state file it was about to become. Scoped to exactly this directory;
    /// symlink-aware stat so a planted symlink can't redirect the deletion
    /// outside it. Mirrors `SessionCoordinator.sweepStaleLauncherScripts()`.
    nonisolated static func sweepStale() {
        let fm = FileManager.default
        let dir = defaultDirectoryURL.path
        guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { return }

        let cutoff = Date().addingTimeInterval(-24 * 60 * 60)
        for name in entries {
            guard name.hasSuffix(".json") || name.hasSuffix(".tmp") else { continue }
            let path = (dir as NSString).appendingPathComponent(name)

            guard let attrs = try? fm.attributesOfItem(atPath: path),
                  attrs[.type] as? FileAttributeType == .typeRegular,
                  let modified = attrs[.modificationDate] as? Date,
                  modified < cutoff else { continue }

            try? fm.removeItem(atPath: path)
        }
    }

    // MARK: - Refresh (watcher callback only — never on the render path)

    /// Rebuild `states` from scratch by listing `directoryURL` and decoding
    /// every `<uuid>.json` file (never `*.todos.json`, which is out of
    /// scope this phase, and never `*.permission.json`, which is read only
    /// as a companion of its session's main file). One bad file is skipped, not fatal to the whole
    /// refresh. Full rebuild (not an incremental merge) is deliberate: the
    /// hook overwrites its one file per session on every event, and a
    /// rebuild is also how a deleted file's session naturally drops out.
    private func refresh() {
        // Do NOT call `ensureDirectory()` unconditionally here. Its
        // existing-directory branch does a `chmod`, and `TaskFileWatcher`'s
        // event mask includes `.attrib`, so a `chmod` on the watched
        // directory fires another `refresh()` ~150ms later. On the success
        // path below the directory's mode is already fine (we just listed
        // it), so calling it there would re-arm the watcher forever. On the
        // failure path it is called at most once per failed listing — once
        // `ensureDirectory()` repairs the mode, the *next* refresh (driven by
        // the hook's own `chmod 700` in `ghostties-status.sh`, or this same
        // repair's `.attrib` event) takes the success path above and stops
        // calling it, so it cannot loop.
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil
        ) else {
            // Self-heal a mode-drifted directory (e.g. `chmod 000` while
            // running) so a permanent EACCES doesn't wipe `states` forever.
            // `init`'s `ensureDirectory()` alone is not sufficient for this —
            // it only ever runs once, at construction.
            ensureDirectory()
            states = [:]
            summaries = [:]
            didRefresh.send()
            return
        }

        var newStates: [UUID: ClaudeState] = [:]
        var seen: Set<UUID> = []
        for url in entries {
            let name = url.lastPathComponent
            guard name.hasSuffix(".json"), !name.hasSuffix(".todos.json"),
                  !name.hasSuffix(".permission.json") else { continue }
            let stem = String(name.dropLast(".json".count))
            guard let ghosttiesSessionId = UUID(uuidString: stem) else { continue }
            guard let data = try? Data(contentsOf: url) else { continue }
            guard let wrapper = try? JSONDecoder().decode(ClaudeHookWrapper.self, from: data) else { continue }

            // Persist the resume record BEFORE `derive`'s event filtering —
            // every event carries the agent's own session id, and a resume
            // record must survive event kinds `derive` doesn't act on (and
            // `Stop`, which `derive` keeps but which deletes this same file
            // via `removeState(for:)` afterward). See `AgentResume`.
            persistResumeIfPresent(ghosttiesSessionId: ghosttiesSessionId, wrapper: wrapper)

            // Summary ingest: reads the same wrapper, writes only `summaries`.
            seen.insert(ghosttiesSessionId)
            if wrapper.hook.hookEventName == "SessionEnd" {
                summaries.removeValue(forKey: ghosttiesSessionId)
            } else {
                var summary = summaries[ghosttiesSessionId] ?? SessionSummary()
                summary.ingest(wrapper.hook, updatedAt: Date(timeIntervalSince1970: wrapper.updatedAt))
                summaries[ghosttiesSessionId] = summary
            }

            guard let derived = Self.derive(from: wrapper) else { continue }
            let sidecar = (try? Data(contentsOf: directoryURL.appendingPathComponent("\(stem).permission.json")))
                .flatMap { try? JSONDecoder().decode(ClaudeHookWrapper.self, from: $0) }
            let state = Self.resolve(derived, previous: states[derived.ghosttiesSessionId], wrapper: wrapper, pendingPermission: sidecar)
            newStates[state.ghosttiesSessionId] = state
        }
        states = newStates
        // A session whose file is gone has gone away.
        summaries = summaries.filter { seen.contains($0.key) }
        let prompts = newStates.compactMapValues { state in
            state.structuredPrompt.map { _ in "\(state.updatedAt.timeIntervalSince1970)|\(ApprovalFingerprint.make(state))" }
        }
        if prompts != pendingPrompts {
            pendingPrompts = prompts
            promptsDidChange.send()
        }
        didRefresh.send()
    }

    /// Create `directoryURL` at `0o700` if absent; enforce `0o700` on an
    /// existing one. These files carry tool names and per-session context —
    /// the same class of leak `SessionCoordinator.launcherScriptDir`'s
    /// comment warns about.
    ///
    /// The existing-directory branch only calls `setAttributes` when the
    /// current mode isn't already `0o700`. `TaskFileWatcher` watches this
    /// same directory with `.attrib` in its event mask, so an unconditional
    /// `chmod` here — even a no-op one — fires another debounced `refresh()`.
    /// `refresh()` calls this only on its failure path (a mode-drifted
    /// directory self-heal), never on success — this conditional-chmod guard
    /// is what keeps that call from looping: once the mode is `0o700` it's a
    /// no-op, so the retriggered `.attrib` refresh takes the success path
    /// and stops calling this method at all.
    private func ensureDirectory() {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: directoryURL.path, isDirectory: &isDir), isDir.boolValue {
            let currentMode = (try? fm.attributesOfItem(atPath: directoryURL.path))?[.posixPermissions] as? NSNumber
            if currentMode?.uint16Value != 0o700 {
                try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directoryURL.path)
            }
        } else {
            try? fm.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
    }

    // MARK: - Resume record (writes to WorkspaceStore, not `states`)

    /// Build an `AgentResume` from `wrapper` and hand it to
    /// `WorkspaceStore.updateResume(id:resume:)` (or the test seam), unless
    /// the hook payload carries no session id to resume. `updateResume`
    /// itself is the no-op guard for "replace only when it changed" — this
    /// method always calls it, on every refresh, for every file.
    private func persistResumeIfPresent(ghosttiesSessionId: UUID, wrapper: ClaudeHookWrapper) {
        guard let claudeSessionId = wrapper.hook.sessionId, !claudeSessionId.isEmpty else { return }
        let agent = AgentResume.Agent(rawValue: wrapper.agent ?? "claude") ?? .claude
        let resume = AgentResume(
            agent: agent,
            sessionId: claudeSessionId,
            transcriptPath: wrapper.hook.transcriptPath,
            cwd: wrapper.hook.cwd,
            launcher: wrapper.launcher
        )
#if DEBUG
        if let resumeWriterForTesting {
            resumeWriterForTesting(ghosttiesSessionId, resume)
            return
        }
#endif
        WorkspaceStore.shared.updateResume(id: ghosttiesSessionId, resume: resume)
    }

    // MARK: - Pure mapping (no filesystem — testable directly)

    /// Map one decoded hook payload to a `ClaudeState`, or nil if the event
    /// is not one this phase acts on. Pure function: no filesystem, no
    /// `self` access, so tests call it directly against fixtures built from
    /// the measured payload key sets in `gate-evidence.md`.
    static func derive(from wrapper: ClaudeHookWrapper) -> ClaudeState? {
        guard let ghosttiesSessionId = UUID(uuidString: wrapper.ghosttiesSessionId) else { return nil }
        let hook = wrapper.hook

        let kind: ClaudeState.Kind
        var structuredPrompt: StructuredPrompt?

        switch hook.hookEventName {
        case "PreToolUse" where hook.toolName == "AskUserQuestion":
            // A pending AskUserQuestion blocks on the user's answer: the
            // session needs them, it is not "working". The question text rides
            // in `structuredPrompt.toolInput` (hooks docs: tool_input.questions).
            kind = .needsInput
            structuredPrompt = StructuredPrompt(toolName: "AskUserQuestion", toolUseId: hook.toolUseId, toolInput: hook.toolInput, promptId: hook.promptId)
        case "PostToolUseFailure" where hook.isInterrupt == true:
            // `Stop` is skipped on user interrupt (hooks docs), so nothing
            // else would end "working": an aborted tool call lands on idle.
            kind = .idle
        case "UserPromptSubmit", "PreToolUse", "PostToolUse", "PostToolUseFailure", "PermissionDenied":
            // PostToolUseFailure / PermissionDenied: the blocked tool call
            // resolved and Claude carries on (hooks docs, "PostToolUseFailure"
            // and "PermissionDenied"), so a pending needs-you clears to busy.
            // Docs caveat: a user Esc fires neither, and `Stop` is skipped on
            // user interrupt -- the next event (e.g. UserPromptSubmit) clears it.
            kind = .busy
        case "Stop":
            kind = .idle
        case "PermissionRequest":
            kind = .needsPermission
            // toolUseId is nil — see StructuredPrompt's doc comment above.
            structuredPrompt = StructuredPrompt(toolName: hook.toolName ?? "", toolUseId: nil, toolInput: hook.toolInput, promptId: hook.promptId)
        case "Notification":
            switch hook.notificationType {
            case "permission_prompt":
                kind = .needsPermission
                structuredPrompt = StructuredPrompt(toolName: "", toolUseId: nil, message: hook.message, promptId: hook.promptId)
            case "idle_prompt":
                // "Claude finished responding ~60s ago": a finished session,
                // not one waiting on the user. Never attention.
                kind = .idle
            case "elicitation_dialog", "elicitation_url_dialog", "agent_needs_input":
                kind = .needsInput
            case "elicitation_complete", "elicitation_response":
                // The MCP elicitation resolved; Claude resumes. (The docs give
                // no clearing event for agent_needs_input: the next hook
                // event overwrites it.)
                kind = .busy
            default:
                return nil
            }
        case "SessionEnd":
            kind = .ended
        default:
            return nil
        }

        return ClaudeState(
            ghosttiesSessionId: ghosttiesSessionId,
            claudeSessionId: hook.sessionId ?? "",
            cwd: hook.cwd ?? "",
            state: kind,
            structuredPrompt: structuredPrompt,
            updatedAt: Date(timeIntervalSince1970: wrapper.updatedAt)
        )
    }

    /// The state file is last-event-wins, so a less specific notification can
    /// overwrite the record of a still-pending prompt. It must not erase one.
    /// - `idle_prompt` (Claude "finished ~60s ago") never speaks for a prompt:
    ///   keep the previous genuine attention state.
    /// - `permission_prompt` carries no tool field, only a message ("Claude
    ///   needs your permission"), and lands seconds after the
    ///   `PermissionRequest` it belongs to. The hook therefore keeps that
    ///   request in a sidecar (`<id>.permission.json`), written on
    ///   `PermissionRequest`, left alone by `Notification`, deleted by every
    ///   other event. A sidecar that exists beside a `permission_prompt` main
    ///   file is thus the request still pending, whatever the watcher
    ///   coalesced, and supplies the tool and its input. No sidecar means the
    ///   tool is unknown: the tool-less `derived`, which makes Approve stale.
    ///   (A `prompt_id` check would add nothing here: the sidecar's lifetime
    ///   already encodes "still pending".)
    /// - A pending question (`needsInput`) offers no Approve and has no
    ///   sidecar; a `permission_prompt` in the same turn leaves it alone.
    /// `PermissionRequest` names its tool, so it always replaces; so does a
    /// real `Stop` or any other event.
    static func resolve(
        _ derived: ClaudeState,
        previous: ClaudeState?,
        wrapper: ClaudeHookWrapper,
        pendingPermission: ClaudeHookWrapper? = nil
    ) -> ClaudeState {
        guard wrapper.hook.hookEventName == "Notification" else { return derived }
        switch wrapper.hook.notificationType {
        case "idle_prompt":
            guard let previous, previous.state == .needsPermission || previous.state == .needsInput else { return derived }
            return previous
        case "permission_prompt":
            if let previous, previous.state == .needsInput,
               let turn = previous.structuredPrompt?.promptId, turn == wrapper.hook.promptId {
                return previous
            }
            guard let pending = pendingPermission,
                  pending.hook.hookEventName == "PermissionRequest",
                  let tool = pending.hook.toolName, !tool.isEmpty else { return derived }
            // The pending request, verbatim: same prompt (message and all, which
            // is part of the approval fingerprint) and same time, so the Approve
            // already on screen for it stays answerable.
            return ClaudeState(
                ghosttiesSessionId: derived.ghosttiesSessionId,
                claudeSessionId: derived.claudeSessionId,
                cwd: derived.cwd,
                state: .needsPermission,
                structuredPrompt: StructuredPrompt(
                    toolName: tool, toolUseId: nil, toolInput: pending.hook.toolInput,
                    promptId: pending.hook.promptId
                ),
                updatedAt: Date(timeIntervalSince1970: pending.updatedAt)
            )
        default:
            return derived
        }
    }

    /// Test-only override for where `refresh()` persists a resume record,
    /// so tests never touch `WorkspaceStore.shared` / the real
    /// `workspace.json`. nil (production behavior — write to
    /// `WorkspaceStore.shared`) outside DEBUG builds and by default.
#if DEBUG
    var resumeWriterForTesting: ((UUID, AgentResume) -> Void)?

    /// Test-only: force a synchronous refresh from `directoryURL`, bypassing
    /// the watcher's 150ms debounce. Never used in production.
    func refreshForTesting() {
        refresh()
    }

    /// Test-only: seed an in-memory state directly on `.shared` without
    /// touching any filesystem, so `SessionCoordinator` tests can exercise
    /// the read path without ever writing to the real
    /// `~/.ghostties/state/`. Never used in production.
    func seedStateForTesting(_ state: ClaudeState) {
        states[state.ghosttiesSessionId] = state
    }
#endif
}
