import Foundation
import GhosttiesCore

/// A persisted record of the underlying agent CLI's own conversation, so a
/// closed session's terminal can be relaunched with `--resume`/`resume`
/// instead of starting over. Written by `ClaudeStateStore.refresh()` from
/// the hook payload (before `derive`'s event filtering, so it survives
/// events `derive` doesn't act on) and read by `ResumePlan.command(for:)` at
/// relaunch time. Unlike the hook status files in `~/.ghostties/state/`
/// (deleted on `Stop`/`SessionEnd`), this lives on `AgentSession` in
/// `workspace.json` — it must outlive the process that reported it.
struct AgentResume: Codable, Hashable {
    enum Agent: String, Codable {
        case claude
        case codex
    }

    var agent: Agent
    /// The agent CLI's own session id (Claude's `session_id`, Codex's
    /// rollout id) — NOT `AgentSession.id` (the Ghostties row identity).
    var sessionId: String
    /// Claude's transcript file, or Codex's rollout file. Existence is
    /// checked at relaunch time for Claude only — Codex is migrating
    /// rollouts to a DB and its path isn't a reliable existence proxy.
    var transcriptPath: String?
    /// Working directory at the time this record was last written. Codex's
    /// `resume` does not restore cwd on its own — `ResumePlan` passes this
    /// explicitly via `-C`.
    var cwd: String?
    /// `$GHOSTTIES_LAUNCHER` at spawn time (e.g. `cco`, `devdesk`), or nil for
    /// a shell-hosted `claude` with no wrapper. Only meaningful for
    /// `.claude` — Codex has no equivalent wrapper convention.
    var launcher: String?
}

/// Persistent metadata for a terminal session.
///
/// This is the Codable record stored in workspace.json. Runtime state (the actual
/// SurfaceView reference, live status) lives in SessionCoordinator and is NOT persisted.
///
/// On app restart, previously active sessions appear as "Exited" with a relaunch option.
struct AgentSession: Identifiable, Codable, Hashable {
    let id: UUID
    var name: String
    var templateId: UUID
    var projectId: UUID

    /// Explicit ordering within a project. Nil means this session predates
    /// drag-and-drop reorder and will be sorted alphabetically. This field is
    /// scoped PER-PROJECT ONLY (`WorkspaceStore.sessions(for:)`/`moveSession`
    /// number each project's sessions independently starting at 0) — never use
    /// it as a sort key for a flat, cross-project list. `RecentsListView`'s
    /// Sessions tab intentionally ignores it for exactly this reason: two
    /// projects both numbering from 0 would otherwise interleave (A1, B1, A2,
    /// B2, A3) instead of preserving each session's true creation order.
    var sortOrder: Int?

    /// The last moment this session produced output, was focused, or transitioned
    /// out of idle. Drives the session-level "Recent" bucket inside an expanded project.
    /// Nil means this session predates the timestamp system or has never been touched.
    var lastActiveAt: Date?

    /// The last output-activity signal from this session — a terminal title
    /// event (the same proxy `SessionIndicatorState` uses), captured by
    /// `SessionCoordinator.subscribeToOutput`'s sink, never by focus,
    /// selection, or keyboard cycling. Unlike `lastActiveAt` (which also
    /// advances on a plain "touch"), this is what the Sessions-row timestamp
    /// and the Archive sort mean by "last active": last did something, not
    /// last looked at. Persisted to `workspace.json`. Nil means this session
    /// predates the field ever being written — see `displayTimestamp` for the
    /// read-side fallback.
    var lastOutputAt: Date?

    /// True once the user has manually renamed this session via the sidebar
    /// context menu. A pinned name is locked — incoming agent title updates
    /// (see `SessionTitleSanitizer` / `SessionCoordinator`) stop overwriting it
    /// until the pin is explicitly cleared. Defaults to `false` so existing
    /// sessions keep syncing automatically.
    var isNamePinned: Bool

    /// The pixel-art ghost character displayed for this session in the Sessions list.
    /// Nil means this session predates the per-session ghost system (falls back to a
    /// hash-derived ghost or a plain colored indicator — never re-rolled on render).
    var ghostCharacter: GhostCharacter?

    /// A session pin written by older builds. Kept for decoding only, so
    /// workspace files that carry it still load and keep the value. Pinning
    /// is a project-only concept: no surface sets or shows a session pin,
    /// and every render path reads `isPinnedForDisplay()`, which is `false`
    /// while `SessionPinning.isAvailable` is. Defaults to `false`.
    var isPinned: Bool

    /// Explicit ordering within whichever Sessions-tab section this session
    /// currently belongs to (Pinned, Active, or Inactive — Archive always
    /// sorts newest-first via `sortedNewestFirst` and ignores this field).
    /// Cross-project, unlike `sortOrder` above, which is scoped per-project
    /// for the Projects tab. Nil means this session predates Sessions-tab
    /// drag-reorder and falls back to append/creation order. Values are only
    /// ever compared WITHIN one section's filtered subset (see
    /// `RecentsListView.orderedBySessionViewOrder`), so numbering assigned
    /// while a session lived in a different section never collides with
    /// another section's numbering.
    var sessionViewOrder: Int?

    /// This session's underlying agent conversation, if one has been
    /// reported — see `AgentResume`. Nil for a session that predates this
    /// field, one that never reported (pre-hook, or an untrusted Codex
    /// hook), or a Shell/Browser session with no agent conversation.
    var resume: AgentResume?

    /// Where this browser session sits on the canvas, as decided when it was
    /// created (`BrowserPlacement`). Nil for terminal sessions and for
    /// browser sessions saved before this field existed, which show split.
    var browserPresentation: BrowserPresentation?

    /// The dispatcher thread this session was opened from, so the sidebar
    /// nests it under that row (`ThreadOutline`). Set by the app when it
    /// opens a child, to `ThreadOutline.parentId(forChildOpenedBy:)`: a
    /// child's child points at the dispatcher, never at another child, so
    /// the outline is two levels deep by construction. Nil for every
    /// top-level session and every session saved before this field existed.
    var parentSessionId: UUID?

    /// True while this thread is open: set when its terminal or browser
    /// starts, cleared only when the USER closes it (Stop, Cmd+W, `exit`).
    /// App teardown (quit, update relaunch) never clears it, and a crash
    /// can't, so on the next launch every marked session reopens, resumed.
    /// Absent from older workspace files, which read as not open.
    var isOpen: Bool

    init(
        id: UUID = UUID(),
        name: String,
        templateId: UUID,
        projectId: UUID,
        sortOrder: Int? = nil,
        lastActiveAt: Date? = nil,
        lastOutputAt: Date? = nil,
        isNamePinned: Bool = false,
        ghostCharacter: GhostCharacter? = nil,
        isPinned: Bool = false,
        sessionViewOrder: Int? = nil,
        resume: AgentResume? = nil,
        browserPresentation: BrowserPresentation? = nil,
        parentSessionId: UUID? = nil,
        isOpen: Bool = false
    ) {
        self.id = id
        self.name = name
        self.templateId = templateId
        self.projectId = projectId
        self.sortOrder = sortOrder
        self.lastActiveAt = lastActiveAt
        self.lastOutputAt = lastOutputAt
        self.isNamePinned = isNamePinned
        self.ghostCharacter = ghostCharacter
        self.isPinned = isPinned
        self.sessionViewOrder = sessionViewOrder
        self.resume = resume
        self.browserPresentation = browserPresentation
        self.parentSessionId = parentSessionId
        self.isOpen = isOpen
    }

    // Custom decoder so existing workspace.json files (without sortOrder/lastActiveAt/
    // lastOutputAt/isNamePinned/ghostCharacter/isPinned/sessionViewOrder) load without error.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.templateId = try container.decode(UUID.self, forKey: .templateId)
        self.projectId = try container.decode(UUID.self, forKey: .projectId)
        self.sortOrder = try container.decodeIfPresent(Int.self, forKey: .sortOrder)
        self.lastActiveAt = try container.decodeIfPresent(Date.self, forKey: .lastActiveAt)
        // Absent on every workspace.json written before this field existed —
        // `displayTimestamp` below falls back to `lastActiveAt` per-session so
        // existing sessions keep their own distinct recency instead of all
        // collapsing to the same "just migrated" timestamp.
        self.lastOutputAt = try container.decodeIfPresent(Date.self, forKey: .lastOutputAt)
        self.isNamePinned = try container.decodeIfPresent(Bool.self, forKey: .isNamePinned) ?? false
        self.ghostCharacter = try container.decodeIfPresent(GhostCharacter.self, forKey: .ghostCharacter)
        self.isPinned = try container.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        self.sessionViewOrder = try container.decodeIfPresent(Int.self, forKey: .sessionViewOrder)
        self.resume = try container.decodeIfPresent(AgentResume.self, forKey: .resume)
        self.browserPresentation = try container.decodeIfPresent(BrowserPresentation.self, forKey: .browserPresentation)
        self.parentSessionId = try container.decodeIfPresent(UUID.self, forKey: .parentSessionId)
        self.isOpen = try container.decodeIfPresent(Bool.self, forKey: .isOpen) ?? false
    }

    /// The timestamp Sessions rows and the Archive sort should display and
    /// sort by: "last did something" (real output-activity signal), falling
    /// back to "last looked at" only for a session where `lastOutputAt` has
    /// never been written at all — i.e. one persisted before the field
    /// existed. (Creation and relaunch also stamp `lastOutputAt`, so a
    /// browser session — which never fires a real output signal — still
    /// gets a non-nil value from that stamp, not from this fallback.)
    /// Project bucketing does NOT use this — it reads `lastActiveAt` directly
    /// (see `WorkspaceStore.recordActivity`).
    var displayTimestamp: Date? {
        lastOutputAt ?? lastActiveAt
    }

    /// Stable ghost for this session — the assigned `ghostCharacter` if present,
    /// otherwise a byte-derived fallback so pre-existing sessions render
    /// sensibly without ever being re-rolled.
    ///
    /// This fallback should only ever be visible transiently, between decode
    /// and `WorkspaceStore`'s launch-time backfill (see
    /// `WorkspaceStore.backfillGhostCharactersAtLaunch()`), which assigns and
    /// persists a real `ghostCharacter` for every session that lacks one so
    /// the value is written once and stable forever after.
    var resolvedGhostCharacter: GhostCharacter {
        if let ghostCharacter { return ghostCharacter }
        return Self.deterministicFallbackGhost(for: id)
    }

    /// Deterministic fallback ghost derived from the UUID's raw bytes.
    ///
    /// Swift's `Hasher`/`UUID.hashValue` is randomly re-seeded every process
    /// launch — the SAME hardcoded UUID has been observed to hash to four
    /// different indices across four consecutive launches. Deriving from the
    /// UUID's own bytes instead (never `hashValue`) makes this stable across
    /// launches, processes, and machines.
    static func deterministicFallbackGhost(for id: UUID) -> GhostCharacter {
        let all = GhostCharacter.allCases
        var accumulator: UInt64 = 0
        withUnsafeBytes(of: id.uuid) { buffer in
            for byte in buffer {
                accumulator = accumulator &* 31 &+ UInt64(byte)
            }
        }
        let index = Int(accumulator % UInt64(all.count))
        return all[index]
    }
}

// MARK: - Runtime State

/// Live status of a running session. Not persisted.
enum SessionStatus: Equatable {
    /// Process is alive and running.
    case running
    /// Process exited naturally (process_alive was false when surface closed).
    case exited
    /// Command completed successfully (exit code 0).
    case completed
    /// Command failed with a non-zero exit code.
    case error(exitCode: Int16)
    /// Surface was closed while the process was still running (force-killed by user).
    case killed

    /// Whether the underlying process is still alive.
    var isAlive: Bool {
        switch self {
        case .running: return true
        case .exited, .completed, .error, .killed: return false
        }
    }
}

// MARK: - Indicator State

/// View-layer state combining lifecycle status + output activity + prompt state.
///
/// `SessionStatus` tracks *what happened* to the process. This enum tracks
/// *what the user should see* — it folds in output recency and shell prompt signals
/// so the ghost indicator can distinguish seven distinct visual states.
///
/// Conforms to `Comparable` so project headers can aggregate by priority.
/// States needing user attention (`needsAttention`, `waiting`) rank highest below `error`.
enum SessionIndicatorState: Comparable {
    case inactive       // exited/completed/killed — collapsed, outline ghost
    case idle           // at shell prompt, nothing to do
    case processing     // actively producing output
    case longRunning    // processing for 30+ min continuously
    case waiting        // silent, not at shell prompt (subprocess may be running)
    case needsAttention // agent blocked on user input (permission prompt, question)
    case error

    /// The priority for aggregation — higher value wins in project headers.
    private var priority: Int {
        switch self {
        case .inactive:       return 0
        case .idle:           return 1
        case .processing:     return 2
        case .longRunning:    return 3
        case .waiting:        return 4
        case .needsAttention: return 5
        case .error:          return 6
        }
    }

    static func < (lhs: SessionIndicatorState, rhs: SessionIndicatorState) -> Bool {
        lhs.priority < rhs.priority
    }
}

// MARK: - Lifecycle Bucket (Active / Inactive / Archive)

/// The three groups every session bucket into — shared by the Sessions tab
/// (`RecentsListView`) and each project's expanded session list
/// (`WorkspaceStore.computeSessionGroups`). One rule, one set of labels, in
/// both views.
enum SessionBucket: String, CaseIterable, Hashable {
    case active
    case inactive
    case archive
}

extension SessionBucket {
    /// The single Active/Inactive/Archive membership rule.
    ///
    /// Active means the session's terminal is open: a live surface exists
    /// and its process is running (`SessionStatus.isAlive`). This is
    /// deliberately `status.isAlive` (i.e. `status == .running`), NOT
    /// `SessionIndicatorState != .inactive` — indicator state reports
    /// `.error` as "not inactive" for a session whose surface has ALREADY
    /// closed (`SessionCoordinator.handleSurfaceClose` sets
    /// `.error`/`.exited`/`.completed` only AFTER removing the surface from
    /// `sessionTrees`), which would leave a closed, errored session stuck in
    /// Active forever. `status.isAlive` is true only while a live surface
    /// exists.
    ///
    /// - Inactive: not open, but `startedThisLaunch` — its terminal was open
    ///   at some point this launch (Stop, or the shell it fell back to
    ///   exited) and then closed.
    /// - Archive: not open, and never started this launch — restored from
    ///   `workspace.json`, untouched this run.
    static func membership(
        status: SessionStatus?,
        startedThisLaunch: Bool
    ) -> SessionBucket {
        if status?.isAlive == true { return .active }
        return startedThisLaunch ? .inactive : .archive
    }
}

extension AgentSession {
    /// Sorts sessions newest-first by `displayTimestamp`, nil last. Shared by
    /// the Sessions tab's Archive section (`RecentsListView`) and each
    /// project's expanded Archive bucket (`WorkspaceStore.computeSessionGroups`)
    /// — the one bucket that does NOT keep append/alphabetical order, per
    /// Sean's call that Archive should read reverse-chronological everywhere.
    /// `Array.sort` is not guaranteed stable, so ties (and nil-vs-nil) break
    /// on the original index to preserve incoming relative order.
    static func sortedNewestFirst(_ sessions: [AgentSession]) -> [AgentSession] {
        sessions
            .enumerated()
            .sorted { lhs, rhs in
                switch (lhs.element.displayTimestamp, rhs.element.displayTimestamp) {
                case let (l?, r?):
                    if l != r { return l > r }
                case (nil, .some):
                    return false
                case (.some, nil):
                    return true
                case (nil, nil):
                    break
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }
}

// MARK: - Session Pinning Availability

/// The one switch for session pinning (not project pinning). While `false`,
/// no surface offers pin/unpin and every partition and render path treats a
/// session as unpinned, so it shows in its normal project group or bucket.
/// The persisted `AgentSession.isPinned` field and its Codable remain, but
/// every Pin/Unpin control is gone, so flipping this alone would show old
/// pins with no way to change them; bringing session pinning back means
/// rebuilding those controls.
enum SessionPinning {
    static let isAvailable = false
}

extension AgentSession {
    /// The effective pin state every partition and render site reads instead
    /// of `isPinned`. `pinningAvailable` is injectable so tests can exercise
    /// the available path without mutating a global.
    func isPinnedForDisplay(pinningAvailable: Bool = SessionPinning.isAvailable) -> Bool {
        pinningAvailable && isPinned
    }
}

// MARK: - Sessions-Tab Section (Pinned / Active / Inactive / Archive)

/// The four groups the Sessions tab (`RecentsListView`) can display a session
/// in. Pinning is layered ON TOP of `SessionBucket.membership` as a separate
/// partition — it is never a second copy of the Active/Inactive/Archive rule.
/// A pinned session always resolves to `.pinned` regardless of what bucket it
/// would otherwise land in.
enum SessionSection: String, CaseIterable, Hashable {
    case pinned
    case active
    case inactive
    case archive
}

extension SessionSection {
    /// Pinning wins over bucket membership. See the type doc above — this is
    /// the ONLY place pin status and `SessionBucket` combine.
    static func section(isPinned: Bool, bucket: SessionBucket) -> SessionSection {
        if isPinned { return .pinned }
        switch bucket {
        case .active:   return .active
        case .inactive: return .inactive
        case .archive:  return .archive
        }
    }
}

// MARK: - Sessions-Tab Drag/Drop Resolution

/// The effect a drop should have, resolved purely from where a session came
/// from and where it landed — see `SessionSectionDrop.resolve`.
enum SessionDropAction: Equatable {
    /// Reposition within the section the session already belongs to.
    case reorder
    /// Add to (or keep in) Pinned at the drop position.
    case pin
    /// Remove from Pinned at the drop position. `relaunchIfClosed` is true
    /// when the session's terminal was NOT open — Active means the terminal
    /// is open, so unpinning onto Active must also relaunch a closed session.
    case unpin(relaunchIfClosed: Bool)
    /// Relaunch a closed (Inactive/Archive) session at the drop position in
    /// Active. Resume isn't built yet (BACKLOG item D) — this always does a
    /// fresh relaunch.
    case relaunch
    /// No-op. Covers dragging DOWN into Inactive/Archive (Stop does that
    /// job) and Archive as a drop target at all (it has no manual order).
    case reject
}

/// Pure resolution of a Sessions-tab drag/drop, per Sean's decision 3.
/// Takes no view/store state — only the dragged session's current section,
/// whether its terminal is currently open, and the section it was dropped
/// on. Every row of decision 3 has a corresponding test in
/// `RecentsListViewTests`.
enum SessionSectionDrop {
    static func resolve(
        draggedSection: SessionSection,
        draggedIsOpen: Bool,
        targetSection: SessionSection
    ) -> SessionDropAction {
        switch targetSection {
        case .archive:
            // Archive is newest-first with no manual order — never a drop target.
            return .reject
        case .pinned:
            // Dropping ANY session on Pinned pins it at the drop position,
            // whether it's already pinned (a same-section reorder) or not.
            return .pin
        case .active:
            if draggedSection == .pinned {
                return .unpin(relaunchIfClosed: !draggedIsOpen)
            }
            if draggedSection == .active {
                return .reorder
            }
            // Inactive or Archive, closed — Active means the terminal is open.
            return .relaunch
        case .inactive:
            // Reorder within Inactive is allowed; dragging DOWN into Inactive
            // from anywhere else is not — Stop does that job.
            return draggedSection == .inactive ? .reorder : .reject
        }
    }
}
