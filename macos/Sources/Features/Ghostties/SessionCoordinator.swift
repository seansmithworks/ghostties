import AppKit
import Combine
import SwiftUI
import GhosttiesCore
import OSLog

/// Owns a window's sessions: which exist at runtime, which one is selected,
/// and what each one's agent is doing.
///
/// A session is the agent's work, not a terminal. The work is described by
/// `SessionActivity`; what the user sees of it is a view. The terminal view is
/// `TerminalSessionHost`, which owns every Ghostty surface, so no terminal
/// type appears in this file. The browser view is `BrowserSessionHost`, its twin.
///
/// Sessions work like **vertical tabs**: only one is visible at a time, and
/// selecting another in the sidebar switches the canvas to it. Background
/// sessions keep their processes running — the host holds strong references to
/// their surfaces. When the user creates splits via Ghostty shortcuts (Cmd+D),
/// the host snapshots them before a switch so they are there on return.
///
/// Each window gets its own coordinator instance, injected via `.environmentObject()`.
/// The coordinator discovers its window controller lazily through the view hierarchy.
@MainActor
final class SessionCoordinator: ObservableObject {
    /// The terminal view of this window's sessions.
    let terminals: TerminalSessionHost

    /// Where the app-termination observer registers. Injectable so a test
    /// can post `willTerminate` without the real default center.
    private let notificationCenter: NotificationCenter

    /// Weak reference to the container NSView — used to find the window controller.
    weak var containerView: NSView?

    /// Fires on every session or History selection made through
    /// `focusSession(id:)` / `presentHistory()` — a row click, a project
    /// tile, a session shortcut. The rail's hover reveal collapses on it
    /// (`WorkspaceViewContainer`), so an item opened from the revealed
    /// sidebar acts and then the sidebar goes back to the rail.
    let sidebarItemActivated = PassthroughSubject<Void, Never>()

    /// The hover popover shown over an expanded session row. Lazy because
    /// it needs `self`; owned here so it is one-per-window like the sidebar.
    private(set) lazy var sessionPopover = SessionPopoverController(coordinator: self, claudeState: claudeStateStore)

    /// Session-hybrid: set by `WorkspaceViewContainer` after init. When present,
    /// terminal session lifecycle events (spawn, close) create/GC `SessionDraft`
    /// rows in the sidebar's ACTIVE zone. Nil during tests or legacy-only code
    /// paths — guards everywhere tolerate absence.
    weak var sessionDraftStore: SessionDraftStore?

    /// The currently displayed session. Nil before any session is created.
    @Published private(set) var activeSessionId: UUID? {
        didSet {
            // The thread in front of the user, persisted for the launch
            // reopen. Focus only (output never lands here), and not during
            // teardown, when closing terminals moves the selection. A paired
            // browser stands for its terminal's row.
            if let id = activeSessionId, !isTearingDown {
                sessionStore.lastFocusedSessionId = PairedBrowserRows.rowId(for: id, pairedBrowsers: pairedBrowserByTerminal)
            }
            // A cause belongs to the one change it tagged.
            if let cause = selectionCause, cause.id != activeSessionId {
                selectionCause = nil
            }
        }
    }

    /// What made the latest selection change, tagged with its target, so
    /// every list's `SelectedRowMixDriver` reads the same input: a new
    /// session taking the canvas. Every other change (a click,
    /// Cmd+Shift+] / [, Cmd+1-9, a session closing) is untagged and plays
    /// the same hand-off.
    struct SelectionCause: Equatable {
        enum Kind: Equatable { case newTab }
        let id: UUID
        let kind: Kind
    }

    private(set) var selectionCause: SelectionCause?

    /// Call before the change it causes (a row's tap, before `onTap`).
    func noteSelectionCause(_ kind: SelectionCause.Kind, for id: UUID) {
        selectionCause = SelectionCause(id: id, kind: kind)
    }

    /// True while the sidebar's History row is selected and the canvas shows
    /// the history browser (mock I3). `activeSessionId` is left untouched
    /// underneath, so closing the browser returns to the session that was
    /// selected before. Cleared by any explicit session selection
    /// (`focusSession`) and by a new or relaunched session taking the canvas.
    @Published private(set) var isHistoryPresented = false

    /// The session the sidebar draws as selected: none while History is
    /// selected, so exactly one row (History) carries the selected card. A
    /// paired browser has no row of its own, so while it is up its terminal's
    /// row is the selected one.
    var sidebarSelectedSessionId: UUID? {
        guard !isHistoryPresented, let activeSessionId else { return nil }
        return PairedBrowserRows.rowId(for: activeSessionId, pairedBrowsers: pairedBrowserByTerminal)
    }

    /// Selects the History row: the canvas shows the history browser
    /// (`WorkspaceViewContainer` observes `isHistoryPresented`).
    func presentHistory() {
        isHistoryPresented = true
        sidebarItemActivated.send()
    }

    /// Closes the history browser and returns to the session selected
    /// before it opened, refocusing its terminal.
    func dismissHistory() {
        guard isHistoryPresented else { return }
        isHistoryPresented = false
        if let id = activeSessionId {
            focusSession(id: id)
        }
    }

    /// The history browser's resume action: the existing relaunch flow,
    /// resuming the conversation when the session has a resume record and
    /// starting fresh otherwise — the same mode choice a drag from a closed
    /// section onto Active makes (`RecentsListView.applySectionDropAction`).
    /// A successful relaunch takes the canvas, which closes the browser.
    func resumeFromHistory(id: UUID, in store: WorkspaceStore? = nil, relaunch: ((AgentSession, RelaunchMode) -> Void)? = nil) {
        guard let session = (store ?? .shared).sessions.first(where: { $0.id == id }) else { return }
        let mode = Self.historyRelaunchMode(for: session)
        if let relaunch {
            relaunch(session, mode)
            return
        }
        _Concurrency.Task { await self.relaunch(session: session, mode: mode) }
    }

    /// `.resume` when the session carries a resume record, else `.fresh`.
    static func historyRelaunchMode(for session: AgentSession) -> RelaunchMode {
        session.resume != nil ? .resume : .fresh
    }

    /// The browser view of this window's sessions. A session has either a
    /// terminal OR a browser of its own; a terminal's browser belongs to a
    /// session paired with it (`pairedBrowserByTerminal`).
    let browsers = BrowserSessionHost()

    var browserManagers: [UUID: BrowserTabManager] { browsers.managers }

    /// What each thread with a browser was last showing. Not published: the
    /// container is told when the selected thread's changes.
    private var canvases = SessionCanvases()

    /// Every session ID that has ever had a live surface (terminal tree or
    /// browser manager) during this process's lifetime. Inserted into wherever
    /// a terminal or a browser is first established; never
    /// removed — not on close, not on `clearRuntime`, not on surface teardown.
    /// In-memory only, never persisted to `workspace.json`: it resets naturally
    /// on relaunch, which is the desired semantics. Distinguishes a
    /// stopped-this-launch session (INACTIVE) from one restored from disk that
    /// never started this launch (ARCHIVE) — see `RecentsListView`.
    private(set) var sessionIdsStartedThisLaunch: Set<UUID> = []

    /// When each Codex session was launched this run — stamped in
    /// `createSession` when `isCodexTemplate(template)` is true, never
    /// persisted. Feeds `codexHookUnconfirmed(for:)`; see
    /// `CodexHookConfirmation` for why in-memory is sufficient (the hint is
    /// only meaningful for a session actively launching this run).
    private var codexSessionLaunchTimes: [UUID: Date] = [:]

    /// Per-window runtime status. Views should prefer `WorkspaceStore.shared.globalStatuses`
    /// for cross-window visibility; this local copy is kept for backward compatibility.
    @Published private(set) var statuses: [UUID: SessionStatus] = [:]

    /// Cache resolved command paths to avoid repeated shell spawns.
    /// Guarded by `resolvedPathsLock` since `resolveCommand` runs on detached tasks.
    /// `nonisolated(unsafe)` opts out of @MainActor isolation so the nonisolated
    /// `resolveCommand` method can access these; the lock provides actual safety.
    nonisolated(unsafe) private static let resolvedPathsLock = NSLock()
    nonisolated(unsafe) private static var _resolvedPaths: [String: String] = [:]

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.ghostties",
        category: "SessionCoordinator"
    )

    /// Tracks the last focused session per project per window, so clicking a
    /// project in the icon rail can restore the correct terminal session.
    private(set) var lastActiveSessionPerProject: [UUID: UUID] = [:]

    /// What each session's agent is doing. Not published: the 1Hz tick
    /// compares the indicators it produces and publishes only a change.
    private var activities: [UUID: SessionActivity] = [:]

    /// Combine subscriptions for each session's output signal.
    private var outputSubscriptions: [UUID: AnyCancellable] = [:]

    /// 1-second timer that triggers view re-evaluation for activity state transitions.
    private var activityTimer: Timer?

#if DEBUG
    /// Test-only override for `isAgentKindSession`'s store lookup, so tests
    /// can exercise the agent-kind branch of `indicatorState(for:)` against
    /// an isolated `WorkspaceStore` instead of `WorkspaceStore.shared` (which
    /// persists to the real `workspace.json`). nil in production.
    var agentKindLookupStoreForTesting: WorkspaceStore?

    /// Test-only override for `claudeStateStore`, so tests can point this
    /// coordinator at a temp-directory `ClaudeStateStore` instead of
    /// `.shared` (which reads/writes the real `~/.ghostties/state/`, where
    /// live sessions are writing right now). nil in production.
    var claudeStateStoreForTesting: ClaudeStateStore?

    /// Test-only: stands in for the close-confirmation sheet, which needs a
    /// live window. Receives (message, informative text, proceed); a test
    /// calls `proceed` to confirm and drops it to cancel. nil in production.
    var confirmCloseOverrideForTesting: ((String, String, @escaping () -> Void) -> Void)?

    /// Test-only: stands in for closing the workspace window, so tests can
    /// count window-close requests without a live window. nil in production.
    var closeWindowOverrideForTesting: (() -> Void)?
#endif

    /// Closes this coordinator's workspace window.
    private func closeWindow() {
#if DEBUG
        if let closeWindowOverrideForTesting {
            closeWindowOverrideForTesting()
            return
        }
#endif
        windowClosing?.window?.close()
    }

    /// The `ClaudeStateStore` this coordinator reads/writes. Always
    /// `.shared` in production; overridable in DEBUG builds via
    /// `claudeStateStoreForTesting` so tests never touch the real
    /// `~/.ghostties/state/`. The sidebar's "need you" count and row
    /// subtitles read it here, so they follow the same store as the
    /// indicators.
    var claudeStateStore: ClaudeStateStore {
#if DEBUG
        claudeStateStoreForTesting ?? .shared
#else
        .shared
#endif
    }

    /// Per-session Combine subscription for Claude Code → sidebar name sync.
    /// Subscribes directly to `surface.$title` (see `subscribeNameSync`) —
    /// `@Published` only ever emits a settled value (`SurfaceView_AppKit`'s
    /// title-coalescing timer is the sole writer), so there is no
    /// sampling-at-fire-time problem to solve, unlike the deleted
    /// `TrailingEdgeDebouncer`. `removeDuplicates()` is what actually fixes
    /// the starvation bug that debounce had: Claude Code re-emits an
    /// identical OSC 2 title on every render frame (see
    /// `src/termio/stream_handler.zig:995-1029`, which — unlike
    /// `setMouseShape` two lines below it — does no dedupe), so without
    /// `removeDuplicates()` a debounce/throttle downstream never sees a quiet
    /// window during sustained activity. `throttle(latest: true)` gives
    /// leading-edge (name updates the moment a new title appears after a
    /// quiet spell) plus trailing-edge (the final title of a burst still
    /// lands), bounded to one write per `nameSyncThrottle` while titles are
    /// actively changing.
    private var nameSyncSubscriptions: [UUID: AnyCancellable] = [:]

    /// Per-session subscription for working directory → sidebar project
    /// sync. See `subscribeProjectSync`.
    private var projectSyncSubscriptions: [UUID: AnyCancellable] = [:]

    /// How often the sidebar name may update while titles are actively
    /// changing (throttle window). Not a "must go quiet" wait — see
    /// `nameSyncSubscriptions` above.
    static let nameSyncThrottle: TimeInterval = 5

    /// Last-published indicator state snapshot per session. The activity timer
    /// compares against this cache and suppresses objectWillChange when nothing changed.
    private var cachedIndicatorStates: [UUID: SessionIndicatorState]? = nil

    init(terminals: TerminalSessionHost, notificationCenter: NotificationCenter = .default) {
        self.terminals = terminals
        self.notificationCenter = notificationCenter
        terminals.owner = self
        #if DEBUG
        // Before any session spawns, so restored terminals get the control
        // endpoint in their environment. Idempotent across windows. Never
        // under XCTest: a hosted run would publish (and on stop delete)
        // cdp.json in the real state directory.
        if BrowserAgentGateway.shouldAutoStart() {
            BrowserAgentGateway.shared.start(publishingTo: WorkspacePersistence.directory)
            BrowserAgentControl.register(self)
        }
        #else
        // Release: only the open route, started before any session spawns so
        // restored terminals get its address in their environment. Never
        // under XCTest, like the Debug gateway.
        if BrowserOpenEndpoint.shouldAutoStart() {
            BrowserOpenEndpoint.shared.start()
            BrowserAgentControl.register(self)
        }
        #endif
        observeLifecycle()
        observeProjectRemoval()
        terminals.startObserving()
        observeMenuBarFocus()
        startActivityTimer()
    }

    #if DEBUG
    /// Testing stub — no Ghostty app, observers not started.
    init() {
        self.terminals = TerminalSessionHost(ghostty: nil)
        self.notificationCenter = .default
        terminals.owner = self
    }
    #endif

    // MARK: - Session Creation

    /// Create a new terminal session from a template within a project.
    ///
    /// Resolves the command path off the main thread (with a 3-second timeout),
    /// then creates a Ghostty surface and makes it the sole occupant of the
    /// terminal area. The previous session's tree is snapshotted before the switch.
    @discardableResult
    func createSession(
        session: AgentSession,
        template: AgentTemplate,
        project: Project,
        sourceTaskId: String? = nil,
        sourceTaskFilePath: String? = nil,
        extraEnvironment: [String: String] = [:],
        commandOverride: String? = nil,
        browserRoute: BrowserEntryRoute = .quickCreate,
        takesFocus: Bool = true
    ) async -> Bool {
        // Browser sessions bypass the terminal path entirely.
        if template.kind == .browser {
            return createBrowserSession(session: session, template: template, project: project, activate: takesFocus, route: browserRoute)
        }

        guard terminals.canOpen else { return false }

        // Register Ghostties' status hook with Codex on the first Codex
        // session launch. Cheap (one file read when already registered) and
        // idempotent, so calling it every launch — rather than tracking
        // "first" explicitly — is simplest and safe.
        if Self.isCodexTemplate(template) {
            CodexHookRegistrar.register(scriptPath: HookInstaller.scriptPath)
            // Stamp launch time in-memory only — see `codexHookUnconfirmed(for:)`
            // and `CodexHookConfirmation`. Never persisted: it resets on
            // relaunch like `sessionIdsStartedThisLaunch`, which is correct —
            // the hint is only meaningful for a session actively launching
            // this run.
            codexSessionLaunchTimes[session.id] = Date()
        }

        // Build the full command string and resolve the binary path, both off
        // the main thread. buildCommand() may write prompt cache files and
        // resolveCommand() may spawn a login shell — neither should block UI.
        // For shell templates (no command), resolvedCommand stays nil -> default shell.
        let resolvedCommand: String? = await {
            // A resume/full command line was already built by `ResumePlan`
            // — e.g. `cco --resume '<id>'`, a shell function name that
            // `resolveCommand`'s PATH lookup would never find as a binary.
            // Use it verbatim, bypassing both `buildCommand()` and
            // `resolveCommand`.
            if let commandOverride { return commandOverride }
            guard template.command != nil else { return nil }

            let buildAndResolveTask = _Concurrency.Task.detached(priority: .userInitiated) { () -> String? in
                // Build the full command string (includes agent flags, prompt file references).
                let built = template.buildCommand()
                guard !built.isEmpty else { return nil }

                // Extract the base command (first token) for PATH resolution.
                let baseCommand = String(built.prefix(while: { !$0.isWhitespace }))
                let resolvedBase = Self.resolveCommand(baseCommand)

                // Replace the base command with its resolved absolute path.
                if resolvedBase != baseCommand {
                    return resolvedBase + built.dropFirst(baseCommand.count)
                }
                return built
            }
            let timeoutTask = _Concurrency.Task {
                try await _Concurrency.Task.sleep(for: .seconds(3))
                buildAndResolveTask.cancel()
            }
            let result = await buildAndResolveTask.value
            timeoutTask.cancel()
            return result
        }()

        // Every resolved command (agent or otherwise) is written to a wrapper
        // script, not `exec`'d directly. Direct `&&` chaining breaks because
        // Ghostty wraps a bare command with `exec -l`, which replaces the
        // process before a second command could run — the script is what
        // lets a banner print first. Unlike the original version of this
        // script, the resolved command itself is run in the foreground and
        // is NOT the final `exec`'d process: when the agent exits, the
        // script keeps going and `exec`s a fresh login shell, so the
        // terminal surface survives and drops back to a normal interactive
        // prompt instead of closing ("Process exited. Press any key...").
        let finalCommand: String? = {
            guard let cmd = resolvedCommand else { return nil }

            let scriptDir = Self.launcherScriptDir
            let fm = FileManager.default
            if !fm.fileExists(atPath: scriptDir) {
                try? fm.createDirectory(atPath: scriptDir, withIntermediateDirectories: true, attributes: [
                    .posixPermissions: 0o700,
                ])
            }
            let scriptPath = (scriptDir as NSString).appendingPathComponent("\(session.id.uuidString).sh")
            let script = Self.launcherScript(command: cmd, banner: template.launchBanner)
            if (try? script.write(toFile: scriptPath, atomically: true, encoding: .utf8)) != nil {
                try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptPath)
                return scriptPath
            }
            return cmd // fallback: script write failed — Ghostty execs cmd directly (dies on exit)
        }()

        let launch = TerminalLaunch(
            command: CaptureFixture.isActive
                ? Self.captureFixtureCommand(for: session.id)
                : finalCommand,
            workingDirectory: template.workingDirectory ?? project.rootPath,
            environment: Self.spawnEnvironment(
                template: template,
                taskFilePath: sourceTaskFilePath,
                taskId: sourceTaskId,
                extra: extraEnvironment,
                sessionId: session.id,
                browserControl: Self.browserControlForSpawn(),
                openControl: Self.openControlForSpawn()
            )
        )

        #if DEBUG
        if CaptureFixture.isActive {
            CaptureFixture.logDispatch(
                project: project.name,
                cwd: launch.workingDirectory,
                command: resolvedCommand,
                template: template.id.uuidString
            )
        }
        #endif

        guard let signals = terminals.open(launch, for: session.id, replacingActive: takesFocus) else { return false }
        sessionIdsStartedThisLaunch.insert(session.id)
        setStatus(.running, for: session.id)
        subscribe(to: signals, sessionId: session.id)
        if takesFocus {
            noteSelectionCause(.newTab, for: session.id)
            activeSessionId = session.id
            isHistoryPresented = false
            lastActiveSessionPerProject[session.projectId] = session.id
        }

        // Session-hybrid: register an anonymous draft row in the sidebar
        // unless the spawn originated from an existing task (which already
        // owns its own row). The cwd is captured at spawn time — later cwd
        // changes inside the shell don't update the draft.
        if sourceTaskId == nil, let store = sessionDraftStore {
            let cwd = template.workingDirectory ?? project.rootPath
            let draft = store.register(cwd: cwd, terminalSessionId: session.id)
            _ = draft
        }
        // Stamp creation as activity so the project surfaces in `.recent`
        // (or `.activeNow` once the surface produces output) right away.
        // isOutput: true — a fresh session (including a relaunch reusing the
        // same persisted `AgentSession`) must not keep a stale prior
        // `lastOutputAt`. Without this, `displayTimestamp` would prefer that
        // stale value over the brand-new `lastActiveAt` and the row would
        // show yesterday's timestamp for a session that's live right now.
        WorkspaceStore.shared.recordActivity(
            sessionId: session.id,
            projectId: session.projectId,
            isOutput: true
        )

        // A background tab (`takesFocus: false`, a dispatcher's thread) runs
        // in its surface like any tab not on screen, and is shown the first
        // time its row is selected; the selection and the first responder
        // stay where they are.
        if takesFocus {
            syncBrowserPanelToActiveSession()
            terminals.show(sessionId: session.id)
        }

        // Sidebar smart-sections (plan unit 4): session creation / relaunch is a
        // user action and a fresh layout commit point. Release any held freeze
        // snapshot so the parent project re-buckets on the next sidebar read.
        // Coexists with `WorkspaceStore.addSession`'s release call — both are
        // idempotent (release-while-unfrozen is a no-op).
        WorkspaceStore.shared.releaseSnapshot()
        return true
    }

    /// Create a session using the project's default or specified template with auto-generated naming.
    ///
    /// Shared helper used by ProjectDisclosureRow and WorkspaceSidebarView
    /// to avoid duplicating session-creation logic.
    @discardableResult
    func createQuickSession(
        for project: Project,
        template: AgentTemplate,
        sourceTaskId: String? = nil,
        sourceTaskFilePath: String? = nil,
        extraEnvironment: [String: String] = [:],
        browserRoute: BrowserEntryRoute = .quickCreate
    ) async -> Bool {
        let store = WorkspaceStore.shared
        let count = store.sessions(for: project.id).count
        let name = "\(template.name) \(count + 1)"
        let session = store.addSession(name: name, templateId: template.id, projectId: project.id)
        let created = await createSession(
            session: session,
            template: template,
            project: project,
            sourceTaskId: sourceTaskId,
            sourceTaskFilePath: sourceTaskFilePath,
            extraEnvironment: extraEnvironment,
            browserRoute: browserRoute
        )
        // Settings' "Last used" new-session default (browser excluded there).
        if created { store.recordSessionCreated(template: template, projectId: project.id) }
        return created
    }

    // MARK: - Threads (`gt thread`)

    /// Opens a dispatcher's thread as a real tab: a Claude session in the
    /// caller's project running `claude --name <name> [--worktree <slug>]
    /// -- <brief>`, interactive, nested under the caller's dispatcher
    /// (`ThreadOutline.parentId(forChildOpenedBy:)`, so a thread's own
    /// thread lands beside it, never a third level). Answers
    /// `{"sessionId": <new id>}`.
    func openThread(_ request: ThreadControl.Request) async -> BrowserAgentHTTP.Response {
        let store = WorkspaceStore.shared
        let thread: ThreadLaunch.Prepared
        switch ThreadLaunch.prepare(request, store: store) {
        case .ready(let prepared): thread = prepared
        case .refused(let response): return response
        }
        let claudePath = await _Concurrency.Task.detached(priority: .userInitiated) { Self.resolveCommand("claude") }.value
        let created = await createSession(
            session: thread.session,
            template: thread.template,
            project: thread.project,
            extraEnvironment: ThreadLaunch.environment(dispatcher: thread.dispatcherId, thread: thread.session.id),
            commandOverride: ThreadLaunch.command(claudePath: claudePath, name: request.name, worktree: request.worktree, brief: thread.brief),
            // Like `gt browser open`: the thread appears under its dispatcher
            // and the user's selection and focus are not touched.
            takesFocus: false
        )
        guard created else {
            store.removeSession(id: thread.session.id)
            return .json(500, ["error": "could not open the thread's tab"])
        }
        return .json(200, ["sessionId": thread.session.id.uuidString])
    }

    // MARK: - Relaunch

    /// Resume a prior agent conversation, or start over — the single path
    /// both `RecentsListView` and `ProjectDisclosureRow` call, replacing
    /// their formerly-duplicated `relaunchSession` bodies.
    enum RelaunchMode {
        /// Use `session.resume` if present and (for Claude) its transcript
        /// still exists. Falls back to `.fresh` silently otherwise — there
        /// is no third UI state for "tried to resume, couldn't".
        case resume
        /// Always a plain relaunch from the template, ignoring any resume
        /// record.
        case fresh
    }

    @discardableResult
    func relaunch(session: AgentSession, mode: RelaunchMode, takesFocus: Bool = true) async -> Bool {
        let store = WorkspaceStore.shared
        guard let project = store.projects.first(where: { $0.id == session.projectId }),
              let template = store.templates.first(where: { $0.id == session.templateId }) else {
            Self.logger.warning("Cannot relaunch '\(session.name, privacy: .public)': template or project not found")
            return false
        }

        let override = mode == .resume ? Self.resumeCommandOverride(session: session, template: template) : nil

        clearRuntime(id: session.id)
        return await createSession(
            session: session,
            template: template,
            project: project,
            commandOverride: override,
            browserRoute: .browserRow(created: session.browserPresentation),
            takesFocus: takesFocus
        )
    }

    /// `ResumePlan.command`, gated at click time (not menu render — see
    /// `agent-build.md`'s contextMenu perf note) on the Claude transcript
    /// actually existing. Codex is not gated — Codex is migrating rollouts
    /// to a DB, so a missing path at this file isn't a reliable "gone"
    /// signal (`project_relaunch-resume-plan.md`). Falls back to nil (a
    /// fresh launch) rather than surfacing an error — Sean decided both
    /// outcomes are fine, there's no failure state to show.
    private static func resumeCommandOverride(session: AgentSession, template: AgentTemplate) -> String? {
        guard let resume = session.resume else { return nil }

        if resume.agent == .claude {
            guard let transcriptPath = resume.transcriptPath else {
                logger.notice("No transcript path for '\(session.name, privacy: .public)' — falling back to Start Fresh")
                return nil
            }
            let expanded = (transcriptPath as NSString).expandingTildeInPath
            guard FileManager.default.fileExists(atPath: expanded) else {
                logger.notice("Transcript missing for '\(session.name, privacy: .public)' — falling back to Start Fresh")
                return nil
            }
        }

        return ResumePlan.command(resume: resume, template: template)
    }

    // MARK: - Browser Sessions

    /// Create a browser session. Instead of a Ghostty surface, this initializes CEF
    /// and shows a browser panel in the terminal area.
    ///
    /// `activate: false` is for a browser an agent opens: it appears in the
    /// sidebar and beside its terminal once that terminal is the active
    /// session, but never takes the user's selection (`activeSessionId`),
    /// history view or per-project "last session".
    ///
    /// `route` is how the browser was asked for; `BrowserPlacement` turns it
    /// into where the browser goes, and the session record keeps that.
    func createBrowserSession(
        session: AgentSession,
        template: AgentTemplate,
        project: Project,
        startURL: String = SessionCoordinator.defaultBrowserStartURL,
        activate: Bool = true,
        route: BrowserEntryRoute
    ) -> Bool {
        guard browsers.startIfNeeded() else { return false }

        let manager = browsers.make(url: startURL, for: session.id) { [weak self] tabId in
            self?.closeBrowserTab(sessionId: session.id, tabId: tabId)
        }

        if activate {
            terminals.snapshotActiveTree()
            noteTerminalBehindBrowser()
        }

        browsers.adopt(manager, for: session.id)
        sessionIdsStartedThisLaunch.insert(session.id)
        setStatus(.running, for: session.id)
        if activate {
            noteSelectionCause(.newTab, for: session.id)
            activeSessionId = session.id
            isHistoryPresented = false
            lastActiveSessionPerProject[session.projectId] = session.id
        }
        // Stamp creation as activity so the project surfaces in `.recent`
        // right away (browser sessions don't emit terminal output events).
        // isOutput: true — browser sessions never fire `lastOutputSubject` at
        // all, so without this `lastOutputAt` would stay nil for the
        // session's entire life while focus kept moving `lastActiveAt`; the
        // row's `displayTimestamp` would then read stale/nil forever instead
        // of tracking real recency. Also covers browser relaunch reusing a
        // stale persisted `lastOutputAt` — same reasoning as the terminal
        // creation site above.
        sessionStore.recordActivity(
            sessionId: session.id,
            projectId: session.projectId,
            isOutput: true
        )

        let presentation = BrowserPlacement.presentation(for: route)
        sessionStore.setBrowserPresentation(id: session.id, presentation: presentation)
        // An agent's browser (`activate: false`) is shown by the caller once
        // it is paired, and only if its terminal is the active session.
        if activate {
            showBrowserInContainer(manager, presentation: presentation)
        }

        // Sidebar smart-sections (plan unit 4): browser-session creation is a
        // structural change too — release any held freeze snapshot.
        sessionStore.releaseSnapshot()
        return true
    }

    /// The composer's `browser <target>`: a standalone, full-canvas browser
    /// in `project` (what Cmd+T > Browser makes), loaded with `target`, or
    /// blank when nil. A path is served over loopback by a
    /// `LocalContentServer` that lives as long as the browser.
    @discardableResult
    func openComposerBrowser(in project: Project, target: BrowserControl.Target?) -> Bool {
        var server: LocalContentServer?
        var startURL = Self.defaultBrowserStartURL
        switch target {
        case nil:
            break
        case .url(let value):
            guard CEFBrowserView.isAllowedURL(value) else { return false }
            startURL = value
        case .path(let path):
            guard case .success(let plan) = LocalContentServer.plan(for: path) else { return false }
            let candidate = LocalContentServer(root: plan.root)
            guard candidate.start() != nil else { return false }
            server = candidate
            startURL = candidate.url(for: plan.entry)
        }
        let store = sessionStore
        let name = "\(AgentTemplate.browser.name) \(store.sessions(for: project.id).count + 1)"
        let session = store.addSession(name: name, templateId: AgentTemplate.browser.id, projectId: project.id)
        guard createBrowserSession(session: session, template: .browser, project: project, startURL: startURL, route: .composer) else {
            store.removeSession(id: session.id)
            server?.stop()
            return false
        }
        if let server { browsers.contentServers[session.id] = [server] }
        return true
    }

    /// A new browser's first page; the fixture's placeholder in a capture run.
    nonisolated static var defaultBrowserStartURL: String {
        CaptureFixture.isActive ? CaptureFixture.browserStartURL : "https://www.google.com"
    }

    /// The store session records live in. `.shared` in production; a test's
    /// isolated store when one is injected, so tests never write
    /// `workspace.json`.
    private var sessionStore: WorkspaceStore {
        #if DEBUG
        agentKindLookupStoreForTesting ?? .shared
        #else
        .shared
        #endif
    }

    /// Opens a new tab in `manager`'s browser (`BrowserSessionHost.addTab`).
    @discardableResult
    func addBrowserTab(to manager: BrowserTabManager, url: String = "about:blank", select: Bool = true) -> BrowserTabManager.Tab? {
        browsers.addTab(to: manager, url: url, select: select)
    }

    /// A browser tab closed from outside the app (an agent, or the page
    /// itself). Closes just that tab; if it was the browser's last tab the
    /// whole browser session goes, with no confirmation, since the app did not
    /// start the close and there is nobody to ask. Terminals and the window
    /// are untouched either way.
    func closeBrowserTab(sessionId: UUID, tabId: UUID) {
        guard let manager = browserManagers[sessionId] else { return }
        guard manager.tabCount > 1 else {
            closeSession(id: sessionId)
            return
        }
        manager.closeTab(id: tabId)
        if shownBrowserSessionId == sessionId {
            // Same browser, one tab fewer: it stays where it is.
            let current = (containerView as? WorkspaceViewContainer)?.browserPresentation
            showBrowserInContainer(manager, presentation: current ?? shownBrowserPresentation ?? .split)
        }
    }

    /// Whether `id` is a live terminal session in this window.
    func ownsTerminalSession(_ id: UUID) -> Bool {
        terminals.trees[id] != nil
    }

    /// The browser `gt browser open` just opened or navigated.
    struct AgentBrowserOpened {
        let manager: BrowserTabManager
        let browserId: UUID
        /// The browser's name in the sidebar ("Browser 2").
        let name: String
        /// Whether it is on screen now. False when the requesting terminal is
        /// not the active session: the browser waits until that terminal is
        /// selected.
        let shown: Bool
    }

    enum AgentBrowserOpenOutcome {
        case opened(AgentBrowserOpened)
        case failed(BrowserAgentHTTP.Response)
    }

    /// `gt browser open <target>` from the terminal `sessionId`: opens (or
    /// navigates) the browser paired with that terminal and shows it beside
    /// the terminal. Both build configurations use this; what each replies
    /// with is up to the caller.
    ///
    /// It never moves the user: the new browser is not selected, and the
    /// terminal keeps focus. A path target is served over loopback by a
    /// `LocalContentServer` that lives as long as the browser; a folder that
    /// browser already serves is reused. `newTab` opens it in a new
    /// background tab instead of the current one.
    func openAgentBrowserTarget(sessionId: UUID, target: AgentBrowserTarget, newTab: Bool = false) -> AgentBrowserOpenOutcome {
        var server: LocalContentServer?
        let url: String
        switch target {
        case .url(let value):
            guard CEFBrowserView.isAllowedURL(value) else {
                return .failed(.json(400, ["error": "only http, https and about: URLs can be opened"]))
            }
            url = value
        case .path(let path):
            guard path.hasPrefix("/") else {
                return .failed(.json(400, ["error": "the path must be absolute"]))
            }
            let plan: LocalContentServer.Plan
            switch LocalContentServer.plan(for: path) {
            case .success(let planned): plan = planned
            case .failure(.missing): return .failed(.json(404, ["error": "no such file or directory: \(path)"]))
            case .failure(let refusal): return .failed(.json(403, ["error": refusal.message]))
            }
            let root = plan.root.resolvingSymlinksInPath().standardizedFileURL
            if let running = pairedBrowserByTerminal[sessionId].flatMap({ browsers.contentServers[$0] })?.first(where: { $0.root == root }) {
                url = running.url(for: plan.entry)
            } else {
                let candidate = LocalContentServer(root: plan.root)
                guard candidate.start() != nil else {
                    return .failed(.json(503, ["error": "could not start the local file server"]))
                }
                server = candidate
                url = candidate.url(for: plan.entry)
            }
        }
        guard ownsTerminalSession(sessionId) else {
            server?.stop()
            return .failed(.json(404, ["error": "no such terminal session"]))
        }

        let manager: BrowserTabManager
        let browserId: UUID
        if let pairedId = pairedBrowserByTerminal[sessionId],
           let existing = browserManagers[pairedId],
           let view = existing.activeBrowserView as? CEFBrowserView {
            if newTab {
                guard addBrowserTab(to: existing, url: url, select: false) != nil else {
                    server?.stop()
                    return .failed(.json(503, ["error": "the browser could not start"]))
                }
            } else {
                view.loadURL(url)
            }
            manager = existing
            browserId = pairedId
        } else {
            guard let record = sessionStore.sessions.first(where: { $0.id == sessionId }),
                  let project = sessionStore.projects.first(where: { $0.id == record.projectId })
            else {
                server?.stop()
                return .failed(.json(404, ["error": "the terminal session has no project"]))
            }
            let name = "\(AgentTemplate.browser.name) \(sessionStore.sessions(for: project.id).count + 1)"
            let session = sessionStore.addSession(name: name, templateId: AgentTemplate.browser.id, projectId: project.id)
            guard createBrowserSession(session: session, template: .browser, project: project, startURL: url, activate: false, route: .agentOpen),
                  let created = browserManagers[session.id]
            else {
                sessionStore.removeSession(id: session.id)
                server?.stop()
                return .failed(.json(503, ["error": "the browser could not start"]))
            }
            pairedBrowserByTerminal[sessionId] = session.id
            // The pairing is runtime-only, so a reopened browser would come
            // back as a stray second row: its terminal's reopen is the thread.
            sessionStore.setSessionOpen(id: session.id, isOpen: false)
            manager = created
            browserId = session.id
            NSLog("[BrowserAgent] opened browser session %@ for terminal %@", session.id.uuidString, sessionId.uuidString)
        }
        canvases[sessionId] = canvases[sessionId].revealingBrowser
        syncBrowserPanelToActiveSession()
        if let server { browsers.contentServers[browserId, default: []].append(server) }
        let shownName = sessionStore.sessions.first(where: { $0.id == browserId })?.name ?? AgentTemplate.browser.name
        return .opened(AgentBrowserOpened(
            manager: manager, browserId: browserId, name: shownName,
            shown: shownBrowserSessionId == browserId
        ))
    }

    /// Cmd+B and the globe button on a selected terminal: shows that
    /// thread's paired browser, the one `gt browser open` and Cmd-click use,
    /// making a blank one the first time. Never adds a second row for a
    /// thread. Returns false when the selection is not a terminal, so the
    /// caller keeps its own path.
    func showPairedBrowserForActiveTerminal() -> Bool {
        guard let id = activeSessionId, ownsTerminalSession(id) else { return false }
        if hasPairedBrowser(id) {
            setCanvas(canvases[id].revealingBrowser, for: id)
        } else {
            if case .failed(let response) = openAgentBrowserTarget(sessionId: id, target: .url(Self.defaultBrowserStartURL)) {
                NSLog("[Browser] Cmd+B could not open the thread's browser: %@", String(describing: response))
            }
        }
        return true
    }

    /// A link clicked in the terminal `sessionId` (`LinkRouting`). In front,
    /// it loads in the thread's browser and the page takes the keys; behind,
    /// it loads in a new tab and the terminal keeps them. Either way the
    /// browser is shown beside the terminal. False when it did not open.
    func openClickedLink(_ open: LinkRouting.Open, sessionId: UUID) -> Bool {
        guard case .opened(let opened) = openAgentBrowserTarget(
            sessionId: sessionId, target: open.target, newTab: open.placement == .background)
        else { return false }
        if open.placement == .foreground, opened.shown, let page = opened.manager.activeBrowserView {
            page.window?.makeFirstResponder(page)
        }
        return true
    }

    /// The panel animates open; CEF needs real width before it can render.
    private func waitForBrowserPanelWidth() async {
        if let container = containerView as? WorkspaceViewContainer {
            for _ in 0..<20 where container.browserPanelWidth <= 0 {
                try? await _Concurrency.Task.sleep(for: .milliseconds(50))
            }
        }
    }

    /// `gt browser open` as the Release app answers it: opens the browser
    /// beside the terminal and says which one it is. No page control is
    /// offered, so there is nothing to wait for beyond the panel.
    func openBrowserBesideTerminal(sessionId: UUID, target: AgentBrowserTarget) async -> BrowserAgentHTTP.Response {
        switch openAgentBrowserTarget(sessionId: sessionId, target: target) {
        case .failed(let response):
            return response
        case .opened(let opened):
            if opened.shown { await waitForBrowserPanelWidth() }
            return .json(200, ["browser": opened.name, "shown": opened.shown])
        }
    }

    #if DEBUG
    /// `gt browser open <url>` as the Debug app answers it: the same open as
    /// above, then how to attach a CDP client to the page. Replies once the
    /// panel is on screen and the browser has a DevTools target id.
    func openAgentBrowser(
        sessionId: UUID,
        url: String,
        targetTimeout: TimeInterval = 10
    ) async -> BrowserAgentHTTP.Response {
        await openAgentBrowser(sessionId: sessionId, target: .url(url), targetTimeout: targetTimeout)
    }

    func openAgentBrowser(
        sessionId: UUID,
        target: AgentBrowserTarget,
        targetTimeout: TimeInterval = 10
    ) async -> BrowserAgentHTTP.Response {
        let manager: BrowserTabManager
        switch openAgentBrowserTarget(sessionId: sessionId, target: target) {
        case .failed(let response):
            return response
        case .opened(let opened):
            manager = opened.manager
            if opened.shown {
                await waitForBrowserPanelWidth()
            } else {
                // Not on screen, but CEF only makes the page once it is in a
                // window: host it hidden so it still reports a target.
                (containerView as? WorkspaceViewContainer)?.hostBrowserHidden(manager)
            }
        }

        guard let view = manager.activeBrowserView as? CEFBrowserView else {
            return .json(503, ["error": "the browser could not start"])
        }
        let targetId: String? = await withCheckedContinuation { continuation in
            view.fetchDevToolsTargetId(withTimeout: targetTimeout) { continuation.resume(returning: $0) }
        }
        let gateway = BrowserAgentGateway.shared
        guard let targetId, let endpoint = gateway.endpoint,
              let port = gateway.routePort(forPath: "/devtools/page/\(targetId)")
        else {
            return .json(504, ["error": "the browser did not report its DevTools target"])
        }
        if let browserId = browsers.sessionId(of: manager) {
            browsers.devToolsTargets[browserId] = targetId
        }
        return .json(200, [
            "endpoint": endpoint,
            "targetId": targetId,
            "wsUrl": "ws://127.0.0.1:\(port)/devtools/page/\(targetId)",
        ])
    }
    #endif

    /// Whether a session is a browser session (not a terminal session).
    func isSessionBrowser(_ id: UUID) -> Bool {
        browserManagers[id] != nil
    }

    /// Returns the bridge for a given browser tab manager, if one exists.
    func bridge(for manager: BrowserTabManager) -> BrowserSessionBridge? {
        browsers.bridge(for: manager)
    }

    /// Show the given browser manager's content in the workspace container,
    /// placed as `BrowserPlacement` decides for `route`.
    private func showBrowserInContainer(_ manager: BrowserTabManager, route: BrowserEntryRoute) {
        showBrowserInContainer(manager, presentation: BrowserPlacement.presentation(for: route))
    }

    private func showBrowserInContainer(_ manager: BrowserTabManager, presentation: BrowserPresentation) {
        shownBrowserSessionId = browsers.sessionId(of: manager)
        shownBrowserPresentation = presentation
        guard let container = containerView as? WorkspaceViewContainer else { return }
        container.showBrowserContent(
            manager,
            bridge: browsers.bridge(for: manager),
            presentation: presentation
        )
    }

    /// The one rule for what the container shows, derived from the active
    /// session: a standalone browser row shows itself; a terminal with a
    /// paired browser (`gt browser open`) shows what it was last showing
    /// (`SessionCanvas`); anything else shows the terminal alone. Call after
    /// every change to `activeSessionId`.
    func syncBrowserPanelToActiveSession() {
        guard let id = activeSessionId else {
            showTerminalInContainer()
            return
        }
        if let manager = browserManagers[id] {
            let made = sessionStore.sessions.first { $0.id == id }?.browserPresentation
            showBrowserInContainer(manager, route: .browserRow(created: made))
        } else if let pairedId = pairedBrowserByTerminal[id], let manager = browserManagers[pairedId] {
            if let presentation = BrowserPresentation(canvases[id]) {
                showBrowserInContainer(manager, presentation: presentation)
            } else {
                showTerminalInContainer()
            }
        } else {
            showTerminalInContainer()
        }
    }

    // MARK: - Notes about a page

    private func pointDelivery(for id: UUID) -> PointDelivery {
        PointDelivery.decide(
            agentPaneCount: terminals.agentPaneCount(of: id),
            paneCount: terminals.paneCount(of: id),
            reported: claudeStateStore.lastReport(for: id)
        )
    }

    /// Whether a note about the page on the canvas would go on the clipboard:
    /// the browser is its own session, or no agent is listening beside it.
    var pointNotesAreCopied: Bool {
        guard let id = activeThreadWithBrowser else { return true }
        return pointDelivery(for: id) == .copy
    }

    /// Gives `note` to the thread's agent, or puts it on the clipboard when
    /// the user was told it would go there. `done` gets why it went nowhere,
    /// or somewhere else, in the user's words; nil when it went as they
    /// expect.
    func deliver(
        _ note: PointNote, frames: [PointRecorder.Frame], toThread id: UUID?, copies: Bool,
        done: @escaping (String?) -> Void
    ) {
        guard let clip = note.clip else {
            return deliver(note.message(), toThread: id, copies: copies, done: done)
        }
        Task {
            let pictures = await Task.detached { PointClipSheet.write(frames, for: clip) }.value
            deliver(note.message(pictures: pictures), toThread: id, copies: copies, done: done)
        }
    }

    private func deliver(_ message: String, toThread id: UUID?, copies: Bool, done: @escaping (String?) -> Void) {
        func copy() {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(message, forType: .string)
        }
        guard !copies, let id else {
            copy()
            return done(nil)
        }
        switch pointDelivery(for: id) {
        case .answerFirst:
            copy()
            return done("Claude may be waiting for your answer in the terminal, so this is on your clipboard.")
        case .type(let submit):
            let typed = terminals.type(message, atAgentOf: id, submit: submit) { [weak self] in
                self?.pointDelivery(for: id) == .type(submit: true)
            } done: { pressedReturn in
                done(pressedReturn ? nil : "It’s typed in the terminal. Press Return there to send it.")
            }
            if typed { return }
        case .copy:
            break
        }
        copy()
        done("There isn’t one Claude to send this to in the terminal now, so it’s on your clipboard.")
    }

    // MARK: - A thread's canvas

    /// Whether the terminal thread `id` has a browser.
    private func hasPairedBrowser(_ id: UUID) -> Bool {
        pairedBrowserByTerminal[id].map(isSessionBrowser) ?? false
    }

    /// What the thread `id` shows. Its terminal alone until it has a browser.
    func canvas(for id: UUID) -> SessionCanvas {
        hasPairedBrowser(id) ? canvases[id] : .terminal
    }

    /// The selected session, when it is a terminal thread with a browser and
    /// so has a canvas to change. Nil for a browser that is its own session.
    var activeThreadWithBrowser: UUID? {
        activeSessionId.flatMap { hasPairedBrowser($0) ? $0 : nil }
    }

    /// Puts `canvas` up for the thread `id`, now if it is selected and when
    /// it next is otherwise. A browser that takes the whole canvas takes it
    /// from History too, and takes the keys; the container hands them back
    /// when it leaves.
    func setCanvas(_ canvas: SessionCanvas, for id: UUID) {
        guard hasPairedBrowser(id) else { return }
        canvases[id] = canvas
        guard id == activeSessionId else { return }
        if canvas == .browser, isHistoryPresented { isHistoryPresented = false }
        syncBrowserPanelToActiveSession()
        if canvas == .browser {
            (containerView as? WorkspaceViewContainer)?.focusBrowserPage()
        }
    }

    /// Selects the thread `id` with its terminal on the canvas ("Answer in
    /// terminal", Cmd+B on a browser of its own): a browser filling the
    /// thread's canvas moves beside it.
    func focusTerminal(id: UUID) {
        if canvas(for: id) == .browser { canvases[id] = .both }
        focusSession(id: id)
    }

    /// Puts the selected thread's terminal in its card, and the keys in the
    /// view its canvas shows: never in a terminal its browser covers.
    private func presentTerminal(_ tree: TerminalSessionHost.Tree, of id: UUID) {
        let browserHasCanvas = canvas(for: id) == .browser
        terminals.show(tree, takingKeys: !browserHasCanvas)
        if browserHasCanvas {
            (containerView as? WorkspaceViewContainer)?.focusBrowserPage()
        }
    }

    /// Restore the terminal display in the workspace container.
    private func showTerminalInContainer() {
        shownBrowserSessionId = nil
        shownBrowserPresentation = nil
        guard let container = containerView as? WorkspaceViewContainer else { return }
        container.showTerminalContent()
    }

    /// The browser session whose tabs the side panel is showing, if any. Not
    /// always `activeSessionId`: a browser an agent opened stays up beside its
    /// terminal while the terminal is the selected session.
    private(set) var shownBrowserSessionId: UUID?

    /// Where the coordinator last put that browser; nil with no browser up.
    private(set) var shownBrowserPresentation: BrowserPresentation?

    /// Terminal session → the browser an agent opened for it (`gt browser
    /// open`). Runtime only, never persisted: it resets on relaunch with the
    /// browser itself. Focusing the terminal keeps its paired browser beside
    /// it instead of collapsing the panel.
    @Published private(set) var pairedBrowserByTerminal: [UUID: UUID] = [:]

    #if DEBUG
    /// DevTools targets an agent is attached to through the gateway right
    /// now (`BrowserAgentAttachments.drivenTargets`).
    @Published private(set) var agentAttachedTargets: Set<String> = []

    /// The gateway's attached targets changed.
    func agentAttachmentsChanged(_ targets: Set<String>) {
        guard targets != agentAttachedTargets else { return }
        agentAttachedTargets = targets
    }

    /// The terminal whose agent drives `browserId`: its paired terminal,
    /// while a gateway client is attached to the browser's page. Nil when no
    /// client is attached, or the browser has no paired terminal to name.
    func agentDriver(ofBrowser browserId: UUID) -> AgentSession? {
        guard let target = browsers.devToolsTargets[browserId], agentAttachedTargets.contains(target),
              let terminal = pairedBrowserByTerminal.first(where: { $0.value == browserId })?.key
        else { return nil }
        return sessionStore.sessions.first { $0.id == terminal }
    }
    #endif

    // MARK: - Session Switching

    /// Switch the terminal area to show a specific session.
    ///
    /// Snapshots the current session's tree (preserving splits) before switching.
    /// This is the "vertical tab" behavior — clicking a session in the sidebar
    /// replaces the terminal content with the target session's full split tree.
    func focusSession(id: UUID) {
        defer { sidebarItemActivated.send() }
        // A selection that actually shows something replaces the history
        // browser (`isHistoryPresented = false` below, on each success path).
        // A session with nothing to show (e.g. a closed pinned row) leaves
        // History open and selected rather than selecting nothing.

        // Browser session path.
        if let manager = browserManagers[id] {
            isHistoryPresented = false
            terminals.snapshotActiveTree()
            noteTerminalBehindBrowser()
            activeSessionId = id
            let record = sessionStore.sessions.first { $0.id == id }
            syncBrowserPanelToActiveSession()
            if let session = record {
                lastActiveSessionPerProject[session.projectId] = id
                // Focus counts as a touch — refresh activity so the project
                // stays in `.recent`/`.activeNow` instead of demoting to `.all`.
                sessionStore.recordActivity(
                    sessionId: id,
                    projectId: session.projectId
                )
            }
            return
        }

        guard let tree = terminals.trees[id] else { return }

        isHistoryPresented = false

        // Snapshot the outgoing session's tree first.
        terminals.snapshotActiveTree()

        activeSessionId = id
        syncBrowserPanelToActiveSession()
        presentTerminal(tree, of: id)

        // Record this session as the last active one for its project.
        if let session = sessionStore.sessions.first(where: { $0.id == id }) {
            lastActiveSessionPerProject[session.projectId] = id
            // Focus counts as a touch — refresh activity so the project stays
            // in `.recent`/`.activeNow` instead of demoting to `.all`.
            sessionStore.recordActivity(
                sessionId: id,
                projectId: session.projectId
            )
        }
    }

    /// The terminal the canvas showed before a browser took the selection:
    /// the one still in the terminal card under a full-canvas browser.
    private var terminalBehindBrowserId: UUID?

    /// Call before the selection moves to a browser.
    private func noteTerminalBehindBrowser() {
        if let current = activeSessionId, ownsTerminalSession(current) {
            terminalBehindBrowserId = current
        }
    }

    /// "Toggle Browser" (Cmd+B) on a full-canvas browser. The browser is the
    /// selected session, so hiding it selects a terminal, which takes the
    /// canvas: the one the browser covered, else the most recently active
    /// running terminal, the browser's own project first. Returns false,
    /// leaving the browser up, when there is no terminal to show.
    @discardableResult
    func selectTerminalBehindActiveBrowser() -> Bool {
        guard let browserId = activeSessionId, browserManagers[browserId] != nil else { return false }
        let records = sessionStore.sessions
        func lastActive(_ id: UUID) -> Date {
            records.first { $0.id == id }?.lastActiveAt ?? .distantPast
        }
        let projectId = records.first { $0.id == browserId }?.projectId
        let running = terminals.trees.keys.filter { statuses[$0] == .running }
        let covered = terminalBehindBrowserId.flatMap { ownsTerminalSession($0) ? $0 : nil }
        let next = covered
            ?? running
                .filter { id in records.first { $0.id == id }?.projectId == projectId }
                .max { lastActive($0) < lastActive($1) }
            ?? running.max { lastActive($0) < lastActive($1) }
        guard let next else { return false }
        focusTerminal(id: next)
        return true
    }

    /// Task-row-click entry point: focus the project's last-active session if
    /// one exists, otherwise spawn a fresh shell session rooted at `rootPath`.
    ///
    /// Resolution order:
    ///   1. If a `Project` already exists in `WorkspaceStore` with `name`,
    ///      reuse it (its `rootPath` wins — don't clobber the user's setup).
    ///   2. Otherwise auto-register a new, unpinned `Project(name:, rootPath:)`
    ///      — this is a background registration, not an explicit "add
    ///      project" action, so it must not force the pinned section.
    ///   3. If that project already has a live session, focus it (same path as
    ///      `focusLastSession(forProject:)`).
    ///   4. Else spawn a new Shell session via `createQuickSession`. The
    ///      spawn is async — fire and forget. The terminal area flips to the
    ///      new session when GhosttyKit finishes initializing (~500ms cold).
    ///
    /// Silently no-ops on the spawn path if no shell template is available
    /// (shouldn't happen — `AgentTemplate.shell` ships as a default).
    ///
    /// The `.ghostties/tasks/*.md` file is opened by the caller
    /// (`TaskRowView.handleTap`) before we get here; this method owns only
    /// the terminal side of "click = start working".
    ///
    /// `templateName` (optional) is matched case-insensitively against
    /// `WorkspaceStore.templates[*].name`. Unresolved names log to stderr
    /// and fall back to the project default / built-in Shell.
    func startOrFocusSession(
        forProjectNamed name: String,
        rootPath: String,
        templateName: String? = nil,
        sourceTaskId: String? = nil,
        sourceTaskFilePath: String? = nil,
        extraEnvironment: [String: String] = [:],
        forceSpawn: Bool = false
    ) {
        let store = WorkspaceStore.shared

        // 1/2. Resolve or register the project. `addProject(at:)` handles
        // duplicate-path detection without clobbering an existing record's
        // `rootPath` or ghost character.
        let project: Project = {
            if let existing = store.projects.first(where: { $0.name == name }) {
                return existing
            }
            // Auto-register unpinned — this is a background/implicit
            // registration, not an explicit user "add project" action, so it
            // must not force the project into the pinned sidebar section.
            // `addProject(at:)` does the standardization.
            let url = URL(fileURLWithPath: rootPath, isDirectory: true)
            store.addProject(at: url)
            // Re-fetch by path (name may diverge — URL.lastPathComponent
            // becomes the display name on fresh register).
            let stdPath = url.standardizedFileURL.path
            return store.projects.first(where: { $0.rootPath == stdPath })
                ?? store.projects.last!   // addProject guarantees at least one match
        }()

        // 3. Focus the existing live session if there is one — unless the caller
        //    explicitly wants a fresh spawn (e.g. task row click always creates a
        //    new Claude session rather than recycling an existing shell).
        if !forceSpawn {
            if let lastId = lastActiveSessionPerProject[project.id],
               hasLiveSurface(id: lastId) {
                focusSession(id: lastId)
                return
            }
            let projectSessions = store.sessions(for: project.id)
            if let running = projectSessions.first(where: { hasLiveSurface(id: $0.id) }) {
                focusSession(id: running.id)
                return
            }
        }

        // 4. No live session — resolve template, then spawn.
        //    Resolution chain:
        //      a. explicit `templateName` arg (from task frontmatter or user pref)
        //      b. project.defaultTemplateId
        //      c. built-in Shell
        //    If (a) is non-nil but no match is found, log and fall through to (b)/(c).
        let fallbackTemplate: AgentTemplate? = {
            if let defaultId = project.defaultTemplateId,
               let t = store.templates.first(where: { $0.id == defaultId }) {
                return t
            }
            return store.templates.first(where: { $0.id == AgentTemplate.shell.id })
                ?? store.templates.first(where: { $0.kind == .shell })
        }()

        let resolvedTemplate: AgentTemplate? = {
            guard let requested = templateName?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !requested.isEmpty else {
                return fallbackTemplate
            }
            let needle = requested.lowercased()
            if let match = store.templates.first(where: {
                $0.name.lowercased() == needle
            }) {
                return match
            }
            // A retired built-in's name (a task saved with
            // `template: Orchestrator`) starts its replacement.
            if let replacement = AgentTemplate.replacement(forRetiredName: requested) {
                return store.templates.first(where: { $0.id == replacement.id }) ?? replacement
            }
            FileHandle.standardError.write(Data(
                "⚠️ Ghostties: template '\(requested)' not found; falling back to default\n".utf8
            ))
            return fallbackTemplate
        }()

        guard let template = resolvedTemplate else { return }

        _Concurrency.Task { @MainActor in
            await self.createQuickSession(
                for: project,
                template: template,
                sourceTaskId: sourceTaskId,
                sourceTaskFilePath: sourceTaskFilePath,
                extraEnvironment: extraEnvironment
            )
        }
    }

    /// Focus the last active session for a given project, or the first running session if none.
    ///
    /// Called when the user clicks a project in the icon rail to auto-switch the terminal
    /// to the most recently used session in that project.
    func focusLastSession(forProject projectId: UUID) {
        // Try the remembered session first.
        if let lastId = lastActiveSessionPerProject[projectId],
           hasLiveSurface(id: lastId) {
            focusSession(id: lastId)
            return
        }

        // Fall back to the first running session in this project.
        let projectSessions = WorkspaceStore.shared.sessions(for: projectId)
        if let running = projectSessions.first(where: { hasLiveSurface(id: $0.id) }) {
            focusSession(id: running.id)
        }
    }

    // MARK: - Lifecycle

    /// Check if a session has a live surface.
    func isRunning(id: UUID) -> Bool {
        hasLiveSurface(id: id) && statuses[id] == .running
    }

    /// Whether a session has a live view, a terminal or a browser, regardless
    /// of its running/completed/exited/killed status. Broader than `isRunning`
    /// on purpose — used for Cmd+Shift+[/] session cycling so the list matches
    /// what the sidebar actually shows (browser-tab mental model), not just
    /// currently-running processes. Do not use in place of `isRunning`; other
    /// call sites depend on its stricter running-only semantics.
    func hasLiveSurface(id: UUID) -> Bool {
        ownsTerminalSession(id) || isSessionBrowser(id)
    }

    /// Whether any session in this window still has a view.
    private var hasAnyLiveSurface: Bool {
        !terminals.trees.isEmpty || !browserManagers.isEmpty
    }

    /// The surface an inline Approve/Deny names as its target, or nil when
    /// there is no single one to name (`TerminalSessionHost`).
    func approvalSurfaceId(forSession id: UUID) -> UUID? {
        terminals.approvalSurfaceId(for: id)
    }

    /// Whether the session has more than one pane, so an inline answer has no
    /// single surface to go to.
    func isSplit(session id: UUID) -> Bool {
        terminals.isSplit(id)
    }

    /// What a sidebar row passes to `SessionRowPrompt.make`: false for a split
    /// session, whose row then offers "Answer in terminal".
    func canAnswerInline(session id: UUID) -> Bool {
        !isSplit(session: id)
    }

    /// Sends an Approve/Deny answer to the one surface with this id. Returns
    /// whether the keys reached a live surface.
    func sendApproval(_ decision: ApprovalDecision, toSurface surfaceId: UUID) -> Bool {
        terminals.sendApproval(decision, toSurface: surfaceId)
    }

    /// Focuses the next/previous session in `sessions` relative to
    /// `activeSessionId`, wrapping at both ends. No-ops (returns `nil`, no
    /// beep, no crash) when `sessions` is empty. Shared by
    /// `WorkspaceSidebarView` (Projects + Sessions tabs) and `TaskSidebarView`
    /// (task-first mode) so Cmd+Shift+[/] cycles the active terminal
    /// identically in all three sidebar views.
    func focusAdjacentLiveSession(offset: Int, in sessions: [AgentSession]) -> AgentSession? {
        guard !sessions.isEmpty else { return nil }

        guard let currentId = activeSessionId.map({ PairedBrowserRows.rowId(for: $0, pairedBrowsers: pairedBrowserByTerminal) }),
              let currentIndex = sessions.firstIndex(where: { $0.id == currentId }) else {
            let target = offset > 0 ? sessions[0] : sessions[sessions.count - 1]
            focusSession(id: target.id)
            return target
        }

        let newIndex = (currentIndex + offset + sessions.count) % sessions.count
        let target = sessions[newIndex]
        focusSession(id: target.id)
        return target
    }

    /// Close a session's surface tree. All processes in the tree are terminated.
    func closeSession(id: UUID) {
        // Browser session path.
        if isSessionBrowser(id) {
            let closingProjectId = sessionRecordStore.sessions.first { $0.id == id }?.projectId
            browsers.close(id)
            let pairedTerminal = PairedBrowserRows.rowId(for: id, pairedBrowsers: pairedBrowserByTerminal)
            pairedBrowserByTerminal = pairedBrowserByTerminal.filter { $0.value != id }
            canvases.forget(pairedTerminal)
            setStatus(.killed, for: id)
            #if DEBUG
            NSLog("[BrowserAgent] closed browser session %@", id.uuidString)
            #endif
            if activeSessionId == id {
                switchAfterClosingActiveBrowser(projectId: closingProjectId, pairedTerminal: pairedTerminal == id ? nil : pairedTerminal)
            } else if shownBrowserSessionId == id {
                // The shown browser is gone: show what the active session owns.
                syncBrowserPanelToActiveSession()
            }
            return
        }

        // Remove from our tracking first, then close surfaces via the controller.
        guard let tree = terminals.remove(id) else { return }
        outputSubscriptions.removeValue(forKey: id)
        cancelTerminalSync(for: id)
        setStatus(.killed, for: id)
        gcDraftIfPresent(for: id)
        Self.removeLauncherScript(for: id)
        closePairedBrowser(ofTerminal: id)

        // If this was the active session, switch to another running session.
        if activeSessionId == id {
            switchToNextSession()
        }

        terminals.closeSurfaces(in: tree)
    }

    /// A paired browser has no sidebar row of its own, so it must not outlive
    /// its terminal: closes it and drops the pairing. No confirmation; the
    /// terminal's own close already asked.
    private func closePairedBrowser(ofTerminal id: UUID) {
        guard let browserId = pairedBrowserByTerminal.removeValue(forKey: id) else { return }
        canvases.forget(id)
        if browserManagers[browserId] != nil {
            closeSession(id: browserId)
        }
    }

    /// "Close Session" — Cmd+W, browser-tab semantics. Confirms via
    /// `NSAlert` (never SwiftUI `confirmationDialog` — see
    /// `BaseTerminalController.closeSurface(_:withConfirmation:)`'s doc
    /// comment for why a Cmd+W handler can't risk a dialog that Cmd+W itself
    /// can dismiss) when the current session is "active" — the same
    /// live/inactive split `RecentsListView` already uses for its
    /// Active/Archive sections (`indicatorState != .inactive`). Closing then
    /// runs through the existing `closeSession(id:)`, which already focuses
    /// a replacement session if one is running. If that leaves this window
    /// with no live session at all, closes the window — browser standard:
    /// closing your last tab closes the window.
    func closeCurrentSessionWithConfirmation() {
        guard let id = activeSessionId else {
            // Nothing to close, and nothing live left in this window — browser
            // convention: ⌘W then closes the window. If live sessions DO exist but
            // none is active, stay a no-op rather than closing out from under them.
            if !hasAnyLiveSurface {
                closeWindow()
            }
            return
        }

        // A browser asks first and closes only itself: the window and every
        // terminal session stay, even when it was the last session.
        if browserManagers[id] != nil {
            stopSessionWithConfirmation(id: id)
            return
        }

        // So does a thread's browser that fills the canvas: Cmd+W never ends
        // an agent the user can't see.
        if canvas(for: id) == .browser, !isHistoryPresented, let browserId = pairedBrowserByTerminal[id] {
            stopSessionWithConfirmation(id: browserId)
            return
        }

        let indicatorState = WorkspaceStore.shared.globalIndicatorStates[id] ?? .inactive
        let isActive = indicatorState != .inactive

        func performClose() {
            closeSession(id: id)
            if !hasAnyLiveSurface {
                closeWindow()
            }
        }

        guard isActive, let window = windowClosing else {
            performClose()
            return
        }

        window.confirmClose(
            messageText: "Close Session?",
            informativeText: "This session is still active. Closing it will stop the running process.",
            confirmButtonTitle: "Close"
        ) {
            performClose()
        }
    }

    /// Stop from the sidebar. A browser session asks first, using the same
    /// sheet as the terminal's close confirmation; terminal sessions stop
    /// immediately, as before. Closing one tab inside the browser never
    /// comes through here, so it never prompts.
    func stopSessionWithConfirmation(id: UUID) {
        guard let manager = browserManagers[id] else {
            closeSession(id: id)
            return
        }
        let count = manager.tabs.count
        let messageText = "Close browser?"
        let tabsClause = count > 1 ? "Its \(count) tabs will close." : "This tab will close."
        let informativeText = "\(tabsClause) Your terminal sessions stay open."
        let proceed: () -> Void = { [weak self] in
            self?.closeSession(id: id)
        }
#if DEBUG
        if let confirmCloseOverrideForTesting {
            confirmCloseOverrideForTesting(messageText, informativeText, proceed)
            return
        }
#endif
        guard let window = windowClosing else {
            closeSession(id: id)
            return
        }
        window.confirmClose(
            messageText: messageText,
            informativeText: informativeText,
            confirmButtonTitle: "Close Browser",
            completion: proceed
        )
    }

    /// Clean up runtime state for a session (after removing from the store).
    func clearRuntime(id: UUID) {
        sessionPopover.model.forget(id)
        terminals.remove(id)
        browsers.forget(id)
        statuses.removeValue(forKey: id)
        outputSubscriptions.removeValue(forKey: id)
        activities.removeValue(forKey: id)
        cancelTerminalSync(for: id)
        WorkspaceStore.shared.removeSessionStatus(id: id)
        WorkspaceStore.shared.removeIndicatorState(id: id)
    }

    // MARK: - Private

    /// The workspace window's close confirmation, found through the view
    /// hierarchy.
    private var windowClosing: (any WorkspaceWindowClosing)? {
        containerView?.window?.windowController as? any WorkspaceWindowClosing
    }

    /// Switch to the next available running session, or show nothing.
    private func switchToNextSession() {
        // Try terminal sessions first.
        if let nextId = terminals.trees.keys.first(where: { statuses[$0] == .running }) {
            activeSessionId = nextId
            syncBrowserPanelToActiveSession()
            if let tree = terminals.trees[nextId] { presentTerminal(tree, of: nextId) }
            return
        }
        // Try browser sessions.
        if let (nextId, _) = browserManagers.first(where: { statuses[$0.key] == .running }) {
            activeSessionId = nextId
            // Selection moved to this browser's row after a close.
            syncBrowserPanelToActiveSession()
            return
        }
        activeSessionId = nil
        syncBrowserPanelToActiveSession()
    }

    /// Where the closed browser's focus goes. Browser-only: terminals keep
    /// `switchToNextSession()`. A running terminal in the same project wins;
    /// otherwise the most recently active running session anywhere; otherwise
    /// nothing.
    /// `pairedTerminal` is the closed browser's own terminal, which wins over
    /// everything; a paired browser is never a candidate (it has no row).
    private func switchAfterClosingActiveBrowser(projectId: UUID?, pairedTerminal: UUID? = nil) {
        let records = sessionRecordStore.sessions
        func isRunning(_ id: UUID) -> Bool {
            statuses[id] == .running && hasLiveSurface(id: id)
        }
        func lastActive(_ id: UUID) -> Date {
            records.first { $0.id == id }?.lastActiveAt ?? .distantPast
        }
        func project(_ id: UUID) -> UUID? {
            records.first { $0.id == id }?.projectId
        }

        let hidden = Set(pairedBrowserByTerminal.values)
        let ownTerminal = pairedTerminal.flatMap { isRunning($0) && ownsTerminalSession($0) ? $0 : nil }
        let sameProjectTerminal = terminals.trees.keys
            .filter { isRunning($0) && project($0) == projectId && projectId != nil }
            .max { lastActive($0) < lastActive($1) }
        let nextId = ownTerminal
            ?? sameProjectTerminal
            ?? Set(terminals.trees.keys).union(browserManagers.keys)
                .filter { isRunning($0) && !hidden.contains($0) }
                .max { lastActive($0) < lastActive($1) }

        guard let nextId else {
            activeSessionId = nil
            syncBrowserPanelToActiveSession()
            return
        }
        activeSessionId = nextId
        syncBrowserPanelToActiveSession()
        if let tree = terminals.trees[nextId] { presentTerminal(tree, of: nextId) }
    }

    /// The store session records are read from. `.shared` in production.
    private var sessionRecordStore: WorkspaceStore {
#if DEBUG
        agentKindLookupStoreForTesting ?? WorkspaceStore.shared
#else
        WorkspaceStore.shared
#endif
    }

    /// Close all sessions belonging to a project. Called before the project is
    /// removed from the store, so that running terminals are properly terminated.
    func closeAllSessions(forProject projectId: UUID) {
        let projectSessions = WorkspaceStore.shared.sessions.filter { $0.projectId == projectId }
        for session in projectSessions {
            if hasLiveSurface(id: session.id) {
                closeSession(id: session.id)
            }
            clearRuntime(id: session.id)
        }
        lastActiveSessionPerProject.removeValue(forKey: projectId)
    }

    /// Observe project removal notifications so we can close running sessions
    /// before the store deletes the project's session records.
    private func observeProjectRemoval() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(projectWillBeRemoved(_:)),
            name: .workspaceProjectWillBeRemoved,
            object: nil
        )
    }

    @objc private func projectWillBeRemoved(_ notification: Notification) {
        guard let projectId = notification.userInfo?["projectId"] as? UUID else { return }
        closeAllSessions(forProject: projectId)
    }

    /// True once the app has committed to terminating (quit, Sparkle update
    /// relaunch, logout). From then on every close is teardown, not the
    /// user closing a thread, so `setStatus` leaves the open marks alone.
    /// `willTerminate` follows `applicationShouldTerminate`, so a cancelled
    /// quit never sets it.
    private(set) var isTearingDown = false

    func beginTeardown() {
        isTearingDown = true
    }

    @objc private func applicationWillTerminate(_ notification: Notification) {
        beginTeardown()
    }

    /// Relaunch, resumed, every thread that was open when the app last went
    /// away, in the background so they don't fight over focus, then select
    /// the one the user last focused (`lastFocusedSessionId`, written on
    /// focus only), else the first when that is unknown or wasn't open. Runs once per
    /// launch (the store hands the list out once), through the same
    /// `relaunch(session:mode:)` the row menu's Resume uses. `relaunch` and
    /// `focus` are injectable for tests.
    func reopenThreadsFromLastRun(
        relaunch: ((AgentSession, RelaunchMode) async -> Void)? = nil,
        focus: ((UUID) -> Void)? = nil
    ) async {
        let sessions = sessionStore.sessionsToReopenAtLaunch()
        let lastFocused = sessionStore.lastFocusedSessionId
        let selected = sessions.first { $0.id == lastFocused } ?? sessions.first
        for session in sessions {
            if let relaunch {
                await relaunch(session, .resume)
            } else {
                await self.relaunch(session: session, mode: .resume, takesFocus: false)
            }
        }
        guard let selected else { return }
        if let focus { focus(selected.id) } else { focusSession(id: selected.id) }
    }

    /// Observe app termination, which closes every session without the user
    /// having closed any.
    private func observeLifecycle() {
        notificationCenter.addObserver(
            self,
            selector: #selector(applicationWillTerminate(_:)),
            name: NSApplication.willTerminateNotification,
            object: nil
        )
    }

    /// The last surface of a terminal session is gone (shell exit or surface
    /// close): drop its runtime state, close its paired browser, and move on
    /// when it was the active session.
    func terminalSurfacesEnded(sessionId: UUID, status: SessionStatus) {
        terminals.remove(sessionId)
        outputSubscriptions.removeValue(forKey: sessionId)
        cancelTerminalSync(for: sessionId)
        setStatus(status, for: sessionId)
        gcDraftIfPresent(for: sessionId)
        closePairedBrowser(ofTerminal: sessionId)
        if activeSessionId == sessionId {
            switchToNextSession()
        }
    }

    /// Session-hybrid GC: if the terminal that just closed has a matching
    /// unpromoted `SessionDraft`, drop it from the sidebar. Promoted drafts
    /// are left alone — the task row that replaced them is what tracks the
    /// ongoing lifecycle.
    private func gcDraftIfPresent(for sessionId: UUID) {
        guard let store = sessionDraftStore else { return }
        store.detachOrRemove(forTerminalSession: sessionId)
    }

    /// Resolve a bare command name to its absolute path using the user's login shell.
    ///
    /// Ghostty launches commands via `/usr/bin/login ... --noprofile --norc`, so the
    /// user's PATH from shell profiles isn't available. This spawns a login shell to
    /// get the full PATH, then searches for the binary. Returns the original command
    /// if resolution fails or the command is already absolute.
    /// Whether `template` launches the Codex CLI — matched by base command
    /// name rather than `template.id == AgentTemplate.codex.id`, so a
    /// user-duplicated or hand-edited Codex template (still `.custom` kind,
    /// still `command: "codex"`) is recognized too.
    nonisolated static func isCodexTemplate(_ template: AgentTemplate) -> Bool {
        guard let command = template.command else { return false }
        let base = command.split(separator: " ").first.map(String.init) ?? command
        return base == "codex"
    }

    nonisolated private static func resolveCommand(_ command: String) -> String {
        guard !command.hasPrefix("/") else { return command }

        // Check cache first.
        resolvedPathsLock.lock()
        let cached = _resolvedPaths[command]
        resolvedPathsLock.unlock()
        if let cached { return cached }

        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path

        // Fast path: check common CLI tool installation directories directly.
        // This avoids spawning a subprocess, which can fail silently in the
        // macOS GUI app context (minimal environment, no TTY).
        let commonPaths = [
            "\(home)/.local/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
        ]
        for dir in commonPaths {
            let candidate = (dir as NSString).appendingPathComponent(command)
            if fm.isExecutableFile(atPath: candidate) {
                resolvedPathsLock.lock()
                _resolvedPaths[command] = candidate
                resolvedPathsLock.unlock()
                return candidate
            }
        }

        // Slow path: spawn a login shell to discover the full PATH.
        // Covers binaries in unusual locations not in the common list above.
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"

        let task = Process()
        task.executableURL = URL(fileURLWithPath: shell)
        task.arguments = ["-l", "-c", "echo $PATH"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice

        do {
            try task.run()
            task.waitUntilExit()
        } catch {
            return command
        }

        guard task.terminationStatus == 0 else { return command }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        guard let pathString = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !pathString.isEmpty else { return command }

        for dir in pathString.split(separator: ":").map(String.init) {
            let candidate = (dir as NSString).appendingPathComponent(command)
            if fm.isExecutableFile(atPath: candidate) {
                resolvedPathsLock.lock()
                _resolvedPaths[command] = candidate
                resolvedPathsLock.unlock()
                return candidate
            }
        }

        return command
    }

    // MARK: - Marketing Capture Fixture

    /// The command every fixture-mode session runs instead of a real shell —
    /// see `CaptureFixture.transcriptScript(forSessionId:)`.
    nonisolated private static func captureFixtureCommand(for sessionId: UUID) -> String {
        CaptureFixture.writeTranscriptScript(
            id: sessionId.uuidString, script: CaptureFixture.transcriptScript(forSessionId: sessionId))
    }

    // MARK: - Launcher Script Lifecycle

    /// `~/.ghostties/cache/launchers` — per-session wrapper scripts written by
    /// `createSession`. Each one leaks its session's task context (banner text,
    /// command line) to anything that can read the directory, so scripts must
    /// not accumulate indefinitely.
    nonisolated static var launcherScriptDir: String {
        ("~/.ghostties/cache/launchers" as NSString).expandingTildeInPath
    }

    /// Delete a single session's launcher script at teardown. A no-op if the
    /// session never got one (e.g. plain shell templates with no `command`,
    /// which never go through the launcher-script path at all).
    nonisolated static func removeLauncherScript(for sessionId: UUID) {
        let path = (launcherScriptDir as NSString).appendingPathComponent("\(sessionId.uuidString).sh")
        try? FileManager.default.removeItem(atPath: path)
    }

    /// Builds the wrapper script content for a spawned agent session: prints
    /// the banner (if any), runs `command` in the foreground, then `exec`s a
    /// fresh login shell. The resolved command is deliberately NOT the
    /// script's final `exec`'d process — when it exits, the script keeps
    /// running and drops into a normal interactive prompt, so the terminal
    /// surface survives the agent exiting instead of closing with it.
    nonisolated static func launcherScript(command: String, banner: String?) -> String {
        let bannerLines: String = {
            guard let banner else { return "" }
            // Spawn banner: first output line confirms task context before
            // the agent starts. Uses env vars set in
            // config.environmentVariables so they're already in scope.
            let spawnBannerEcho = #"echo "task: $GHOSTTIES_TASK_ID · file: $GHOSTTIES_TASK_FILE · cwd: $(pwd)""#
            return "\(banner)\n\(spawnBannerEcho)\n"
        }()
        return "#!/bin/zsh -l\n. ~/.zshrc 2>/dev/null\n\(bannerLines)\(command)\nexec /bin/zsh -l\n"
    }

    /// The browser gateway's endpoint and token for a new terminal's
    /// environment, or nil in Release builds (which have no gateway).
    private static func browserControlForSpawn() -> (endpoint: String, token: String)? {
        #if DEBUG
        guard let endpoint = BrowserAgentGateway.shared.endpoint else { return nil }
        return (endpoint, BrowserAgentGateway.shared.token)
        #else
        return nil
        #endif
    }

    /// The `gt browser open` endpoint and token for a new terminal's
    /// environment: Release builds only (Debug terminals get the gateway's).
    private static func openControlForSpawn() -> (endpoint: String, token: String)? {
        #if DEBUG
        return nil
        #else
        guard let endpoint = BrowserOpenEndpoint.shared.endpoint else { return nil }
        return (endpoint, BrowserOpenEndpoint.shared.token)
        #endif
    }

    /// Assemble the environment for a spawned session: the template's own
    /// vars, the task-context overlays, the `GHOSTTIES_SESSION_ID` stamp
    /// (every template, including plain shell), and finally any per-call
    /// overrides so a caller can still win.
    nonisolated static func spawnEnvironment(
        template: AgentTemplate,
        taskFilePath: String?,
        taskId: String?,
        extra: [String: String],
        sessionId: UUID,
        browserControl: (endpoint: String, token: String)? = nil,
        openControl: (endpoint: String, token: String)? = nil
    ) -> [String: String] {
        var result = template.environmentVariables
        if let taskFilePath {
            result["GHOSTTIES_TASK_FILE"] = taskFilePath
        }
        if let taskId {
            result["GHOSTTIES_TASK_ID"] = taskId
        }
        result["GHOSTTIES_SESSION_ID"] = sessionId.uuidString
        // Where `gt browser open` finds the app's browser gateway. Only
        // present when the gateway is running (Debug builds).
        if let browserControl {
            result["GHOSTTIES_CDP_ENDPOINT"] = browserControl.endpoint
            result["GHOSTTIES_BROWSER_TOKEN"] = browserControl.token
        }
        // Where `gt browser open` finds the Release app's open endpoint.
        if let openControl {
            result["GHOSTTIES_OPEN_ENDPOINT"] = openControl.endpoint
            result["GHOSTTIES_OPEN_TOKEN"] = openControl.token
        }
        // Overlay any per-call env vars (e.g. GHOSTTIES_TEMPLATE for review sessions).
        for (key, value) in extra {
            result[key] = value
        }
        return result
    }

    /// Sweep `~/.ghostties/cache/launchers` on app launch for `*.sh` scripts
    /// older than 24h, catching any left behind by a crash or force-quit that
    /// skipped `closeSession`'s per-session cleanup. Scoped to exactly this
    /// directory and this extension; does not follow symlinks out of it.
    nonisolated static func sweepStaleLauncherScripts() {
        let fm = FileManager.default
        let dir = launcherScriptDir
        guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { return }

        let cutoff = Date().addingTimeInterval(-24 * 60 * 60)
        for name in entries {
            guard name.hasSuffix(".sh") else { continue }
            let path = (dir as NSString).appendingPathComponent(name)

            // Use a symlink-aware stat so a planted symlink can't redirect the
            // deletion (or the age check) outside this directory.
            guard let attrs = try? fm.attributesOfItem(atPath: path),
                  attrs[.type] as? FileAttributeType == .typeRegular,
                  let modified = attrs[.modificationDate] as? Date,
                  modified < cutoff else { continue }

            try? fm.removeItem(atPath: path)
        }
    }

    // MARK: - Activity Tracking

    /// Listens to what a session's view reports about the agent's work.
    private func subscribe(to signals: SessionSignals, sessionId: UUID) {
        subscribeToOutput(
            sessionId: sessionId,
            outputPublisher: signals.output,
            titleProvider: signals.currentTitle
        )

        // Name sync is its own subscription, independent of the output signal
        // above — it does not piggyback on the output-activity signal path
        // that caused the June invalidation-storm incident. See
        // `nameSyncSubscriptions`'s doc comment for the mechanism.
        subscribeNameSync(
            sessionId: sessionId,
            titlePublisher: signals.title,
            isManualTitle: signals.isTitleManual
        )

        // Project follows the terminal's working directory, the way the
        // name follows its title.
        subscribeProjectSync(sessionId: sessionId, pwdPublisher: signals.workingDirectory)
    }

    /// Wires a session's working-directory publisher (a terminal's, written
    /// from OSC 7) into
    /// `WorkspaceStore.syncSessionProjectFromWorkingDirectory`, so a session
    /// moves to the project it is actually working in.
    ///
    /// Generic over any `String?` publisher for the same testability reason
    /// as `subscribeNameSync`. No throttle: the shell re-reports the same
    /// directory at every prompt, and `removeDuplicates()` drops those, so
    /// the store only sees real `cd`s — and it no-ops when the project is
    /// unchanged.
    func subscribeProjectSync<P: Publisher>(
        sessionId: UUID,
        pwdPublisher: P,
        store: WorkspaceStore = .shared
    ) where P.Output == String?, P.Failure == Never {
        projectSyncSubscriptions[sessionId] = pwdPublisher
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .removeDuplicates()
            .sink { pwd in
                store.syncSessionProjectFromWorkingDirectory(id: sessionId, workingDirectory: pwd)
            }
    }

    /// Cancels the per-session terminal → sidebar sync subscriptions (name
    /// and project). The one teardown call for every path that stops
    /// tracking a session's surface.
    private func cancelTerminalSync(for sessionId: UUID) {
        nameSyncSubscriptions[sessionId]?.cancel()
        nameSyncSubscriptions.removeValue(forKey: sessionId)
        projectSyncSubscriptions[sessionId]?.cancel()
        projectSyncSubscriptions.removeValue(forKey: sessionId)
    }

    /// Testable core of `subscribe(to:sessionId:)` — generic over the output
    /// publisher and injectable `store`, mirroring `subscribeNameSync`'s
    /// `interval:`/`store:` pattern below, so `@testable import` can drive it
    /// with a `PassthroughSubject<Void, Never>` and an isolated
    /// `WorkspaceStore(testingProjects:testingSessions:)`, with no live
    /// `Ghostty.SurfaceView`/GhosttyKit dependency.
    ///
    /// This is the ONLY place `recordActivity` is called with
    /// `isOutput: true` for real terminal-output-activity signals (see the
    /// two session-creation call sites in `createSession`/
    /// `createBrowserSession`, which also pass `isOutput: true` but for a
    /// different reason — clearing a stale persisted value at (re)launch).
    /// `SessionCoordinatorOutputActivityTests` asserts one send here
    /// advances `lastOutputAt` — deleting the `isOutput: true` argument
    /// below must fail that test.
    func subscribeToOutput<P: Publisher>(
        sessionId: UUID,
        outputPublisher: P,
        titleProvider: @escaping () -> String? = { nil },
        store: WorkspaceStore = .shared
    ) where P.Output == Void, P.Failure == Never {
        outputSubscriptions[sessionId] = outputPublisher
            .sink { [weak self] in
                guard let self else { return }
                self.activities[sessionId, default: SessionActivity()].noteOutput(title: titleProvider())
                // Push activity into the workspace store so per-project /
                // per-session `lastActiveAt` and `lastOutputAt` stay current
                // with the last output-activity signal (terminal title event
                // — the same proxy the indicator states use), and so the
                // grace-period tracker stays current. The store handles the
                // active-vs-idle indicator-state check internally.
                if let projectId = store.sessions
                    .first(where: { $0.id == sessionId })?.projectId {
                    store.recordActivity(
                        sessionId: sessionId,
                        projectId: projectId,
                        isOutput: true
                    )
                }
            }
    }

    /// Wires a session's title publisher into the Claude Code → sidebar name
    /// sync pipeline (one direction only — nothing here ever writes back into
    /// the running agent's terminal).
    ///
    /// Generic over any `String`/`Never` publisher (not tied to
    /// `Ghostty.SurfaceView.$title`) so `@testable import` can drive it
    /// directly with a `PassthroughSubject<String, Never>` in unit tests,
    /// with no live `Ghostty.SurfaceView`/GhosttyKit dependency. `store`
    /// defaults to the real shared instance in production; tests inject an
    /// isolated `WorkspaceStore(testingProjects:testingSessions:)` so
    /// exercising this never touches the real `workspace.json`.
    ///
    /// `interval` is honored on every call — unlike the deleted
    /// `scheduleNameSync(interval:)`, there is no "already exists, silently
    /// ignore the new value" hazard here because this is called exactly once
    /// per session, in `subscribe(to:sessionId:)`.
    func subscribeNameSync<P: Publisher>(
        sessionId: UUID,
        titlePublisher: P,
        interval: TimeInterval = SessionCoordinator.nameSyncThrottle,
        store: WorkspaceStore = .shared,
        isManualTitle: @escaping () -> Bool = { false }
    ) where P.Output == String, P.Failure == Never {
        nameSyncSubscriptions[sessionId] = titlePublisher
            // `@Published` replays its current value on subscribe, and a
            // brand-new `SurfaceView`'s first emission is always "". Without
            // this filter that empty value passes `removeDuplicates()` (there
            // is nothing before it to compare against) and consumes the
            // throttle's leading edge, deferring the first real title by up
            // to the full throttle interval on every new session.
            .filter { !$0.isEmpty }
            .removeDuplicates()
            .throttle(for: .seconds(interval), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] title in
                self?.performNameSync(sessionId: sessionId, title: title, store: store, isManualTitle: isManualTitle())
            }
    }

    /// Applies an already-deduped, already-throttled title to the sidebar
    /// name.
    ///
    /// Pin check comes first, before any lookup work: a pinned session's
    /// sync is going to be discarded by `WorkspaceStore.syncSessionNameFromTitle`
    /// regardless, so there's no reason to pay for the project lookup + URL
    /// construction below on every fire for a pinned session.
    ///
    /// `isManualTitle` means this title came from the user's "Set Title"
    /// dialog (`SurfaceView_AppKit.promptTitle()`), not from the terminal.
    /// That's an explicit naming decision, so it's treated as a pin — via
    /// `WorkspaceStore.renameSession`, the same call the sidebar's manual
    /// rename UI uses — rather than a bare sync. This is also what keeps the
    /// state visible and reversible: pinning surfaces the "Sync name
    /// automatically" menu item, so the user can see sync stopped and turn
    /// it back on, instead of a session silently and permanently losing
    /// agent-title sync with no indication why.
    ///
    /// Not `private` for the same testability reason as `subscribeNameSync`.
    func performNameSync(sessionId: UUID, title: String, store: WorkspaceStore = .shared, isManualTitle: Bool = false) {
        guard !title.isEmpty else { return }
        guard let session = store.sessions.first(where: { $0.id == sessionId }) else { return }

        if isManualTitle {
            store.renameSession(id: sessionId, name: title)
            return
        }

        guard !session.isNamePinned else { return }

        let projectDirectoryName = store.projects
            .first(where: { $0.id == session.projectId })
            .map { URL(fileURLWithPath: $0.rootPath).lastPathComponent }

        store.syncSessionNameFromTitle(
            id: sessionId,
            title: title,
            projectDirectoryName: projectDirectoryName
        )
    }

    /// A shell reached its prompt, so its stretch of work is over.
    func terminalPromptDidBecomeReady(sessionId: UUID) {
        activities[sessionId, default: SessionActivity()].notePromptReady()
    }

    /// Observe menu bar session focus requests so clicking a row in the dropdown
    /// activates the correct session and brings its window to the front.
    private func observeMenuBarFocus() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(menuBarDidRequestFocus(_:)),
            name: .menuBarFocusSession,
            object: nil
        )
    }

    @objc private func menuBarDidRequestFocus(_ notification: Notification) {
        guard let sessionId = notification.userInfo?["sessionId"] as? UUID,
              hasLiveSurface(id: sessionId) else { return }
        focusSession(id: sessionId)
        // Bring this coordinator's window to the front.
        if let window = containerView?.window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    /// Start a 1-second repeating timer that triggers view re-evaluation.
    ///
    /// This is how the sidebar detects the active→waiting transition: the timer
    /// fires, `objectWillChange` causes SwiftUI to re-read `indicatorState(for:)`,
    /// and the 2-second threshold comparison returns a different result.
    private func startActivityTimer() {
        activityTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.performActivityTick()
            }
        }
    }

    /// The 1Hz tick body: recompute indicator states for all live sessions
    /// and publish to the global store if anything changed. Extracted from
    /// `startActivityTimer`'s timer closure so it can be invoked directly
    /// (by the real timer, or synchronously by tests) without waiting on a
    /// `Timer` fire.
    private func performActivityTick() {
        // End the stretch of work for a session whose latest Claude hook
        // event is `idle` (a `Stop`). This is the 30-minute false-orange
        // fix: `SessionActivity.processingStartedAt` is set on
        // first output and, before this, cleared in exactly one place
        // (`terminalPromptDidBecomeReady`, on OSC 133) which Claude's TUI never
        // emits — so every Claude session promoted to `.longRunning` 30
        // minutes after its first output and stayed there forever.
        reconcileClaudeState()

        // Only fire objectWillChange if there are running sessions that could transition.
        let hasRunning = self.statuses.values.contains { $0.isAlive }
        if hasRunning {
            let runningCount = self.statuses.values.lazy.filter { $0.isAlive }.count
            let tickState = Perf.signposter.beginInterval("sessionCoordinator.tick", "\(runningCount) running sessions")

            // Compute current indicator states for all running sessions.
            var current: [UUID: SessionIndicatorState] = [:]
            for (id, status) in self.statuses where status.isAlive {
                current[id] = self.indicatorState(for: id)
            }

            // SEA-214: Only send objectWillChange when state actually changed,
            // suppressing the 7-view full-sidebar re-render that fired every second.
            //
            // Store writes (WorkspaceStore) are moved inside the same changed-branch
            // so the @Published dict assignments and updateProjectActivity only run
            // when the aggregate state actually shifted. The guards in
            // WorkspaceStore.updateIndicatorState / updateSessionStatus are a
            // belt-and-suspenders second layer but this avoids even the dict lookup
            // churn on no-change ticks.
            Perf.publishIfChanged(
                "sessionCoordinator.tick",
                current: current,
                cached: &self.cachedIndicatorStates
            ) {
                self.objectWillChange.send()

                // Push each running session's indicator state to the global store
                // so the menu bar icon can reflect the aggregate status.
                for (id, state) in current {
                    WorkspaceStore.shared.updateIndicatorState(id: id, state: state)
                }

                // Refresh the per-project grace-period tracker so projects
                // whose sessions emit output at <1Hz still keep their
                // `.activeNow` slot for the full grace window.
                WorkspaceStore.shared.updateProjectActivityFromIndicatorStates()
            }
            Perf.signposter.endInterval("sessionCoordinator.tick", tickState)
        }
    }

    /// End the stretch of work for any alive session whose latest Claude
    /// hook state is `idle`. Mutation lives here (called once per 1Hz tick),
    /// never inside `indicatorState(for:)`, which must stay a pure read
    /// since it is called directly from SwiftUI `body`.
    private func reconcileClaudeState() {
        for id in statuses.keys where statuses[id]?.isAlive == true {
            if claudeStateStore.state(for: id)?.state == .idle {
                activities[id]?.noteTurnEnded()
            }
        }
    }

    /// Pure mapping from a hook-derived kind to the indicator; nil for `.ended`
    /// (fall through to heuristics). Static so tests exercise the real mapping.
    nonisolated static func claudeIndicator(kind: ClaudeState.Kind, isLongRunning: Bool) -> SessionIndicatorState? {
        kind.indicator(isLongRunning: isLongRunning)
    }

    /// Compute the view-layer indicator state for a session. The rule is
    /// `SessionActivity.indicator`; this gathers what it needs.
    func indicatorState(for sessionId: UUID) -> SessionIndicatorState {
        // Browser sessions: map tab loading state to indicator.
        if let manager = browserManagers[sessionId] {
            guard let activeTab = manager.tabs.first(where: { $0.id == manager.activeTabId }) else {
                return .idle
            }
            return activeTab.isLoading ? .processing : .idle
        }

        let status = statuses[sessionId]
            ?? WorkspaceStore.shared.globalStatuses[sessionId]
            ?? .exited

        // `claudeStateStore.state(for:)` is a pure in-memory dictionary lookup,
        // steady-state — no filesystem access from this render-path call. (The
        // *first* access of `ClaudeStateStore.shared` does touch the filesystem
        // via its `init`; `AppDelegate` warms it at launch so that happens
        // before any render, not here.) It already filters out `.ended` and
        // stale entries, so `.ended` never reaches the rule; the case exists
        // only for exhaustiveness.
        return (activities[sessionId] ?? SessionActivity()).indicator(
            status: status,
            reported: claudeStateStore.state(for: sessionId)?.state,
            isAgent: isAgentKindSession(sessionId)
        )
    }

    /// Whether `session`'s Codex hook has never reported and the row should
    /// show the "approve the hook" hint — see `CodexHookConfirmation`.
    /// `session.resume?.agent == .codex` is "has this session's Codex hook
    /// ever reported" — `ClaudeStateStore.persistResumeIfPresent` writes an
    /// `AgentResume` on the FIRST hook payload it decodes for a session, tagged
    /// `agent: .codex` when `ghostties-status.sh` was invoked with the
    /// `codex` argument (`CodexHookRegistrar.ghosttiesEntry`) — so its
    /// presence is a true "reported at least once", never re-cleared.
    func codexHookUnconfirmed(for session: AgentSession) -> Bool {
        CodexHookConfirmation.isHookUnconfirmed(
            isCodexSession: codexSessionLaunchTimes[session.id] != nil,
            launchedAt: codexSessionLaunchTimes[session.id],
            hasReported: session.resume?.agent == .codex
        )
    }

    /// Whether a session's template is an agent CLI (Claude Code, custom) rather
    /// than a plain shell.
    ///
    /// Plain shell sessions emit real OSC 133 prompt markers, so `isAtPrompt`
    /// is trustworthy for them. Agent-kind sessions are full-screen TUIs that
    /// never emit that marker, so `isAtPrompt` never becomes true for their
    /// entire lifetime — the `.waiting` fallback in `SessionActivity.indicator`
    /// needs to treat their silence differently. Unknown/missing session or
    /// template (lookup failure) returns `false`, preserving the historic
    /// shell-like fallback rather than guessing.
    private func isAgentKindSession(_ sessionId: UUID) -> Bool {
        #if DEBUG
        let store = agentKindLookupStoreForTesting ?? WorkspaceStore.shared
        #else
        let store = WorkspaceStore.shared
        #endif
        guard let session = store.sessions.first(where: { $0.id == sessionId }),
              let template = store.templates.first(where: { $0.id == session.templateId }) else {
            return false
        }
        return template.kind != .shell
    }

    /// Update a session's status locally and in the global store.
    ///
    /// Both the store's and the coordinator's own indicator caches must be
    /// kept coherent here, because once a session stops being alive it drops
    /// out of the 1Hz tick's `statuses where status.isAlive` loop — nothing
    /// else will ever recompute or self-heal its cached indicator again:
    ///
    /// - `WorkspaceStore.shared`'s `globalIndicatorStates` is what every view
    ///   reads.
    /// - `cachedIndicatorStates` here is the change-comparator the 1Hz tick
    ///   uses to decide whether to publish (`Perf.publishIfChanged`), which
    ///   swaps in `current` (built only from alive sessions) wholesale on
    ///   every publish. A dead session's key survives in that comparator
    ///   only until the *next* tick that actually runs a publish — but if
    ///   this was the last alive session, `hasRunning` goes false and the
    ///   tick body (including that swap) never runs again, freezing the
    ///   stale entry indefinitely.
    ///
    /// Terminal, non-error statuses (`.completed`/`.exited`/`.killed`) clear
    /// both caches, so lookups fall back to `.inactive` (the existing
    /// `?? .inactive` pattern at read sites) and the session drops to
    /// ARCHIVE. `.error` writes `.error` into both caches instead of
    /// clearing them, so the failed session gets a distinct error indicator
    /// and stays visible in ACTIVE until relaunched or Removed. Writing
    /// `cachedIndicatorStates` (not just the store) here matters for the
    /// same reason the terminal-status clear does: without it, relaunching
    /// the same session id could recompute a value that coincidentally
    /// matches the stale pre-error cache entry, suppressing the publish and
    /// leaving the store stuck on `.error` for a session that is actually
    /// running again.
    private func setStatus(_ status: SessionStatus, for id: UUID) {
        statuses[id] = status
        sessionStore.updateSessionStatus(id: id, status: status)
        // The persisted open mark follows the status: set when a thread
        // starts, cleared when it ends. Every non-running status is a close,
        // so the one thing that must not clear it is app teardown, which
        // closes every terminal without the user having closed anything.
        if status.isAlive {
            sessionStore.setSessionOpen(id: id, isOpen: true)
        } else if !isTearingDown {
            sessionStore.setSessionOpen(id: id, isOpen: false)
        }
        switch status {
        case .completed, .exited, .killed:
            cachedIndicatorStates?.removeValue(forKey: id)
            sessionStore.removeIndicatorState(id: id)
            claudeStateStore.removeState(for: id)
        case .error:
            cachedIndicatorStates?[id] = .error
            sessionStore.updateIndicatorState(id: id, state: .error)
        case .running:
            break
        }
    }

    deinit {
        activityTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
        notificationCenter.removeObserver(self)
        // Clean up this coordinator's session entries from the global store.
        // SessionCoordinator is always deallocated on the main thread (UI object),
        // so assumeIsolated is safe here.
        MainActor.assumeIsolated {
            browsers.stopContentServers()
            for id in statuses.keys {
                sessionStore.removeSessionStatus(id: id)
                sessionStore.removeIndicatorState(id: id)
            }
        }
    }

    // MARK: - Debug stress load

#if DEBUG
    /// Inject N fake "running" sessions to pressure-test the 1-second timer
    /// without launching real Claude agents. Triggered via env var:
    ///   GHOSTTIES_STRESS_SESSIONS=8 open /path/to/Ghostties\ Dev.app
    func injectStressLoad(count: Int) {
        for _ in 0..<count {
            let id = UUID()
            seedRunningSessionForTesting(id: id)
        }
        if activityTimer == nil {
            startActivityTimer()
        }
    }

    /// Test-only: selects a session without a terminal tree (and so
    /// without `focusSession`'s surface swap or `WorkspaceStore.shared`).
    func setActiveSessionIdForTesting(_ id: UUID?) {
        activeSessionId = id
    }

    /// Test-only seam for exercising the `nameSyncSubscriptions` teardown
    /// paths (`closeSession`, `terminalSurfacesEnded`) without a live
    /// surface: an empty terminal satisfies `closeSession`'s guard while
    /// having no surfaces to close.
    /// Never used in production.
    func seedEmptySessionTreeForTesting(id: UUID) {
        terminals.seedTreeForTesting(.init(), for: id)
        sessionIdsStartedThisLaunch.insert(id)
    }

    /// Capture-rig-only seam (round 6 follow-up): marks a session focused
    /// for `GHOSTTIES_CAPTURE_FIXTURE` screenshots so the sidebar's
    /// selected-row styling actually renders (`RecentsRowView`/
    /// the rail key off `activeSessionId`). Sets `activeSessionId` at once
    /// so the first frame already shows the selection, then (once per
    /// process) gives each live fixture session a real surface through
    /// `relaunch` and selects the focused one through `focusSession(id:)`,
    /// the row-click path — see `spawnCaptureFixtureSessions()`.
    ///
    /// Called from BOTH `WorkspaceSidebarView.onAppear` and
    /// `SidebarRailColumn.onAppear` — a capture can cold-launch straight into
    /// `.collapsed` mode (`GHOSTTIES_CAPTURE_SIDEBAR_MODE=collapsed`) in a
    /// layout that doesn't morph, in which case `WorkspaceSidebarView`
    /// never mounts at all, so only the rail column's own `onAppear` runs. The `CaptureFixture.isActive` guard
    /// (outside `#if DEBUG` — unlike `focusedSessionId`) means this method
    /// is always safe to call unconditionally from either site; it no-ops
    /// entirely outside fixture mode, so it can never affect a real launch.
    func applyCaptureFixtureFocusIfNeeded() {
        guard CaptureFixture.isActive else { return }
        #if DEBUG
        CaptureFixture.seedCoordinator(self, store: WorkspaceStore.shared)
        if let id = CaptureFixture.focusedSessionId {
            activeSessionId = id
        }
        sessionPopover.openForCaptureFixtureIfNeeded()
        if CaptureFixture.claimHook("spawnFixtureSessions") {
            _Concurrency.Task { @MainActor [weak self] in
                await self?.spawnCaptureFixtureSessions()
            }
        }
        #endif
    }

    #if DEBUG
    /// `GHOSTTIES_CAPTURE_SELECT_SEQUENCE`: moves the selection `offset` rows
    /// along `sessions` (wrapping) the way a row click selects, minus the
    /// terminal swap — fixture sessions have no surface tree, so
    /// `focusSession` returns early for them.
    func selectAdjacentForCapture(offset: Int, in sessions: [AgentSession]) -> AgentSession? {
        guard CaptureFixture.isActive, !sessions.isEmpty else { return nil }
        let current = sessions.firstIndex(where: { $0.id == activeSessionId }) ?? (offset > 0 ? -1 : 0)
        let target = sessions[((current + offset) % sessions.count + sessions.count) % sessions.count]
        isHistoryPresented = false
        activeSessionId = target.id
        sidebarItemActivated.send()
        return target
    }

    /// A fixture session that ran this launch and stopped
    /// (`CaptureFixture`'s dispatcher knob): it lands in Inactive.
    func markStartedThisLaunchForCapture(id: UUID) {
        guard CaptureFixture.isActive else { return }
        sessionIdsStartedThisLaunch.insert(id)
    }

    /// `GHOSTTIES_CAPTURE_NEW_TAB`: a new session in `project` takes the
    /// canvas the way `createSession` makes one (running, started this
    /// launch, tagged a new tab), minus the surface.
    func insertSessionForCapture(in project: Project, store: WorkspaceStore) {
        guard CaptureFixture.isActive else { return }
        let session = store.addSession(name: "New session", templateId: AgentTemplate.shell.id, projectId: project.id)
        sessionIdsStartedThisLaunch.insert(session.id)
        setStatus(.running, for: session.id)
        noteSelectionCause(.newTab, for: session.id)
        isHistoryPresented = false
        activeSessionId = session.id
        sidebarItemActivated.send()
    }

    /// Each live fixture session runs its own transcript in a real surface
    /// (the Relaunch path), and the focused one is selected the way a row
    /// click selects it, so picking any row switches the terminal.
    private func spawnCaptureFixtureSessions() async {
        let store = WorkspaceStore.shared
        for id in CaptureFixture.spawnedSessionIds {
            guard let session = store.sessions.first(where: { $0.id == id }) else { continue }
            await relaunch(session: session, mode: .fresh)
        }
        if let id = CaptureFixture.focusedSessionId {
            focusSession(id: id)
        }
        // Printing the transcripts reset each session's output clock and
        // relaunch cleared its seeded state; restore the fixture's states
        // once that output has landed.
        try? await _Concurrency.Task.sleep(for: .seconds(1))
        CaptureFixture.seedCoordinator(self, store: store)
    }
    #endif

    /// Test-only: current count of live name-sync subscriptions, so tests
    /// can assert the dictionary shrinks after teardown without reaching
    /// into a `private` property directly.
    var nameSyncSubscriptionCountForTesting: Int { nameSyncSubscriptions.count }

    /// Test-only seam for driving `setStatus(_:for:)` directly. Exercises the
    /// same mutation `closeSession`/`terminalSurfacesEnded` use, for any
    /// status. Never used in production.
    func setStatusForTesting(_ status: SessionStatus, for id: UUID) {
        setStatus(status, for: id)
    }

    /// Test-only: registers a browser session with one tab and no CEF view,
    /// running. Never used in production.
    func seedBrowserSessionForTesting(id: UUID) {
        let manager = BrowserTabManager()
        manager.createTab(url: "about:blank")
        browsers.adopt(manager, for: id)
        sessionIdsStartedThisLaunch.insert(id)
        statuses[id] = .running
    }

    /// Test-only: records `browser` as `terminal`'s paired browser without
    /// CEF. Never used in production.
    func seedPairedBrowserForTesting(terminal: UUID, browser: UUID) {
        pairedBrowserByTerminal[terminal] = browser
    }

    /// Test-only: records `target` as `browser`'s DevTools target id, as
    /// `gt browser open` would. Never used in production.
    func seedDevToolsTargetForTesting(browser: UUID, target: String) {
        browsers.devToolsTargets[browser] = target
    }

    /// Test-only: seed a "live" session (running + producing recent output)
    /// so `indicatorState(for:)` resolves `.processing`, without needing a
    /// real GhosttyKit surface. Never used in production.
    func seedRunningSessionForTesting(id: UUID) {
        statuses[id] = .running
        let current = activities[id] ?? SessionActivity()
        activities[id] = SessionActivity(
            lastOutputAt: .now,
            processingStartedAt: current.processingStartedAt,
            isAtPrompt: current.isAtPrompt,
            lastTitle: current.lastTitle
        )
    }

    /// Test-only: run one 1Hz activity tick synchronously, without waiting
    /// for the real `Timer` to fire. Never used in production.
    func runActivityTickForTesting() {
        performActivityTick()
    }

    /// Test-only seam for exercising `indicatorState(for:)`'s decision tree
    /// without live GhosttyKit surfaces. Sets exactly the internal state
    /// `indicatorState(for:)` reads and nothing else. Never used in production.
    func seedIndicatorStateForTesting(
        id: UUID,
        status: SessionStatus = .running,
        lastOutputSecondsAgo: Int? = nil,
        processingStartSecondsAgo: Int? = nil,
        isAtPrompt: Bool = false,
        lastSurfaceTitle: String? = nil
    ) {
        statuses[id] = status
        let current = activities[id] ?? SessionActivity()
        let now = ContinuousClock.now
        activities[id] = SessionActivity(
            lastOutputAt: lastOutputSecondsAgo.map { now - .seconds($0) } ?? current.lastOutputAt,
            processingStartedAt: processingStartSecondsAgo.map { now - .seconds($0) } ?? current.processingStartedAt,
            isAtPrompt: isAtPrompt,
            lastTitle: lastSurfaceTitle ?? current.lastTitle
        )
    }
#endif
}
