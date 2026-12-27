import AppKit
import Foundation
import SwiftUI
import GhosttiesCore

/// Central state manager for workspace projects, sessions, and templates.
///
/// Manages the global project list and session metadata shared across all windows.
/// Per-window state (like which project is selected) lives in the view layer.
/// Runtime session state (SurfaceView references) lives in SessionCoordinator.
@MainActor
final class WorkspaceStore: ObservableObject {
    /// Shared instance used by all windows. Created once on first access.
    ///
    /// When the marketing-capture fixture is active (`GHOSTTIES_CAPTURE_FIXTURE=1`
    /// launch environment variable — see `CaptureFixture`), this is seeded with an
    /// invented project/session cast instead of loading the real
    /// `workspace.json`, so an automated screenshot can never contain Sean's
    /// real project or session names. The DEBUG gate mirrors
    /// `CaptureFixture.makeStore()`'s own gate — the capture rig always
    /// builds the Debug configuration (see the `Ghostties` scheme's
    /// `TestAction`), and this branch leans on `WorkspaceStore`'s DEBUG-only
    /// test initializer, so it cannot exist in a Release build regardless.
    static let shared: WorkspaceStore = {
        let store: WorkspaceStore
        #if DEBUG
        store = CaptureFixture.isActive ? CaptureFixture.makeStore() : WorkspaceStore()
        #else
        store = WorkspaceStore()
        #endif
        ProjectIconStore.shared.follow(store.$projects)
        return store
    }()

    /// `sectionedProjects`/`sessionGroups(forProject:)` below are memoized —
    /// invalidating on every mutation via `didSet` (rather than scattering
    /// invalidation calls across each mutating method) means a future mutation
    /// site can never forget to bust the cache. But both computations are also
    /// functions of wall-clock time (grace period, 24h recency window) — a
    /// project can drift out of `.activeNow`/`.recent` with **no** `@Published`
    /// input changing at all, purely because time passed. `didSet` alone can't
    /// catch that, so each cache also carries a `cachedAt` timestamp and is
    /// treated as stale once `Self.cacheTTL` elapses, forcing a recompute on
    /// the next read even absent any mutation. This is NOT parity with the old
    /// always-recompute behavior — it's a bounded approximation: a bucket
    /// transition can lag by up to `cacheTTL` seconds after a mutation-free
    /// read. `didSet` still gives immediate invalidation for genuine data
    /// changes; the TTL only closes the "nothing mutated but time elapsed" gap.
    @Published private(set) var projects: [Project] = [] {
        didSet { invalidateSectionedProjectsCache() }
    }
    @Published private(set) var sessions: [AgentSession] = [] {
        didSet {
            sessionGroupsCache.removeAll()
            invalidateSectionedProjectsCache()
        }
    }
    @Published private(set) var templates: [AgentTemplate] = []

    /// DEFECT 5 fix (Composer UI 11 review round 2): whether the last
    /// `PresetLoader.loadPresetsResult()` call genuinely succeeded (as
    /// opposed to soft-failing and returning `[]`) — see
    /// `SessionComposerStore.prunePins`'s doc comment for why this, not a
    /// count comparison, is what pin pruning gates on. `true` in the
    /// test-only initializer (below) and before the real `private init()`
    /// ever runs a load — "no load attempted" reads as "nothing was lost",
    /// not as a failure.
    private(set) var presetsLoadSucceeded: Bool = true

    /// Global session status — shared across all windows so that a session
    /// running in Window A shows a green dot in Window B's sidebar too.
    /// Coordinators write via `updateSessionStatus`; views read directly.
    @Published private(set) var globalStatuses: [UUID: SessionStatus] = [:] {
        didSet { sessionGroupsCache.removeAll() }
    }

    /// Global indicator states — the view-layer state for each running session.
    /// Updated by SessionCoordinator's activity timer; consumed by MenuBarController
    /// to render the aggregate status dot in the menu bar.
    @Published private(set) var globalIndicatorStates: [UUID: SessionIndicatorState] = [:] {
        didSet {
            sessionGroupsCache.removeAll()
            invalidateSectionedProjectsCache()
        }
    }

    /// Current sidebar mode. Persisted across launches.
    /// `.overlay` and `.hoverRevealed` are transient — always saved as
    /// `.closed` (`SidebarMode.persisted`).
    /// Only `WorkspaceViewContainer.transitionTo(_:)` should mutate this
    /// (via `updateSidebarMode`) to keep the UI and store in sync.
    private(set) var sidebarMode: SidebarMode = .pinned {
        didSet { if oldValue != sidebarMode { persist() } }
    }

    /// Called by `WorkspaceViewContainer` after state transitions.
    func updateSidebarMode(_ mode: SidebarMode) {
        sidebarMode = mode
    }

    /// The last selected project ID, used to restore selection on launch.
    var lastSelectedProjectId: UUID? {
        didSet { if oldValue != lastSelectedProjectId { persist() } }
    }

    /// The thread last focused by the user (focus only, never output): the
    /// one a launch reopen selects again. Written through
    /// `SessionCoordinator.activeSessionId`.
    var lastFocusedSessionId: UUID? {
        didSet { if oldValue != lastFocusedSessionId { persist() } }
    }

    /// The Auto Layout `topAnchor + constant` for the unified toolbar row.
    /// Derived from the live close-button frame by `WorkspaceViewContainer.layout()`
    /// and published here so the SwiftUI sidebar's `+` button stays in sync.
    /// Initial value approximates the unified-toolbar traffic-light row; updated at the first layout pass — see WorkspaceLayout.titlebarRowTopAnchorConstant.
    @Published var toolbarRowTopAnchorConstant: CGFloat = 22

    /// True once the one-time pin-semantics migration has run. Set by
    /// `WorkspacePersistence.loadResult(from:)` (or its in-memory equivalent for brand-new
    /// installs). Read by `WorkspaceSidebarView` to gate the explanatory toast.
    @Published private(set) var hasShownPinMigrationNotice: Bool = false

    /// True once the user has dismissed the post-migration toast. The toast is
    /// visible when `hasShownPinMigrationNotice && !hasDismissedPinMigrationNotice`.
    @Published private(set) var hasDismissedPinMigrationNotice: Bool = false

    /// Mark the post-migration toast as dismissed and persist. No-op if already
    /// dismissed so repeat calls don't churn the persistence task.
    func dismissPinMigrationNotice() {
        guard !hasDismissedPinMigrationNotice else { return }
        hasDismissedPinMigrationNotice = true
        persist()
    }

    #if DEBUG
    /// Test-only clock override for exercising the sidebar caches' TTL expiry
    /// without real sleeps. `nil` in production (and by default in tests) —
    /// when set, both the TTL staleness check and the underlying bucketing
    /// computation's own `now()` read through this closure, so a test can
    /// advance fake time and deterministically observe a mutation-free
    /// recompute. See `_setTestClock(_:)`.
    private var testClock: (() -> Date)?

    /// Test hook — install a fake clock for TTL-expiry tests. Pass `nil` to
    /// restore the real clock.
    func _setTestClock(_ clock: (() -> Date)?) {
        testClock = clock
    }
    #endif

    /// Current time as seen by the sidebar caches — routes through
    /// `testClock` under DEBUG so tests can control TTL expiry without real
    /// sleeps; always `Date()` in release builds.
    private func currentTime() -> Date {
        #if DEBUG
        return testClock?() ?? Date()
        #else
        return Date()
        #endif
    }

    /// Test-only initializer. Bypasses disk persistence and preset loading so
    /// tests can exercise section computation, grace-period logic, and the
    /// freeze snapshot without touching the real shared instance.
    #if DEBUG
    init(
        testingProjects: [Project] = [],
        testingSessions: [AgentSession] = [],
        hasShownPinMigrationNotice: Bool = true,
        hasDismissedPinMigrationNotice: Bool = true
    ) {
        self.projects = testingProjects
        self.sessions = testingSessions
        self.sidebarMode = .pinned
        self.lastSelectedProjectId = nil
        self.templates = AgentTemplate.defaults
        self.hasShownPinMigrationNotice = hasShownPinMigrationNotice
        self.hasDismissedPinMigrationNotice = hasDismissedPinMigrationNotice
        self.persistenceDisabled = true
    }

    /// Test-only initializer for the persistence round trip: loads from, and
    /// persists to, an INJECTED `stateDirectory` (never the env-resolved real
    /// path), with persistence ENABLED, and skips the real init's preset/hook
    /// seeding, which writes under `~/`. Pair with
    /// `flushPersistenceForTesting()` to await the debounced write.
    init(testingStateDirectory: URL) {
        let load = WorkspacePersistence.loadResult(from: testingStateDirectory)
        let state = load.state
        self.unpreservedWorkspaceFile = load.unpreservedFile
        self.projects = state.projects
        self.sessions = state.sessions
        self.sidebarMode = state.sidebarMode
        self.lastSelectedProjectId = state.lastSelectedProjectId
        self.lastFocusedSessionId = state.lastFocusedSessionId
        self.hasShownPinMigrationNotice = state.hasShownPinMigrationNotice
        self.hasDismissedPinMigrationNotice = state.hasDismissedPinMigrationNotice
        self.templates = Self.mergedTemplates(presets: [], persisted: state.templates)
        self.stateDirectory = testingStateDirectory
        self.persistenceDisabled = false
    }

    /// Where `persist()` writes. `nil` (every init but the seam above) means
    /// the real, env-resolved `WorkspacePersistence.directory`.
    private var stateDirectory: URL?

    /// When `true`, `persist()` is a no-op. Set by the test-only init so that
    /// mutating helpers like `recordActivity` don't pollute the real
    /// `~/Library/Application Support/Ghostties/workspace.json`.
    private let persistenceDisabled: Bool
    #else
    private let persistenceDisabled: Bool = false
    private let stateDirectory: URL? = nil
    #endif

    /// Set when this launch could not read `workspace.json` or move it aside.
    /// `persist()` is then a no-op until the next launch, so the file survives.
    private(set) var unpreservedWorkspaceFile: URL?

    private init() {
        let load = WorkspacePersistence.loadResult(from: WorkspacePersistence.directory)
        let state = load.state
        self.unpreservedWorkspaceFile = load.unpreservedFile
        self.projects = state.projects
        self.sessions = state.sessions
        self.sidebarMode = state.sidebarMode
        self.lastSelectedProjectId = state.lastSelectedProjectId
        self.lastFocusedSessionId = state.lastFocusedSessionId
        self.hasShownPinMigrationNotice = state.hasShownPinMigrationNotice
        self.hasDismissedPinMigrationNotice = state.hasDismissedPinMigrationNotice
        #if DEBUG
        self.persistenceDisabled = false
        #endif

        // Pin migration is a layout-changing event but `frozenSnapshot` defaults
        // to nil, so there's nothing to release here — see Unit 4 for the
        // freeze/release contract.

        // Seed bundled presets to ~/.ghostties/presets/ on first launch.
        PresetLoader.seedIfNeeded()
        HookInstaller.seedIfNeeded()
        // Merge our hook into ~/.claude/settings.json, once ever (see
        // ClaudeHookRegistrar: a hook the user removes stays removed). Not from
        // a unit-test host or a capture run (both would write the developer's
        // real settings), and only once the script it points at exists.
        if !isRunningUnderXCTest, !CaptureFixture.isActive,
           FileManager.default.fileExists(atPath: HookInstaller.scriptPath) {
            ClaudeHookRegistrar.register(scriptPath: HookInstaller.scriptPath)
        }
        // Repair the Codex entries older versions wrote: they stop Codex
        // loading any hook at all. Rewrites ours only, never adds one.
        if !isRunningUnderXCTest, !CaptureFixture.isActive {
            CodexHookRegistrar.repair(scriptPath: HookInstaller.scriptPath)
        }

        // Load file-based presets from ~/.ghostties/presets/ and sanitize them.
        let presetsResult = PresetLoader.loadPresetsResult()
        self.presetsLoadSucceeded = presetsResult.loadSucceeded
        let presets = presetsResult.templates.map {
            WorkspacePersistence.sanitizeTemplate($0)
        }

        // Merge persisted custom templates with built-in defaults and presets.
        // Order: presets first, then built-in defaults, then custom templates.
        self.templates = Self.mergedTemplates(presets: presets, persisted: state.templates)

        // `sessions` is never pruned — every agent session ever spawned stays
        // in workspace.json forever, so this list grows unbounded over the
        // app's lifetime (a few KB now, but it's a slow leak). Prune exactly
        // once here, at the tail end of the real disk-load init, never on any
        // runtime mutation path: at launch nothing has a live runtime yet, so
        // pruning can never delete an in-flight session, whereas pruning
        // during normal operation risks deleting a session that's actually
        // running. This MUST be a method call (not inlined statements) — see
        // `pruneStaleSessionsAtLaunch()` for why.
        pruneStaleSessionsAtLaunch()

        // One-time launch backfill for sessions that predate the per-session
        // ghost system — see `backfillGhostCharactersAtLaunch()`. Runs after
        // pruning so it never assigns (and persists) a ghost for a session
        // that's about to be dropped.
        backfillGhostCharactersAtLaunch()
    }

    /// Order: presets first, then built-in defaults, then persisted custom
    /// templates. Shared by the real init and the test seam.
    static func mergedTemplates(presets: [AgentTemplate], persisted: [AgentTemplate]) -> [AgentTemplate] {
        presets + AgentTemplate.defaults + persisted.filter { !$0.isDefault }
    }

    // MARK: - Load Failure

    /// Tells the user, once at launch, that this session won't be saved.
    /// Tests inject both closures: the real ones block and quit the app.
    func presentLoadFailureAlertIfNeeded(
        runAlert: @MainActor (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() },
        terminate: @MainActor () -> Void = { NSApp.terminate(nil) }
    ) {
        guard let file = unpreservedWorkspaceFile else { return }
        let alert = NSAlert()
        alert.messageText = "Ghostties can't read your saved threads"
        alert.informativeText = """
            Your saved projects and threads have not been changed. Nothing you do now will be saved, so they stay that way.

            Fix access to this file, then reopen Ghostties:
            \(file.path)
            """
        alert.addButton(withTitle: "Quit Ghostties")
        alert.addButton(withTitle: "Continue Without Saving")
        alert.alertStyle = .warning
        if runAlert(alert) == .alertFirstButtonReturn {
            terminate()
        }
    }

    // MARK: - Session Pruning

    /// Retention window for `pruneStaleSessionsAtLaunch()` — a session younger
    /// than this (by `lastActiveAt`) is always kept, regardless of how many
    /// other sessions its project has.
    static let sessionRetentionWindow: TimeInterval = 30 * 24 * 60 * 60

    /// Per-project floor for `pruneStaleSessionsAtLaunch()` — the most-recent
    /// N sessions in a project are always kept, regardless of age. Together
    /// with `sessionRetentionWindow` this gives a keep-if-**either** rule: a
    /// session survives if it's recent enough OR it's one of its project's
    /// top-N most-recently-active sessions. Only a session that fails BOTH
    /// checks (stale *and* outside its project's recency floor) gets dropped.
    /// This guarantees pruning can never touch a project's most useful recent
    /// history even if that project has been dormant for months.
    static let maxRetainedSessionsPerProject = 15

    /// One-time launch prune for `sessions`. Called as the LAST statement of
    /// the real (disk-load) `init()` — deliberately a plain method call
    /// rather than inline statements in `init()`'s body. By the time `init()`
    /// can call a method on `self`, the instance is fully initialized, so
    /// this method's `self.sessions = ...` assignment goes through normal
    /// "phase 2" semantics (the `didSet` on `sessions` fires exactly like it
    /// does everywhere else in this class, and `persist()`'s capture list
    /// picks up the pruned array). Doing this inline in `init()` instead would
    /// leave it ambiguous whether `didSet` fires reliably given `sessions`
    /// already has a declaration-site default.
    ///
    /// Policy (see `sessionRetentionWindow` / `maxRetainedSessionsPerProject`
    /// above): a session is kept if EITHER (1) its `lastActiveAt` is within
    /// the retention window (a `nil` `lastActiveAt` fails this condition —
    /// treated as "never active"), OR (2) it ranks among its own project's
    /// most-recent `maxRetainedSessionsPerProject` sessions by `lastActiveAt`
    /// descending (nil ranks last). A session is pruned only when both fail.
    /// `globalIndicatorStates` and `activeSinceTimestamps` are both ephemeral,
    /// runtime-only, and empty at launch, so there's nothing to clean up in
    /// them here.
    internal func pruneStaleSessionsAtLaunch() {
        // Group session indices by project so the recency ranking (condition 2)
        // is computed independently per project — one project's dormant
        // history must not push another project's sessions out of their own
        // top-N.
        var indicesByProject: [UUID: [Int]] = [:]
        for (index, session) in sessions.enumerated() {
            indicesByProject[session.projectId, default: []].append(index)
        }

        let now = currentTime()

        // Indices that survive on the strength of the per-project recency
        // floor alone (condition 2), independent of age.
        var keptByRecencyCap: Set<Int> = []
        for (_, indices) in indicesByProject {
            // Decorate-sort-undecorate: rank by lastActiveAt descending, nil
            // last, ties broken by original array position (index) so the
            // ordering is fully deterministic without relying on a stable sort.
            let ranked = indices.sorted { lhsIndex, rhsIndex in
                let lhs = sessions[lhsIndex].lastActiveAt
                let rhs = sessions[rhsIndex].lastActiveAt
                switch (lhs, rhs) {
                case let (lhs?, rhs?):
                    if lhs == rhs { return lhsIndex < rhsIndex }
                    return lhs > rhs
                case (_?, nil): return true
                case (nil, _?): return false
                case (nil, nil): return lhsIndex < rhsIndex
                }
            }
            for index in ranked.prefix(Self.maxRetainedSessionsPerProject) {
                keptByRecencyCap.insert(index)
            }
        }

        // Final keep decision per session, preserving the original overall
        // order of `sessions` — the grouping/ranking above only decides
        // membership, not the array's final order.
        let kept = sessions.enumerated().filter { index, session in
            let withinRetentionWindow: Bool = {
                guard let lastActiveAt = session.lastActiveAt else { return false }
                return now.timeIntervalSince(lastActiveAt) <= Self.sessionRetentionWindow
            }()
            return withinRetentionWindow || keptByRecencyCap.contains(index)
        }.map(\.element)

        // Nothing to prune — skip the assignment and disk write entirely so
        // a launch with no stale sessions doesn't churn workspace.json.
        guard kept.count < sessions.count else { return }

        // Safety net: this is a silent, automatic, irreversible deletion that
        // runs on the first post-update launch. Back up the pre-prune
        // workspace.json to a sibling `.pre-prune.bak` file BEFORE committing
        // the in-memory removal, so a user can recover manually if the
        // policy ever proves wrong. No-op when there's nothing on disk yet
        // (fresh install, or the test-only in-memory init path).
        WorkspacePersistence.backUpBeforePrune(prunedCount: sessions.count - kept.count)

        self.sessions = kept
        persist()
    }

    // MARK: - Ghost Backfill

    /// One-time launch backfill: assign and PERSIST a `ghostCharacter` for
    /// every session that predates the per-session ghost system
    /// (`ghostCharacter == nil`). Without this, `resolvedGhostCharacter`'s
    /// fallback would be the only ghost these sessions ever get — recomputed
    /// (and, before the byte-derived fallback, effectively re-rolled) on
    /// every launch forever — and `allAssignedGhosts()`'s uniqueness pool
    /// would be built against fallback values that were never actually
    /// reserved. Called as the LAST statement of the real (disk-load)
    /// `init()`, same contract as `pruneStaleSessionsAtLaunch()` (see that
    /// method's doc comment for why this must be a method call, not inlined).
    internal func backfillGhostCharactersAtLaunch() {
        guard sessions.contains(where: { $0.ghostCharacter == nil }) else { return }

        var assigned = allAssignedGhosts()
        var updated = sessions
        for index in updated.indices where updated[index].ghostCharacter == nil {
            let ghost = GhostCharacter.randomUnused(excluding: assigned)
            updated[index].ghostCharacter = ghost
            assigned.append(ghost)
        }

        self.sessions = updated
        persist()
    }

    // MARK: - Smart Sections

    /// Grace period (seconds) during which a project remains in `.activeNow`
    /// after its last active session quiets. Prevents the list from thrashing
    /// on bursty agent output or mid-thought pauses.
    nonisolated static let activeGracePeriod: TimeInterval = 120

    /// Per-project timestamp: the last moment *any* session in this project was
    /// in an active indicator state (`.processing`, `.waiting`, `.longRunning`,
    /// `.needsAttention`). Drives the grace-period tail of `.activeNow`.
    ///
    /// Ephemeral — not persisted. Populated by `updateProjectActivityFromIndicatorStates()`.
    private var activeSinceTimestamps: [UUID: Date] = [:] {
        didSet { invalidateSectionedProjectsCache() }
    }

    /// When non-nil, `sectionedProjects` returns this snapshot verbatim instead
    /// of recomputing. Views freeze/release to prevent the list from reordering
    /// while the user is working in the sidebar.
    private var frozenSnapshot: SectionedProjects?

    /// TTL for both sidebar caches (`sectionedProjectsCache` and
    /// `sessionGroupsCache`), layered on top of the `didSet` invalidation
    /// above. Both memoized computations read wall-clock time internally
    /// (grace period, 24h recency window), so a cache entry can go stale
    /// purely because time elapsed — no `@Published` input changed, so
    /// `didSet` never fires. 2s is short enough that a stale bucket
    /// assignment is imperceptible to a user, but long enough to still
    /// collapse the bursts of rapid redraws this cache targets (which land
    /// within tens/hundreds of ms of each other) into a single shared
    /// computation, preserving the perf win the cache exists for.
    private static let cacheTTL: TimeInterval = 2

    /// Memoized `sectionedProjects` result, used whenever there's no active
    /// freeze. `computeSectionedProjects` is O(projects + sessions) and was
    /// previously re-run on every read (every `objectWillChange` fire cascades
    /// into a `WorkspaceSidebarView.body` re-evaluation, which reads this
    /// property). A single cache slot (not keyed per-project) is sufficient —
    /// unlike `sessionGroups`, this computation already iterates every project
    /// in one pass, so there's no per-item granularity to preserve. Invalidated
    /// at every mutation site below that can change section membership or
    /// intra-section order (`projects`, `sessions`, `globalIndicatorStates`,
    /// or `activeSinceTimestamps`), and additionally treated as stale once
    /// `cacheTTL` elapses since `sectionedProjectsCachedAt` (see the TTL note
    /// on `cacheTTL` above).
    private var sectionedProjectsCache: SectionedProjects?

    /// Wall-clock time `sectionedProjectsCache` was last populated. `nil`
    /// whenever the cache itself is `nil`.
    private var sectionedProjectsCachedAt: Date?

    private func invalidateSectionedProjectsCache() {
        sectionedProjectsCache = nil
        sectionedProjectsCachedAt = nil
    }

    /// Four-section sidebar layout: `.pinned`, `.activeNow`, `.recent`, `.all`.
    /// Empty sections are dropped. While a freeze snapshot is held, returns the
    /// snapshot verbatim (mutations update internal state but not layout).
    var sectionedProjects: SectionedProjects {
        if let frozen = frozenSnapshot { return frozen }
        let now = currentTime()
        if let cached = sectionedProjectsCache,
           let cachedAt = sectionedProjectsCachedAt,
           now.timeIntervalSince(cachedAt) < Self.cacheTTL {
            return cached
        }
        let computed = Self.computeSectionedProjects(
            projects: projects,
            sessions: sessions,
            indicatorStates: globalIndicatorStates,
            activeSinceTimestamps: activeSinceTimestamps,
            gracePeriod: Self.activeGracePeriod,
            now: { now }
        )
        sectionedProjectsCache = computed
        sectionedProjectsCachedAt = now
        return computed
    }

    /// Flat list of projects in the visual (sectioned) order users see in the
    /// sidebar — `.pinned` → `.activeNow` → `.recent` → `.all`. Use this for
    /// keyboard-nav adjacency and any other "what comes next/previous on screen"
    /// computations.
    var flatProjectsInVisualOrder: [Project] {
        sectionedProjects.flatMap { $0.1 }
    }

    /// The projects in the order the sidebar's project list shows them: one
    /// view's `ProjectListOrder` (pinned, then by name, the same order
    /// `SidebarProjectGroup.make` renders), else the tabs layout's sections.
    /// Next/Previous Project steps this.
    func projectsInDisplayOrder(layout: SidebarProjectsLayout = SidebarDialTuning.projectsLayout()) -> [Project] {
        layout == .oneView ? ProjectListOrder.pinnedFirst(projects) : flatProjectsInVisualOrder
    }

    /// Deterministic signature of the current section layout — an ordered list
    /// of project IDs. Views can attach `.animation(.default, value:)` to this
    /// so SwiftUI animates only when the actual ordering changes, not on every
    /// `@Published` mutation.
    var sectionSignature: [UUID] {
        flatProjectsInVisualOrder.map(\.id)
    }

    /// Memoized `sessionGroups(forProject:)` results, keyed by project id,
    /// each paired with the wall-clock time it was computed at. `computeSessionGroups`
    /// no longer buckets by wall-clock recency (Active/Inactive/Archive is a
    /// pure function of session status + launch membership), but the TTL is
    /// kept as a belt-and-suspenders bound in case a future input becomes
    /// time-dependent again. `ProjectDisclosureRow.body` previously called
    /// this on every evaluation for every expanded project — an uncached
    /// O(sessions) filter+sort each time. Cleared wholesale (all projects,
    /// not just one) by the `sessions` / `globalStatuses` `didSet` observers,
    /// since both are the only inputs `computeSessionGroups` reads (plus
    /// `startedThisLaunch`, passed in fresh on every call).
    private var sessionGroupsCache: [UUID: (result: [(SessionBucket, [AgentSession])], cachedAt: Date)] = [:]

    /// Session grouping for an expanded project. Returns `(bucket, sessions)`
    /// pairs for the non-empty buckets, in order `.active` → `.inactive` →
    /// `.archive`. Sessions are alphabetical within Active/Inactive; Archive
    /// sorts newest-first. See `computeSessionGroups` for the rule.
    func sessionGroups(forProject projectId: UUID, startedThisLaunch: Set<UUID> = []) -> [(SessionBucket, [AgentSession])] {
        let now = currentTime()
        if let cached = sessionGroupsCache[projectId],
           now.timeIntervalSince(cached.cachedAt) < Self.cacheTTL {
            return cached.result
        }
        let computed = Self.computeSessionGroups(
            projectId: projectId,
            sessions: sessions,
            statuses: globalStatuses,
            startedThisLaunch: startedThisLaunch
        )
        sessionGroupsCache[projectId] = (computed, now)
        return computed
    }

    /// All sessions with a live surface (visible in the sidebar, regardless of
    /// running/completed/exited/killed status), flattened in the same visual
    /// order as `projectsInDisplayOrder(layout:)` + `sessionGroups(forProject:)`.
    /// Powers Cmd+Shift+[/] session cycling — see
    /// `SessionCoordinator.focusAdjacentLiveSession(offset:in:)`.
    func sessionsInVisualOrder(
        coordinator: SessionCoordinator,
        layout: SidebarProjectsLayout = SidebarDialTuning.projectsLayout()
    ) -> [AgentSession] {
        let rows = projectsInDisplayOrder(layout: layout).flatMap { project in
            sessionGroups(forProject: project.id, startedThisLaunch: coordinator.sessionIdsStartedThisLaunch).flatMap { $0.1 }
        }.filter { coordinator.hasLiveSurface(id: $0.id) }
        // A paired browser is its terminal's stop, never one of its own.
        return PairedBrowserRows.visible(rows, pairedBrowsers: coordinator.pairedBrowserByTerminal)
    }

    /// Pinned + Active sessions, in the same order `RecentsListView` renders
    /// them (Pinned above Active) — the source for the collapsed rail's
    /// per-session order (Cmd+1-9). Deliberately NOT
    /// filtered by `hasLiveSurface` like `sessionsInVisualOrder(coordinator:)`
    /// above — that filter exists for Cmd+Shift+[/] cycling, not for "what
    /// should render": a pinned session with a closed terminal (or, in
    /// capture-fixture mode, any canned session that was never actually
    /// opened) still has a row in the full sidebar and must still have one
    /// in the rail.
    /// In one view (`SidebarProjectsLayout.oneView`) Active is listed
    /// project by project, as the list and rail group it.
    func railSessions(
        layout: SidebarProjectsLayout = SidebarDialTuning.projectsLayout(),
        pinningAvailable: Bool = SessionPinning.isAvailable,
        pairedBrowsers: [UUID: UUID] = [:]
    ) -> [AgentSession] {
        let sessions = PairedBrowserRows.visible(sessions, pairedBrowsers: pairedBrowsers)
        let active = RecentsListView.activeSessions(from: sessions, statuses: globalStatuses, pinningAvailable: pinningAvailable)
        let ordered = layout == .oneView
            ? SidebarProjectGroup.make(active: active, projects: projects).flatMap(\.sessions)
            : active
        return RecentsListView.pinnedSessions(from: sessions, pinningAvailable: pinningAvailable) + ordered
    }

    #if DEBUG
    /// Test hook — seed the grace-period tracker directly. Production code must
    /// use `updateProjectActivityFromIndicatorStates()` instead.
    func _setActiveSinceTimestamp(projectId: UUID, date: Date?) {
        if let date {
            activeSinceTimestamps[projectId] = date
        } else {
            activeSinceTimestamps.removeValue(forKey: projectId)
        }
    }

    /// Test hook — read the raw tracker value for a project.
    func _activeSinceTimestamp(for projectId: UUID) -> Date? {
        activeSinceTimestamps[projectId]
    }
    #endif

    /// Record activity for a session and its parent project — the unified
    /// write-through called by `SessionCoordinator` from output, focus, and
    /// session-creation triggers.
    ///
    /// Updates:
    ///   - `session.lastActiveAt = now()` — read by `AgentSession.displayTimestamp`
    ///     as a fallback for sessions written before `lastOutputAt` existed;
    ///     Active/Inactive/Archive bucketing does NOT use it (see
    ///     `SessionBucket.membership(status:startedThisLaunch:)`)
    ///   - `project.lastActiveAt = now()` (drives the project-level `.recent`
    ///     section — a different rule, see `computeSectionedProjects`)
    ///   - `activeSinceTimestamps[projectId] = now()` **only if** the session's
    ///     current indicator state is one of the active states. Idle activity
    ///     (focus, output while at prompt) is a recency signal — it must update
    ///     `lastActiveAt` but must NOT extend the `.activeNow` grace window.
    ///
    /// 5s granularity guard: `lastActiveAt` only advances when `now()` is at
    /// least 5s past the currently stored value (also enforces the old
    /// monotonic guard — it never rolls backward). If neither the session nor
    /// project timestamp needs to move, the function returns without touching
    /// any `@Published` property or calling `persist()`. The `activeSinceTimestamps`
    /// grace-tracker refresh below rides this same guard — harmless given its
    /// much wider 120s window. `lastOutputAt` (when `isOutput` is true) rides
    /// the same 5s granularity guard, on its own comparison against its own
    /// last-stored value.
    ///
    /// Silent no-op when the session or project id is stale (e.g. a Combine
    /// sink fires after the session was removed) — no crash, no write.
    ///
    /// Does NOT call `releaseSnapshot()`. Writes happen even while a freeze is
    /// held — the freeze is about layout, not data. On `releaseSnapshot()`, the
    /// next `sectionedProjects` read reflects all accumulated mutations. This
    /// is the core anti-jump rule: activity feeds the tracker but does not
    /// trigger an immediate reorder while the user is working in the sidebar.
    ///
    /// Persists through the existing 100ms debounced `persist()`. Bursty output
    /// coalesces into a single disk write.
    ///
    /// - Parameter isOutput: When true, also advances `session.lastOutputAt`
    ///   — the timestamp Sessions rows and the Archive sort read. Two kinds
    ///   of call site pass `true`: the real output sink
    ///   (`SessionCoordinator.subscribeToOutput`, the only place that fires
    ///   on an actual output-activity signal) and the two session-creation
    ///   sites (`createSession`/`createBrowserSession`), which pass `true` to
    ///   clear a stale persisted `lastOutputAt` on a fresh or relaunched
    ///   session rather than to report new output. Focus and selection call
    ///   sites (`focusSession`) must leave this `false` so browsing never
    ///   advances it. See `reference_lastactiveat-written-on-focus.md`.
    func recordActivity(
        sessionId: UUID,
        projectId: UUID,
        isOutput: Bool = false,
        now: () -> Date = Date.init
    ) {
        guard let sessionIdx = sessions.firstIndex(where: { $0.id == sessionId }),
              let projectIdx = projects.firstIndex(where: { $0.id == projectId })
        else { return }

        let timestamp = now()

        // 5s granularity guard — writing lastActiveAt unconditionally fires
        // objectWillChange on every call, and this is called on every throttled
        // output signal. "Recents" ordering doesn't need finer resolution than
        // this, so only advance (and persist) when the timestamp is a
        // meaningful step forward. Also preserves the old monotonic guard
        // (never rolls lastActiveAt backward).
        let sessionNeedsUpdate = sessions[sessionIdx].lastActiveAt.map { timestamp.timeIntervalSince($0) >= 5 } ?? true
        let projectNeedsUpdate = projects[projectIdx].lastActiveAt.map { timestamp.timeIntervalSince($0) >= 5 } ?? true
        let outputNeedsUpdate = isOutput
            && (sessions[sessionIdx].lastOutputAt.map { timestamp.timeIntervalSince($0) >= 5 } ?? true)
        guard sessionNeedsUpdate || projectNeedsUpdate || outputNeedsUpdate else { return }

        if sessionNeedsUpdate {
            sessions[sessionIdx].lastActiveAt = timestamp
        }
        if projectNeedsUpdate {
            projects[projectIdx].lastActiveAt = timestamp
        }
        if outputNeedsUpdate {
            sessions[sessionIdx].lastOutputAt = timestamp
        }

        // Only refresh the grace tracker if this session is currently in an
        // active indicator state. Idle activity (focus, prompt-time output) is
        // a recency signal, not an active-state signal.
        if Self.isActiveIndicatorState(globalIndicatorStates[sessionId]) {
            activeSinceTimestamps[projectId] = timestamp
        }

        persist()
    }

    /// Refresh the per-project "active since" tracker from the current indicator
    /// state map. Call on indicator pushes or activity-timer ticks. Orphaned
    /// entries (project ids that no longer exist) are cleaned up here.
    ///
    /// Unit 2 exposes this method; Unit 5 wires it to the real triggers.
    func updateProjectActivityFromIndicatorStates(now: () -> Date = Date.init) {
        let validProjectIds = Set(projects.map(\.id))
        // Drop orphaned entries — their project was removed.
        activeSinceTimestamps = activeSinceTimestamps.filter { validProjectIds.contains($0.key) }

        // For every project that currently has any active session, stamp "now".
        let timestamp = now()
        for project in projects {
            let hasActiveSession = sessions.contains { session in
                session.projectId == project.id
                    && Self.isActiveIndicatorState(globalIndicatorStates[session.id])
            }
            if hasActiveSession {
                activeSinceTimestamps[project.id] = timestamp
            }
        }
    }

    /// Capture the current section layout into the freeze snapshot. Subsequent
    /// reads of `sectionedProjects` return the snapshot until `releaseSnapshot()`
    /// is called. No-op if already frozen (nested freezes don't clobber).
    func freezeSnapshot() {
        guard frozenSnapshot == nil else { return }
        frozenSnapshot = Self.computeSectionedProjects(
            projects: projects,
            sessions: sessions,
            indicatorStates: globalIndicatorStates,
            activeSinceTimestamps: activeSinceTimestamps,
            gracePeriod: Self.activeGracePeriod
        )
    }

    /// Release any held freeze snapshot. Next `sectionedProjects` read recomputes.
    /// No-op if nothing is frozen.
    func releaseSnapshot() {
        frozenSnapshot = nil
    }

    // MARK: - Computed (Sessions)

    /// Sessions for a specific project, ordered by sortOrder (then name for ties/nils).
    ///
    /// Sessions with an explicit `sortOrder` come first (ascending), followed by
    /// sessions without one (alphabetical). This preserves backward compatibility —
    /// old sessions that predate drag-and-drop sort alphabetically until reordered.
    func sessions(for projectId: UUID) -> [AgentSession] {
        sessions.filter { $0.projectId == projectId }
            .sorted { a, b in
                switch (a.sortOrder, b.sortOrder) {
                case let (lhs?, rhs?): return lhs < rhs
                case (_?, nil): return true
                case (nil, _?): return false
                case (nil, nil):
                    return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
                }
            }
    }

    // MARK: - Ghost Assignment

    /// Every ghost currently assigned to a project OR a persisted session,
    /// as a multiset (see `GhostCharacter.randomUnused(excluding:)`).
    ///
    /// Unified across BOTH pools — project ghosts and session ghosts must
    /// share one exclusion set, otherwise a session can be assigned the same
    /// ghost as its own parent project and render identically right beneath
    /// it in the Projects tab (Sessions-tab rows and Projects-tab rows both
    /// resolve a session's ghost through `session.resolvedGhostCharacter`, so
    /// the same identity has to read the same everywhere).
    ///
    /// Only counts PERSISTED `ghostCharacter` values — never
    /// `resolvedGhostCharacter`'s fallback, which is a transient render-time
    /// value, not a real reservation.
    private func allAssignedGhosts() -> [GhostCharacter] {
        projects.compactMap(\.ghostCharacter) + sessions.compactMap(\.ghostCharacter)
    }

    // MARK: - Project Actions

    func addProject(at url: URL, pinned: Bool = false) {
        let path = url.standardizedFileURL.path
        // Don't add duplicates (same path).
        if let index = projects.firstIndex(where: { $0.rootPath == path }) {
            // Only re-pin on an explicit pinned add, and only when it actually
            // changes something. Never unpin an existing pinned project just
            // because it was silently auto-registered again.
            guard pinned, !projects[index].isPinned else { return }
            projects[index].isPinned = true
            // Re-pinning is a structural change — release any held freeze snapshot
            // so the sidebar re-buckets immediately.
            releaseSnapshot()
            persist()
            return
        }

        let project = Project(
            name: url.lastPathComponent,
            rootPath: path,
            isPinned: pinned,
            ghostCharacter: GhostCharacter.randomUnused(excluding: allAssignedGhosts())
        )
        projects.append(project)
        // Adding a project is a fresh layout commit point — drop the freeze snapshot
        // so the new project shows up in its correct section immediately.
        releaseSnapshot()
        persist()
    }

    func removeProject(id: UUID) {
        // Notify coordinators so they can close running sessions before we delete records.
        NotificationCenter.default.post(
            name: .workspaceProjectWillBeRemoved,
            object: nil,
            userInfo: ["projectId": id]
        )

        // Remove sessions belonging to this project, then the project itself.
        sessions.removeAll { $0.projectId == id }
        projects.removeAll { $0.id == id }
        if lastSelectedProjectId == id { lastSelectedProjectId = nil }
        ProjectIconStore.shared.forget(projectId: id)
        // Project removal is a structural change — release any held freeze snapshot
        // so the deleted project disappears immediately and remaining projects re-bucket.
        releaseSnapshot()
        persist()
    }

    /// Reposition a project so it sits immediately BEFORE `beforeId` — or
    /// last, if `beforeId` is nil or not found — within its own pin group.
    /// `projects` order is the pinned block's order in the one-view list
    /// and the rail (`ProjectListOrder`; the rest sort by name there), and
    /// it is persisted as-is, so this is the whole reorder. A move never crosses the
    /// pinned/unpinned boundary: a target in the other group lands the
    /// project at its own group's near edge (a pinned project at the end of
    /// Pinned, an unpinned one at the top of the rest). Only the moved
    /// group's slots in `projects` are rewritten, so the other group keeps
    /// its places and an unpin still returns a project to its own spot.
    /// `beforeId` is resolved after the moved project is removed, the same
    /// rule as `moveSessionInSessionsView`. The tabs layout's Projects list
    /// sorts alphabetically within its sections and is unaffected.
    func moveProject(id: UUID, before beforeId: UUID?) {
        guard id != beforeId, let moved = projects.first(where: { $0.id == id }) else { return }
        let slots = projects.indices.filter { projects[$0].isPinned == moved.isPinned }
        var group = slots.map { projects[$0] }.filter { $0.id != id }
        let to: Int
        if let target = beforeId, let index = group.firstIndex(where: { $0.id == target }) {
            to = index
        } else if !moved.isPinned, let target = beforeId, projects.contains(where: { $0.id == target && $0.isPinned }) {
            to = 0
        } else {
            to = group.count
        }
        group.insert(moved, at: to)
        var reordered = projects
        for (slot, project) in zip(slots, group) { reordered[slot] = project }
        guard reordered.map(\.id) != projects.map(\.id) else { return }
        projects = reordered
        persist()
    }

    func togglePin(id: UUID) {
        guard let index = projects.firstIndex(where: { $0.id == id }) else { return }
        projects[index].isPinned.toggle()
        persist()
    }

    // MARK: - Session Actions

    @discardableResult
    /// `parentSessionId`: the dispatcher a thread opened from
    /// (`ThreadOutline.parentId(forChildOpenedBy:)`); nil for every other session.
    func addSession(name: String, templateId: UUID, projectId: UUID, parentSessionId: UUID? = nil) -> AgentSession {
        let maxOrder = sessions.filter { $0.projectId == projectId }
            .compactMap(\.sortOrder).max() ?? -1
        let session = AgentSession(
            name: name,
            templateId: templateId,
            projectId: projectId,
            sortOrder: maxOrder + 1,
            ghostCharacter: GhostCharacter.randomUnused(excluding: allAssignedGhosts()),
            parentSessionId: parentSessionId
        )
        sessions.append(session)
        // Session creation is a user action and a fresh layout commit point —
        // release any held freeze snapshot so the parent project re-buckets
        // immediately on the next sidebar read.
        releaseSnapshot()
        persist()
        return session
    }

    func removeSession(id: UUID) {
        sessions.removeAll { $0.id == id }
        persist()
    }

    /// Persist a session's resume record (agent CLI's own session id,
    /// transcript path, cwd, launcher) — read by `ResumePlan.command(for:)`
    /// at relaunch time. Called from `ClaudeStateStore.refresh()` on every
    /// hook event; replaces the stored record whenever anything about it
    /// changed, which is how a Claude `/clear`/`/new` (a new `session_id`)
    /// naturally supersedes the old one. Survives `Stop` and
    /// `ClaudeStateStore.removeState(for:)` — those only delete the hook
    /// status files under `~/.ghostties/state/`, never this field.
    func updateResume(id: UUID, resume: AgentResume) {
        guard let index = sessions.firstIndex(where: { $0.id == id }),
              sessions[index].resume != resume else { return }
        sessions[index].resume = resume
        persist()
    }

    /// Records where a browser session sits on the canvas, so selecting or
    /// relaunching its row shows it the same way.
    func setBrowserPresentation(id: UUID, presentation: BrowserPresentation) {
        guard let index = sessions.firstIndex(where: { $0.id == id }),
              sessions[index].browserPresentation != presentation else { return }
        sessions[index].browserPresentation = presentation
        persist()
    }

    /// Rename a session in place. A manual rename pins the name — see
    /// `isNamePinned` on `AgentSession` — so subsequent agent title updates
    /// (`syncSessionNameFromTitle`) stop overwriting it until the pin is
    /// cleared via `resetNamePin(id:)`.
    func renameSession(id: UUID, name: String) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[index].name = name
        sessions[index].isNamePinned = true
        persist()
    }

    /// Clear a session's name pin so agent title updates resume syncing
    /// automatically. Reachable from the sidebar context menu's "Sync name
    /// automatically" item on a pinned session.
    func resetNamePin(id: UUID) {
        guard let index = sessions.firstIndex(where: { $0.id == id }),
              sessions[index].isNamePinned else { return }
        sessions[index].isNamePinned = false
        persist()
    }

    /// Sync a session's sidebar name from its terminal title (Claude Code →
    /// sidebar, one direction only). Called by `SessionCoordinator` on a
    /// throttled cadence — see the throttle there for the perf guard against
    /// the title-change storm documented in
    /// `project_perf-activity-invalidation-storm.md`.
    ///
    /// No-ops (no write, no `objectWillChange` fire) when:
    ///   - the session is pinned (`isNamePinned`)
    ///   - the sanitized title is `nil` (unusable, or identical to the current name)
    func syncSessionNameFromTitle(id: UUID, title: String, projectDirectoryName: String? = nil) {
        guard let index = sessions.firstIndex(where: { $0.id == id }),
              !sessions[index].isNamePinned else { return }
        guard let sanitized = SessionTitleSanitizer.sanitize(
            title: title,
            currentName: sessions[index].name,
            projectDirectoryName: projectDirectoryName
        ) else { return }
        sessions[index].name = sanitized
        persist()
    }

    /// Move a session to the project its terminal is working in — the
    /// project-level twin of `syncSessionNameFromTitle`. Called by
    /// `SessionCoordinator.subscribeProjectSync` whenever the session's root
    /// surface reports a new working directory (OSC 7, via
    /// `Ghostty.App.pwdChanged` → `SurfaceView.pwd`).
    ///
    /// The target is the project whose root contains `workingDirectory`,
    /// deepest root winning (see `projectId(containing:in:)`). There is no
    /// manual move-to-project anywhere in the app, so there is no project
    /// pin: every session follows its working directory.
    ///
    /// No-ops (no write, no `objectWillChange` fire) when:
    ///   - the directory is outside every project
    ///   - the session is already in the matching project
    ///
    /// A moved session is appended after the target project's sessions, the
    /// same ordering `addSession` gives a new one. The freeze snapshot is
    /// deliberately NOT released: a `cd` is terminal activity, not a sidebar
    /// action, so project bucketing waits for the hover to end like any
    /// other activity does. Rows re-group immediately via `sessions`' didSet.
    func syncSessionProjectFromWorkingDirectory(id: UUID, workingDirectory: String) {
        guard let index = sessions.firstIndex(where: { $0.id == id }),
              let target = Self.projectId(containing: workingDirectory, in: projects),
              sessions[index].projectId != target else { return }
        let maxOrder = sessions.filter { $0.projectId == target }
            .compactMap(\.sortOrder).max() ?? -1
        // One assignment, so one didSet and one objectWillChange.
        var moved = sessions[index]
        moved.projectId = target
        moved.sortOrder = maxOrder + 1
        sessions[index] = moved
        persist()
    }

    /// The project whose root directory contains `path` (or is `path`),
    /// deepest root winning, so a project registered for a subfolder or a
    /// worktree beats the repo that encloses it. Matching is by whole path
    /// components — `/code/app-old` is not inside `/code/app`. Both sides
    /// are tilde-expanded, symlink-resolved and standardized.
    static func projectId(containing path: String, in projects: [Project]) -> UUID? {
        let target = canonicalPath(path)
        var best: (id: UUID, length: Int)?
        for project in projects {
            let root = canonicalPath(project.rootPath)
            let prefix = root.hasSuffix("/") ? root : root + "/"
            guard target == root || target.hasPrefix(prefix) else { continue }
            if root.count > (best?.length ?? -1) {
                best = (project.id, root.count)
            }
        }
        return best?.id
    }

    private static func canonicalPath(_ path: String) -> String {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .path
    }

    /// Set a session's Sessions-tab pinned state explicitly (idempotent,
    /// for drop handling where the desired end state is known). No-ops (no
    /// write, no `objectWillChange` fire) when already at the requested
    /// value. Only a drop onto the Pinned section calls it, and that section
    /// never renders while `SessionPinning.isAvailable` is false.
    func setSessionPinned(id: UUID, _ pinned: Bool) {
        guard let index = sessions.firstIndex(where: { $0.id == id }),
              sessions[index].isPinned != pinned else { return }
        sessions[index].isPinned = pinned
        persist()
    }

    /// Reposition a session so it renders immediately BEFORE `beforeId`
    /// within a Sessions-tab section — or last, if `beforeId` is `nil` or
    /// not found (a drop past the last row) — renumbering `sessionViewOrder`
    /// for the resulting list.
    ///
    /// `sectionSessions` is the section's CURRENT rendered list (from
    /// `RecentsListView.pinnedSessions`/`activeSessions`/`inactiveSessions`)
    /// — the session being moved does not need to already be a member of it.
    /// This single function handles both a same-section reorder (the session
    /// IS in `sectionSessions`) and a cross-section move (it's NOT — e.g.
    /// after `setSessionPinned`/a relaunch moved it into a new section).
    ///
    /// The dragged session is filtered OUT first, and `beforeId` is resolved
    /// against that POST-removal list — never a raw index into the original
    /// list. Resolving against a stale pre-removal index was the bug: "drop
    /// A onto C" in [A,B,C,D] removes A first, shifting C to index 1: if the
    /// caller had already computed "insert at 2" from the ORIGINAL list, it
    /// would land A at the OLD index of C, one slot too late ([B,C,A,D]
    /// instead of [B,A,C,D]). Resolving `beforeId`'s position fresh, after
    /// removal, makes "drop on a row = insert before that row" true in both
    /// directions with no index arithmetic to get wrong.
    func moveSessionInSessionsView(id: UUID, before beforeId: UUID?, within sectionSessions: [AgentSession]) {
        guard let session = sessions.first(where: { $0.id == id }) else { return }
        var list = sectionSessions.filter { $0.id != id }
        let insertIndex = beforeId.flatMap { target in list.firstIndex(where: { $0.id == target }) } ?? list.count
        list.insert(session, at: insertIndex)

        for (order, s) in list.enumerated() {
            if let globalIndex = sessions.firstIndex(where: { $0.id == s.id }) {
                sessions[globalIndex].sessionViewOrder = order
            }
        }
        persist()
    }

    /// Move a session to a new position within its project.
    func moveSession(id: UUID, toIndex newIndex: Int, inProject projectId: UUID) {
        var projectSessions = sessions(for: projectId)
        guard let fromIndex = projectSessions.firstIndex(where: { $0.id == id }),
              newIndex >= 0, newIndex < projectSessions.count else { return }

        let moved = projectSessions.remove(at: fromIndex)
        projectSessions.insert(moved, at: newIndex)

        // Reassign sortOrder values for all sessions in this project.
        for (order, session) in projectSessions.enumerated() {
            if let globalIndex = sessions.firstIndex(where: { $0.id == session.id }) {
                sessions[globalIndex].sortOrder = order
            }
        }
        persist()
    }

    // MARK: - Project Mutation

    /// Update a project's display name, ghost character, and/or default template.
    func updateProject(id: UUID, name: String? = nil, ghostCharacter: GhostCharacter? = nil, defaultTemplateId: UUID? = nil) {
        guard let index = projects.firstIndex(where: { $0.id == id }) else { return }
        if let name { projects[index].name = name }
        if let ghost = ghostCharacter { projects[index].ghostCharacter = ghost }
        if let templateId = defaultTemplateId { projects[index].defaultTemplateId = templateId }
        persist()
    }

    /// Settings' icon choice. Nil is Auto.
    func setIconStyle(_ style: ProjectIconStyle?, for projectId: UUID) {
        guard let index = projects.firstIndex(where: { $0.id == projectId }) else { return }
        projects[index].iconStyle = style
        persist()
    }

    /// Settings' new-session control. Keeps `defaultTemplateId` (the task
    /// cascade, Option+"+", the composer's template order) in step: a
    /// specific template is also the project's default template; Shell and
    /// Last used leave it unset.
    func setNewSessionDefault(_ value: NewSessionDefault, for projectId: UUID) {
        guard let index = projects.firstIndex(where: { $0.id == projectId }) else { return }
        projects[index].newSessionDefault = value
        if case .template(let templateId) = value {
            projects[index].defaultTemplateId = templateId
        } else {
            projects[index].defaultTemplateId = nil
        }
        persist()
    }

    /// A session was created from `template` in this project: it becomes
    /// the project's Last used, unless it's a browser session (#256: the
    /// browser never becomes a default by accident).
    func recordSessionCreated(template: AgentTemplate, projectId: UUID) {
        guard template.kind != .browser,
              let index = projects.firstIndex(where: { $0.id == projectId }),
              projects[index].lastTemplateId != template.id else { return }
        projects[index].lastTemplateId = template.id
        persist()
    }

    // MARK: - Open Mark (reopen at launch)

    /// Sets or clears a session's persisted open mark (`AgentSession.isOpen`).
    /// Callers clear it only for a user-initiated close, never for app
    /// teardown. Persists through the debounced `persist()`.
    func setSessionOpen(id: UUID, isOpen: Bool) {
        guard let index = sessions.firstIndex(where: { $0.id == id }),
              sessions[index].isOpen != isOpen else { return }
        sessions[index].isOpen = isOpen
        persist()
    }

    /// Whether `sessionsToReopenAtLaunch()` has already handed out its list.
    private var hasTakenReopenList = false

    /// The sessions marked open when the app last went away, in sidebar
    /// order (project order, then each project's session order). Hands the
    /// list out once per store: every window builds its own coordinator, but
    /// only the first one to ask reopens anything.
    func sessionsToReopenAtLaunch() -> [AgentSession] {
        guard !hasTakenReopenList else { return [] }
        hasTakenReopenList = true
        return projects.flatMap { sessions(for: $0.id) }.filter(\.isOpen)
    }

    // MARK: - Session Status

    /// Update a single session's global status (called by coordinators).
    ///
    /// Writing `@Published` dict unconditionally fires `objectWillChange` even when
    /// the value is unchanged. Guard first so 1 Hz timer ticks that see no transition
    /// don't trigger downstream SwiftUI re-renders. (Belt-and-suspenders with the
    /// `Perf.publishIfChanged` guard in `SessionCoordinator.startActivityTimer`.)
    func updateSessionStatus(id: UUID, status: SessionStatus) {
        guard globalStatuses[id] != status else { return }
        globalStatuses[id] = status
    }

    /// Remove a session's global status entry (called on cleanup).
    func removeSessionStatus(id: UUID) {
        globalStatuses.removeValue(forKey: id)
    }

    // MARK: - Indicator State (Menu Bar)

    /// Update a session's view-layer indicator state for menu bar consumption.
    ///
    /// Writing `@Published` dict unconditionally fires `objectWillChange` even when
    /// the value is unchanged. Guard first so 1 Hz timer ticks that see no transition
    /// don't trigger downstream SwiftUI re-renders. (Belt-and-suspenders with the
    /// `Perf.publishIfChanged` guard in `SessionCoordinator.startActivityTimer`.)
    func updateIndicatorState(id: UUID, state: SessionIndicatorState) {
        guard globalIndicatorStates[id] != state else { return }
        globalIndicatorStates[id] = state
    }

    /// Remove a session's indicator state entry (called on cleanup).
    ///
    /// Writing to the observed `globalIndicatorStates` dict unconditionally
    /// fires `didSet` even for `removeValue(forKey:)` on a key that isn't
    /// present, which busts `sessionGroupsCache` and the sectioned-projects
    /// cache store-wide. Guard first so callers that remove an
    /// already-absent (or already-removed) entry don't pay that cost.
    func removeIndicatorState(id: UUID) {
        guard globalIndicatorStates[id] != nil else { return }
        globalIndicatorStates.removeValue(forKey: id)
    }

    // MARK: - Template Actions

    /// Returns `candidate` if free, else `candidate` with " 2", " 3", … appended
    /// until it is. `excluding` is the id of the template being renamed, so
    /// renaming a template to the name it already has is not a collision.
    private func uniqueName(_ candidate: String, excluding id: UUID?) -> String {
        let existingNames = Set(templates.filter { $0.id != id }.map(\.name))
        guard existingNames.contains(candidate) else { return candidate }
        var suffix = 2
        while existingNames.contains("\(candidate) \(suffix)") {
            suffix += 1
        }
        return "\(candidate) \(suffix)"
    }

    @discardableResult
    func addTemplate(_ template: AgentTemplate) -> AgentTemplate {
        var sanitized = WorkspacePersistence.sanitizeTemplate(template)

        // Dedupe an exact name collision against an existing template — a
        // backstop for a user typing the same name twice, appending " 2",
        // " 3", etc. until the name is free.
        sanitized.name = uniqueName(sanitized.name, excluding: nil)

        templates.append(sanitized)
        persist()
        return sanitized
    }

    func updateTemplate(
        id: UUID,
        name: String? = nil,
        kind: AgentTemplate.Kind? = nil,
        command: String? = nil,
        environmentVariables: [String: String]? = nil,
        workingDirectory: String? = nil,
        isGlobal: Bool? = nil,
        projectId: UUID?? = nil,
        agent: AgentTemplate.AgentConfig?? = nil
    ) {
        guard let index = templates.firstIndex(where: { $0.id == id }) else { return }
        guard !templates[index].isDefault else { return }
        if let name { templates[index].name = uniqueName(name, excluding: id) }
        if let kind { templates[index].kind = kind }
        if let command { templates[index].command = command }
        if let environmentVariables { templates[index].environmentVariables = environmentVariables }
        if let workingDirectory { templates[index].workingDirectory = workingDirectory }
        if let isGlobal { templates[index].isGlobal = isGlobal }
        if let projectId { templates[index].projectId = projectId }
        if let agent { templates[index].agent = agent }
        templates[index] = WorkspacePersistence.sanitizeTemplate(templates[index])
        persist()
    }

    @discardableResult
    func duplicateTemplate(id: UUID) -> AgentTemplate? {
        guard let original = templates.first(where: { $0.id == id }) else { return nil }
        // NOTE: Update this if AgentTemplate gains new stored properties.
        // id is `let`, so encode/decode can't assign a fresh UUID — memberwise init is required.
        let copy = AgentTemplate(
            name: "Copy of \(original.name)",
            kind: original.kind,
            command: original.command,
            environmentVariables: original.environmentVariables,
            workingDirectory: original.workingDirectory,
            isGlobal: original.isGlobal,
            projectId: original.projectId,
            agent: original.agent,
            templateDescription: original.templateDescription,
            icon: original.icon,
            accessLabel: original.accessLabel
        )
        return addTemplate(copy)
    }

    func removeTemplate(id: UUID) {
        guard let template = templates.first(where: { $0.id == id }),
              !template.isDefault else { return }
        templates.removeAll { $0.id == id }
        persist()
    }

    /// Whether any session references a given template.
    func templateInUse(id: UUID) -> Bool {
        sessions.contains { $0.templateId == id }
    }

    /// Returns templates available for a given project context.
    /// Global templates are always included, plus any scoped to the specific project.
    func templates(for projectId: UUID?) -> [AgentTemplate] {
        templates.filter { template in
            template.isGlobal || template.projectId == projectId
        }
    }

    // MARK: - Folder Picker

    /// Last directory a project-folder picker was pointed at, persisted so
    /// the panel reopens where the user left off instead of always starting
    /// at the default location (D10). Stores the CHOSEN project's PARENT
    /// directory, not the project itself, so the next pick starts one level
    /// up from the last add rather than re-suggesting the same folder.
    @AppStorage("ghostties.lastProjectPickerDirectory", store: AppDefaults.sharedStore)
    private static var lastProjectPickerDirectoryPath: String = ""

    #if DEBUG
    /// Test-only accessor for `lastProjectPickerDirectoryPath`, exercising
    /// the real `@AppStorage` wrapper from outside a SwiftUI view. Keeps the
    /// production property `private` while still letting tests verify the
    /// `@AppStorage`-on-a-static-property mechanic actually round-trips.
    static var testLastProjectPickerDirectoryPath: String {
        get { lastProjectPickerDirectoryPath }
        set { lastProjectPickerDirectoryPath = newValue }
    }
    #endif

    /// Presents an NSOpenPanel and adds the selected directory as a project.
    /// This is the SINGLE picker entry point every call site (sidebar
    /// header, session composer, task composer, orphan triage) converges
    /// on — see `docs/plans/session-creation-unified.html` Phase 4.
    ///
    /// - Parameter message: Panel message text. Defaults to the generic
    ///   copy; callers with task-specific context (e.g. `OrphanTriageStore`)
    ///   pass their own wording so convergence doesn't silently lose it.
    ///
    /// Returns the new or existing project's ID, or nil if the user cancelled.
    @discardableResult
    func addProjectViaFolderPicker(
        message: String = "Choose a project folder"
    ) -> UUID? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.title = "Add Project"
        panel.message = message
        panel.prompt = "Add Project"
        if !Self.lastProjectPickerDirectoryPath.isEmpty {
            var isDirectory: ObjCBool = false
            let path = Self.lastProjectPickerDirectoryPath
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
                panel.directoryURL = URL(fileURLWithPath: path, isDirectory: true)
            }
        }

        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        addProject(at: url, pinned: true)
        let id = projects.first(where: {
            $0.rootPath == url.standardizedFileURL.path
        })?.id
        if id != nil {
            Self.lastProjectPickerDirectoryPath = url.deletingLastPathComponent().path
        }
        return id
    }

    // MARK: - Project Ghost Color

    /// Color for a project's ghost icon in the sidebar.
    ///
    /// When any session in the project has a live/attention-worthy indicator
    /// state, the ghost is colored by the HIGHEST-priority such state
    /// (`SessionIndicatorState` is `Comparable` by priority for exactly this),
    /// using the SAME status palette as session ghosts
    /// (`RecentsRowView.dotColor` / `SessionRow.statusColor`) — a project's
    /// ghost and its child session's ghost must never show two different
    /// colors for one signal. Terracotta has retired from status entirely;
    /// it remains a brand-chrome color elsewhere (callouts, task rows).
    ///
    /// Falls back to a two-tier recency read — **normal**
    /// (`WorkspaceLayout.activityNormalForeground`) if `lastActiveAt` is
    /// within 24h, else **muted** (`WorkspaceLayout.activityMutedForeground`)
    /// — when no session is in a live state.
    func projectGhostColor(for project: Project, now: () -> Date = Date.init) -> Color {
        Self.projectGhostColor(
            project: project,
            sessions: sessions,
            indicatorStates: globalIndicatorStates,
            now: now
        )
    }

    /// Pure-static variant of `projectGhostColor(for:)` for testing.
    nonisolated static func projectGhostColor(
        project: Project,
        sessions: [AgentSession],
        indicatorStates: [UUID: SessionIndicatorState],
        now: () -> Date = Date.init
    ) -> Color {
        let highestState = sessions
            .filter { $0.projectId == project.id }
            .map { indicatorStates[$0.id] ?? .inactive }
            .max() ?? .inactive

        switch highestState {
        case .error:          return Color(nsColor: .systemRed)
        case .needsAttention: return WorkspaceLayout.statusNeedsDecisionGold
        case .waiting:        return WorkspaceLayout.statusYourTurnBlue
        case .longRunning:    return WorkspaceLayout.statusLongRunningOrange
        case .processing:     return Color(nsColor: .systemGreen)
        case .idle, .inactive:
            let recentWindow: TimeInterval = 24 * 60 * 60
            if let lastActiveAt = project.lastActiveAt,
               now().timeIntervalSince(lastActiveAt) <= recentWindow {
                return WorkspaceLayout.activityNormalForeground
            }
            return WorkspaceLayout.activityMutedForeground
        }
    }

    // MARK: - Section Computation (pure helpers)

    /// Returns true for indicator states that count as "active" for sidebar bucketing:
    /// `.processing`, `.waiting`, `.longRunning`, `.needsAttention`.
    nonisolated static func isActiveIndicatorState(_ state: SessionIndicatorState?) -> Bool {
        switch state {
        case .processing, .waiting, .longRunning, .needsAttention:
            return true
        case .inactive, .idle, .error, .none:
            return false
        }
    }

    /// Pure function that bucketizes projects into the four sidebar sections.
    /// Exposed as `static` for deterministic testing with injected clock + state.
    ///
    /// Rules (highest-priority match wins — a project lives in exactly one section):
    /// - `.pinned`     — `project.isPinned == true`
    /// - `.activeNow`  — any session is in an active indicator state **or** the
    ///                   project is within `gracePeriod` seconds of last-active
    /// - `.recent`     — `project.lastActiveAt` within the past 24h (inclusive)
    /// - `.all`        — everything else
    ///
    /// Intra-section order:
    /// - `.pinned`    — alphabetical (stable until Unit 6 adds user-chosen order)
    /// - `.activeNow` — alphabetical (case-insensitive)
    /// - `.recent`    — chronological by `project.lastActiveAt` descending
    /// - `.all`       — alphabetical (case-insensitive)
    ///
    /// Empty sections are dropped from the returned array.
    ///
    /// 24h boundary is **inclusive**: a project with `lastActiveAt` exactly 24h
    /// ago falls in `.recent`. Strictly older than 24h falls in `.all`.
    ///
    /// Grace period boundary is **exclusive** (`< gracePeriod`): at exactly
    /// `gracePeriod` seconds since last active, the project has aged out.
    nonisolated static func computeSectionedProjects(
        projects: [Project],
        sessions: [AgentSession],
        indicatorStates: [UUID: SessionIndicatorState],
        activeSinceTimestamps: [UUID: Date],
        gracePeriod: TimeInterval,
        now: () -> Date = Date.init
    ) -> SectionedProjects {
        let currentDate = now()
        let recentWindow: TimeInterval = 24 * 60 * 60  // 24h

        var pinned: [Project] = []
        var activeNow: [Project] = []
        var recent: [Project] = []
        var all: [Project] = []

        // Pre-group sessions by project id to avoid O(n*m) scans.
        var sessionsByProject: [UUID: [AgentSession]] = [:]
        for session in sessions {
            sessionsByProject[session.projectId, default: []].append(session)
        }

        for project in projects {
            if project.isPinned {
                pinned.append(project)
                continue
            }

            let projectSessions = sessionsByProject[project.id] ?? []
            let hasLiveActive = projectSessions.contains { session in
                isActiveIndicatorState(indicatorStates[session.id])
            }

            let inGrace: Bool = {
                guard let lastActive = activeSinceTimestamps[project.id] else { return false }
                return currentDate.timeIntervalSince(lastActive) < gracePeriod
            }()

            if hasLiveActive || inGrace {
                activeNow.append(project)
                continue
            }

            if let lastActiveAt = project.lastActiveAt,
               currentDate.timeIntervalSince(lastActiveAt) <= recentWindow {
                recent.append(project)
                continue
            }

            all.append(project)
        }

        // Alphabetical (case-insensitive) for pinned / activeNow / all.
        let alpha: (Project, Project) -> Bool = { a, b in
            a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
        pinned.sort(by: alpha)
        activeNow.sort(by: alpha)
        all.sort(by: alpha)
        // Recent: chronological descending by lastActiveAt (most recent first).
        // Nil timestamps shouldn't land here by construction, but sort them last
        // deterministically if they do (alphabetical tiebreaker).
        recent.sort { a, b in
            switch (a.lastActiveAt, b.lastActiveAt) {
            case let (lhs?, rhs?):
                if lhs == rhs { return alpha(a, b) }
                return lhs > rhs
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return alpha(a, b)
            }
        }

        var result: SectionedProjects = []
        if !pinned.isEmpty {
            result.append((.pinned, pinned))
        }
        if !activeNow.isEmpty {
            result.append((.activeNow, activeNow))
        }
        if !recent.isEmpty {
            result.append((.recent, recent))
        }
        if !all.isEmpty {
            result.append((.all, all))
        }
        return result
    }

    /// Pure function that groups the sessions of a single project into the
    /// three Active / Inactive / Archive buckets — the same rule and labels
    /// `RecentsListView` uses for the flat Sessions tab. Empty buckets are
    /// dropped. See `SessionBucket.membership(status:startedThisLaunch:)` for
    /// the membership rule itself; this function never re-derives it.
    ///
    /// Sessions are alphabetical (case-insensitive) within Active and
    /// Inactive — matching the project view's existing within-bucket order
    /// and drag-reorder behavior. Archive sorts newest-first via
    /// `AgentSession.sortedNewestFirst(_:)`, same as the Sessions tab.
    nonisolated static func computeSessionGroups(
        projectId: UUID,
        sessions: [AgentSession],
        statuses: [UUID: SessionStatus],
        startedThisLaunch: Set<UUID> = []
    ) -> [(SessionBucket, [AgentSession])] {
        var active: [AgentSession] = []
        var inactive: [AgentSession] = []
        var archive: [AgentSession] = []

        for session in sessions where session.projectId == projectId {
            switch SessionBucket.membership(
                status: statuses[session.id],
                startedThisLaunch: startedThisLaunch.contains(session.id)
            ) {
            case .active:   active.append(session)
            case .inactive: inactive.append(session)
            case .archive:  archive.append(session)
            }
        }

        let alpha: (AgentSession, AgentSession) -> Bool = { a, b in
            a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
        active.sort(by: alpha)
        inactive.sort(by: alpha)
        archive = AgentSession.sortedNewestFirst(archive)

        var result: [(SessionBucket, [AgentSession])] = []
        if !active.isEmpty {
            result.append((.active, active))
        }
        if !inactive.isEmpty {
            result.append((.inactive, inactive))
        }
        if !archive.isEmpty {
            result.append((.archive, archive))
        }
        return result
    }

    // MARK: - Private

    /// Debounced persistence — coalesces rapid mutations into a single disk write
    /// on a background thread to avoid blocking the main actor.
    private var persistTask: _Concurrency.Task<Void, Never>?

    #if DEBUG
    /// Test-only invocation counter — increments on every `persist()` call
    /// regardless of `persistenceDisabled`, so tests can assert a no-op path
    /// (unchanged name, pinned session, etc.) never even attempts to persist.
    /// "The write didn't fire" is exactly the assertion that would have
    /// caught the storm incident in `project_perf-activity-invalidation-storm.md`.
    private(set) var persistCallCount = 0

    /// Test-only: awaits the pending debounced write (and its detached disk
    /// save) so a test can read `workspace.json` back deterministically.
    func flushPersistenceForTesting() async {
        await persistTask?.value
    }
    #endif

    private func persist() {
        #if DEBUG
        persistCallCount += 1
        #endif
        guard !persistenceDisabled, unpreservedWorkspaceFile == nil else { return }
        persistTask?.cancel()
        let stateDirectory = self.stateDirectory
        persistTask = _Concurrency.Task { [projects, sessions, templates, sidebarMode, lastSelectedProjectId, lastFocusedSessionId, hasShownPinMigrationNotice, hasDismissedPinMigrationNotice] in
            try? await _Concurrency.Task.sleep(for: .milliseconds(100))
            guard !_Concurrency.Task.isCancelled else { return }
            let customTemplates = templates.filter { !$0.isDefault }
            // A peek out of closed (overlay, hover reveal) persists as closed
            // so next launch starts closed.
            let state = WorkspacePersistence.State(
                projects: projects,
                sessions: sessions,
                templates: customTemplates,
                sidebarMode: sidebarMode.persisted,
                lastSelectedProjectId: lastSelectedProjectId,
                lastFocusedSessionId: lastFocusedSessionId,
                hasShownPinMigrationNotice: hasShownPinMigrationNotice,
                hasDismissedPinMigrationNotice: hasDismissedPinMigrationNotice
            )
            await _Concurrency.Task.detached(priority: .utility) {
                WorkspacePersistence.save(state, to: stateDirectory ?? WorkspacePersistence.directory)
            }.value
        }
    }
}

// MARK: - Sidebar Section Types

/// The four sidebar sections, in the order they render from top to bottom.
enum SidebarSection: String, CaseIterable, Hashable {
    case pinned
    case activeNow
    case recent
    case all
}

/// Ordered list of `(section, projects)` pairs. Only non-empty sections are included.
/// Kept as a simple tuple-array for now; upgrade to a typed struct only if call
/// sites start needing keyed access beyond "iterate in order".
typealias SectionedProjects = [(SidebarSection, [Project])]

