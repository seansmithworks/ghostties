import AppKit
import Foundation

/// Marketing-capture fixture mode — the data source for automated screenshots
/// of the app used on ghostties.org (`scripts/capture-marketing.sh`).
///
/// Activated **only** by the `GHOSTTIES_CAPTURE_FIXTURE=1` launch
/// environment variable (never a `-key value` launch argument — see
/// `isActive`'s doc comment for why argv doesn't work for this app). When
/// active:
///   - `WorkspaceStore.shared` is seeded with an invented project/session
///     cast instead of loading the real `~/Library/Application
///     Support/Ghostties/workspace.json` — see `WorkspaceStore.shared`.
///   - `SessionCoordinator.createSession` runs a canned terminal transcript
///     instead of the user's real login shell — see the fixture branch
///     there.
///   - `BuildInfoBadgeView` force-hides regardless of the
///     `ghostties.devBuildInfoBadge.enabled` default — see that view.
///
/// This is privacy-critical: a spike capture (pre-fixture) leaked Sean's real
/// project names, his `seansmith@macbookpro` hostname, and the dev build
/// badge into a saved PNG. Every one of those paths is gated behind
/// `isActive`, which defaults to `false` — without the environment variable
/// this file changes nothing about the app's behavior.
enum CaptureFixture {
    /// Whether fixture mode is active for this process launch.
    ///
    /// Read from an **environment variable**
    /// (`app.launchEnvironment["GHOSTTIES_CAPTURE_FIXTURE"] = "1"`), not a
    /// `-key value` launch argument. Ghostty's own core CLI parser scans
    /// `argv` for config directives and pops a "Configuration Errors" dialog
    /// on any token it doesn't recognize — verified by hand: passing
    /// `-GhosttiesCaptureFixture 1` produced a 6-error dialog (one per
    /// argv token across three attempted flags), even though
    /// `-ApplePersistenceIgnoreState YES` alone (a recognized system launch
    /// argument) is silently accepted. The environment-variable channel is
    /// the same one `GhosttyCustomConfigCase.ghosttyApplication()` already
    /// uses for `GHOSTTY_CONFIG_PATH` / `GHOSTTY_USER_DEFAULTS_SUITE`, and
    /// never reaches argv at all.
    static let isActive: Bool = ProcessInfo.processInfo.environment["GHOSTTIES_CAPTURE_FIXTURE"] == "1"

    /// Whether a fixture opts into reopening last run's threads. The knob is
    /// DEBUG-only, so a Release build never opts in.
    static var reopens: Bool {
        #if DEBUG
        return seedKnobs.reopens
        #else
        return false
        #endif
    }

    /// The page a fixture browser opens: a public placeholder, so a capture
    /// never shows a search engine or anyone's browsing.
    static let browserStartURL = "https://example.com"

    // MARK: - Canned Workspace

    #if DEBUG

    // MARK: - Harness state dir + dispatch log

    /// `$GHOSTTIES_STATE_DIR`, only when fixture mode is active and it is
    /// set. Unlike `WorkspacePersistence.directory` there is no fallback to
    /// the real Application Support path: the harness logs never go there.
    static var harnessStateDir: URL? {
        stateDir(fixtureActive: isActive, env: ProcessInfo.processInfo.environment)
    }

    static func stateDir(fixtureActive: Bool, env: [String: String]) -> URL? {
        guard fixtureActive, let raw = env["GHOSTTIES_STATE_DIR"], !raw.isEmpty else { return nil }
        return URL(fileURLWithPath: (raw as NSString).expandingTildeInPath, isDirectory: true)
    }

    /// One JSON object, no trailing newline. Optional values encode as null.
    static func jsonLine(_ fields: [String: Any?]) -> Data {
        let object = fields.mapValues { $0 ?? NSNull() }
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
    }

    /// Appends `line` plus a newline to `url`, creating the file (and its
    /// directory) when missing.
    static func appendLine(_ line: Data, to url: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: line + Data("\n".utf8))
    }

    static func dispatchLine(
        t: TimeInterval, project: String, cwd: String, command: String?, template: String?
    ) -> Data {
        jsonLine(["t": t, "project": project, "cwd": cwd, "command": command, "template": template])
    }

    /// `SessionCoordinator.createSession` calls this just before it spawns.
    /// Appends to `$GHOSTTIES_STATE_DIR/dispatch.jsonl`; no-op outside fixture mode.
    static func logDispatch(
        project: String, cwd: String, command: String?, template: String?, stateDir dir: URL? = harnessStateDir
    ) {
        guard let dir else { return }
        appendLine(
            dispatchLine(t: Date().timeIntervalSince1970, project: project, cwd: cwd, command: command, template: template),
            to: dir.appendingPathComponent("dispatch.jsonl")
        )
    }

    // MARK: - Isolated defaults

    /// Throwaway per-process suite for fixture runs, so a harness run never
    /// writes Sean's real Dev settings (composer state, the Cmd+T pref).
    static var defaultsSuiteName: String { "ghostties.capture.\(ProcessInfo.processInfo.processIdentifier)" }

    private static let fixtureDefaults: UserDefaults? = {
        let suite = UserDefaults(suiteName: defaultsSuiteName)
        // `GHOSTTIES_CAPTURE_REVEAL_STYLE`: seed the reveal style dial so the
        // rail reveal uses it from the first frame.
        if let suite { seedRevealStyle(revealStyle, into: suite) }
        // `GHOSTTIES_CAPTURE_HOVER_REVEAL_LOOP`: the loop shows the
        // "Hover shows full sidebar" reveal, so the dial is ON for it.
        if let suite, hoverRevealLoopStart != nil {
            suite.set(true, forKey: SidebarDialTuning.hoverBarPushesCanvasKey)
        }
        #if DEBUG
        if let suite { seedIdleFold(idleFoldExpanded, into: suite) }
        if let suite { seedDispatcherFolded(dispatcherFolded, into: suite) }
        #endif
        return suite
    }()

    #if DEBUG
    /// `GHOSTTIES_CAPTURE_IDLE_FOLD=expanded`: the one-view list launches
    /// with its idle fold open (`SidebarIdleFold`). Unset, it is folded.
    static var idleFoldExpanded: Bool { parseIdleFold(env("GHOSTTIES_CAPTURE_IDLE_FOLD")) }

    static func parseIdleFold(_ raw: String?) -> Bool { raw == "expanded" }

    /// `GHOSTTIES_CAPTURE_DISPATCHER_FOLDED=1`: with the dispatcher knob,
    /// "flaky ci" launches with its threads folded (`ThreadOutline`).
    static var dispatcherFolded: Bool { env("GHOSTTIES_CAPTURE_DISPATCHER_FOLDED") == "1" }

    /// `GHOSTTIES_CAPTURE_DISPATCHER_EXPANDED=1`: with the dispatcher knob,
    /// "flaky ci" launches showing all its threads ("+M more" clicked).
    static var expandedDispatchers: Set<UUID> {
        guard isActive, env("GHOSTTIES_CAPTURE_DISPATCHER_EXPANDED") == "1",
              let id = sessions.first(where: { $0.name == dispatcherName })?.id else { return [] }
        return [id]
    }

    /// Writes the folded dispatcher into `suite` (the fixture's per-pid
    /// one, never `.standard`); false leaves every dispatcher expanded.
    static func seedDispatcherFolded(_ folded: Bool, into suite: UserDefaults) {
        guard folded, let id = sessions.first(where: { $0.name == dispatcherName })?.id else { return }
        suite.set(ProjectAccordionState.encode([id]), forKey: ThreadOutline.collapsedKey)
    }

    /// Writes the fold's state into `suite` (the fixture's per-pid one,
    /// never `.standard`); false leaves the code default.
    static func seedIdleFold(_ expanded: Bool, into suite: UserDefaults) {
        guard expanded else { return }
        SidebarIdleFold.setExpanded(true, defaults: suite)
    }

    /// `GHOSTTIES_CAPTURE_IDLE_FOLD_FRAME=<open|close>:<ms>`: the one-view
    /// list launches with the idle fold held still that many milliseconds
    /// of motion into an open or close (`SidebarFoldMotion`), so a frame
    /// mid-run can be shot. The dials are the fixture's (the code
    /// defaults). Unset, at rest.
    static var idleFoldFrame: SidebarFoldMotion.Run? { parseIdleFoldFrame(env("GHOSTTIES_CAPTURE_IDLE_FOLD_FRAME")) }

    static func parseIdleFoldFrame(_ raw: String?) -> SidebarFoldMotion.Run? {
        let parts = (raw ?? "").split(separator: ":").map(String.init)
        guard parts.count == 2, parts[0] == "open" || parts[0] == "close", let ms = Double(parts[1]) else { return nil }
        return SidebarFoldMotion.Run(
            opening: parts[0] == "open", start: Date(), settings: SidebarFoldMotion.Settings(), frozenElapsed: ms / 1000
        )
    }

    /// `GHOSTTIES_CAPTURE_IDLE_FOLD_HELD=none|<project>[,<project>]`: the
    /// one-view list launches with its idle fold held, as if the pointer
    /// had entered while only those projects were outside it, so a project
    /// that needs you can be shot still inside the fold. Unset, no hold.
    static var idleFoldHeldProjects: Set<UUID>? {
        parseIdleFoldHeld(env("GHOSTTIES_CAPTURE_IDLE_FOLD_HELD"), projects: projects)
    }

    static func parseIdleFoldHeld(_ raw: String?, projects: [Project]) -> Set<UUID>? {
        guard let raw, !raw.isEmpty else { return nil }
        let names = Set(projectOrder(raw))
        return Set(projects.filter { names.contains($0.name) }.map(\.id))
    }
    #endif

    /// `GHOSTTIES_CAPTURE_COMPOSER_DIALS`, applied when the composer hook
    /// fires. The composer reads its dials from `AppDefaults.store`
    /// (`.standard` in a capture launch, not the throwaway suite), so they
    /// go in that store's argument domain, which is volatile: it outranks
    /// the saved values and is never written to disk.
    static func applyComposerDials() {
        seedComposerDials(composerDials, into: AppDefaults.store)
    }

    /// Merges `dials` into `defaults`' volatile argument domain. Empty
    /// leaves it untouched.
    static func seedComposerDials(_ dials: [String: Double], into defaults: UserDefaults) {
        guard !dials.isEmpty else { return }
        var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        for (key, value) in dials { arguments[key] = value }
        // Setting a volatile domain that already exists raises; replace it.
        defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
    }

    /// Writes the reveal style dial into `suite` (the fixture's per-pid one,
    /// never `.standard`); nil leaves the code default.
    static func seedRevealStyle(_ style: RailRevealStyle?, into suite: UserDefaults) {
        guard let style else { return }
        suite.set(style.rawValue, forKey: SidebarDialTuning.hoverRevealStyleKey)
    }

    /// The defaults the composer store and the Cmd+T pref read/write:
    /// the throwaway suite in fixture mode, `AppDefaults` otherwise.
    static func defaults(fixtureActive: Bool) -> UserDefaults {
        guard fixtureActive else { return AppDefaults.sharedStore }
        // Fixture mode must never fall back to `.standard`: that is Sean's Dev domain.
        guard let suite = fixtureDefaults else {
            preconditionFailure("could not create the capture defaults suite \(defaultsSuiteName)")
        }
        return suite
    }

    /// Removes the suite's domain and the plist it left behind. Called from
    /// `applicationWillTerminate`; a no-op outside fixture mode.
    static func cleanUpDefaults(fixtureActive: Bool) {
        guard fixtureActive else { return }
        let name = defaultsSuiteName
        UserDefaults.standard.removePersistentDomain(forName: name)
        fixtureDefaults?.removePersistentDomain(forName: name)
        // cfprefsd may still re-create an EMPTY plist after the process exits
        // (observed ~1 run in 2); `run.sh` deletes the file once the pid is
        // gone. `synchronize()` here made it worse, so it is not called.
        try? FileManager.default.removeItem(at: defaultsPlistURL)
    }

    static var defaultsPlistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/\(defaultsSuiteName).plist")
    }

    /// Deterministic UUID so repeated captures produce byte-stable ghost
    /// assignments and ordering — never `UUID()`, which would reshuffle the
    /// sidebar (and the ghost pick) on every relaunch.
    private static func fixedId(_ tail: String) -> UUID {
        let padded = String(repeating: "0", count: max(0, 12 - tail.count)) + tail
        return UUID(uuidString: "CAFEFEED-0000-4000-8000-\(padded)")!
    }

    /// Invented project cast — same names already used as the invented cast
    /// in `docs/design/web-redesign/rebuild/index.html` (switchboard,
    /// atlas-api, fieldwork, pendulum, silo, trove, wren). Never Sean's real
    /// projects. `rootPath` points at a real, writable directory created
    /// under the sandbox's own temp container — see
    /// `fixtureWorkingDirectory(for:)` — so a canned session's shell `cd`
    /// succeeds without inventing (or touching) a path on Sean's disk.
    private struct FixtureProject {
        let name: String
        let ghost: GhostCharacter
        let isPinned: Bool
    }

    private static let fixtureProjects: [FixtureProject] = [
        FixtureProject(name: "atlas-api", ghost: .banshee, isPinned: true),
        FixtureProject(name: "fieldwork", ghost: .clyde, isPinned: true),
        FixtureProject(name: "pendulum", ghost: .ember, isPinned: true),
        FixtureProject(name: "silo", ghost: .haunt, isPinned: true),
        FixtureProject(name: "switchboard", ghost: .pinky, isPinned: true),
        FixtureProject(name: "trove", ghost: .specter, isPinned: true),
        FixtureProject(name: "wren", ghost: .wisp, isPinned: true),
    ]

    /// A real, writable directory under the sandbox temp container so a
    /// canned session's `cd` succeeds. Created lazily on first access;
    /// idempotent (`withIntermediateDirectories: true`).
    static func fixtureWorkingDirectory(for projectName: String) -> String {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ghostties-capture-fixture", isDirectory: true)
            .appendingPathComponent(projectName, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.path
    }

    // MARK: - Opt-in seed knobs

    /// Two opt-in variations on the seeded cast, for contract rows that need
    /// a state the default cast can't show. Both are off unless set, and the
    /// default cast is byte-for-byte the same with both off.
    ///   - `VERIFY_FIXTURE_PROJECTS=none` -> `GHOSTTIES_CAPTURE_FIXTURE_PROJECTS=none`:
    ///     0 projects and 0 sessions (X3: the Run row accepts any text once a
    ///     project exists).
    ///   - `VERIFY_FIXTURE_TEMPLATE_IN_USE=1` -> `GHOSTTIES_CAPTURE_FIXTURE_TEMPLATE_IN_USE=1`:
    ///     one user template, "Mine", used by two trove sessions (T6: the
    ///     in-use delete alert).
    ///   - `GHOSTTIES_CAPTURE_FIXTURE_LONG_LIST=1` (DEBUG builds only):
    ///     twelve more live sessions (`longListSessions`), so the one-view
    ///     list is taller than the window and has to scroll.
    ///   - `GHOSTTIES_CAPTURE_FIXTURE_EMPTY_PROJECT=1` (DEBUG builds only):
    ///     one more unpinned project, "quiet", with no thread, so the idle
    ///     fold has a project to hold.
    ///   - `GHOSTTIES_CAPTURE_FIXTURE_DISPATCHER=1` (DEBUG builds only):
    ///     ten threads under "flaky ci" (`dispatcherThreads`): seven
    ///     active, one inactive, two archived, so the outline shows its cap
    ///     and "+3 more" (`ThreadOutline`).
    ///   - `GHOSTTIES_CAPTURE_FIXTURE_REOPEN=<name,name>` (DEBUG builds
    ///     only): those fixture sessions start marked open, and the launch
    ///     reopen runs, as after a crash. Name inactive ones: the live
    ///     cast already gets its own terminals.
    struct SeedKnobs: Equatable {
        var zeroProjects = false
        var templateInUse = false
        #if DEBUG
        var longList = false
        var emptyProject = false
        var dispatcher = false
        #endif
        /// Fixture sessions seeded as open when the app went away, so the
        /// launch reopen runs in a capture (and only then). Parsed in DEBUG
        /// builds only, so always empty in Release.
        var reopen: Set<String> = []
        var reopens: Bool { !reopen.isEmpty }
    }

    static func parseSeedKnobs(_ env: [String: String]) -> SeedKnobs {
        var knobs = SeedKnobs(
            zeroProjects: env["GHOSTTIES_CAPTURE_FIXTURE_PROJECTS"] == "none",
            templateInUse: env["GHOSTTIES_CAPTURE_FIXTURE_TEMPLATE_IN_USE"] == "1"
        )
        #if DEBUG
        knobs.longList = env["GHOSTTIES_CAPTURE_FIXTURE_LONG_LIST"] == "1"
        knobs.emptyProject = env["GHOSTTIES_CAPTURE_FIXTURE_EMPTY_PROJECT"] == "1"
        knobs.dispatcher = env["GHOSTTIES_CAPTURE_FIXTURE_DISPATCHER"] == "1"
        knobs.reopen = Set((env["GHOSTTIES_CAPTURE_FIXTURE_REOPEN"] ?? "").split(separator: ",").map(String.init))
        #endif
        return knobs
    }

    static let seedKnobs: SeedKnobs = isActive ? parseSeedKnobs(ProcessInfo.processInfo.environment) : SeedKnobs()

    /// The in-use user template. Fixed id so the sessions can reference it.
    static let inUseTemplate = AgentTemplate(id: fixedId("9001"), name: "Mine", kind: .custom)

    /// Fixture sessions that use `inUseTemplate` under the knob.
    private static let inUseTemplateSessionNames: Set<String> = ["build fix", "release notes"]

    static func seededProjects(_ knobs: SeedKnobs) -> [Project] {
        if knobs.zeroProjects { return [] }
        let seeded = fixtureProjects.map { fp in
            Project(
                id: fixedId(String(format: "%04d", fixtureProjects.firstIndex { $0.name == fp.name }! + 1)),
                name: fp.name,
                rootPath: fixtureWorkingDirectory(for: fp.name),
                isPinned: fp.isPinned,
                ghostCharacter: fp.ghost,
                lastActiveAt: Date()
            )
        }
        #if DEBUG
        if knobs.emptyProject {
            return seeded + [Project(
                id: fixedId("0008"), name: "quiet", rootPath: fixtureWorkingDirectory(for: "quiet"),
                isPinned: false, ghostCharacter: .wisp, lastActiveAt: Date()
            )]
        }
        #endif
        return seeded
    }

    static let projects: [Project] = seededProjects(seedKnobs)

    /// `(name, project, ghost, indicator state)` — mirrors the rebuild
    /// reference's session cast: switchboard has 4 live sessions (2 waiting,
    /// 2 processing), fieldwork 1 waiting, plus a couple of idle/archived
    /// entries elsewhere so neither sidebar tab reads as empty.
    private struct FixtureSession {
        let name: String
        let project: String
        let ghost: GhostCharacter
        let state: SessionIndicatorState
        let hoursAgo: Double
        /// `GHOSTTIES_LAUNCHER` the session was started by; nil for a plain one.
        var launcher: String? = nil
        /// The fixture session this one was opened from (`parentSessionId`).
        var parent: String? = nil
        /// An `.inactive` session that ran this launch and stopped: it lands
        /// in Inactive, not Archive.
        var startedThisLaunch = false
    }

    /// The dispatcher the dispatcher knob's threads sit under.
    static let dispatcherName = "flaky ci"

    private static let fixtureSessions: [FixtureSession] = [
        FixtureSession(name: "reconnect race", project: "switchboard", ghost: .mist, state: .processing, hoursAgo: 0),
        FixtureSession(name: "rate limiter", project: "switchboard", ghost: .gloom, state: .processing, hoursAgo: 0.02),
        FixtureSession(name: "flaky ci", project: "switchboard", ghost: .polter, state: .waiting, hoursAgo: 0.05, launcher: "ccd"),
        FixtureSession(name: "deps bump", project: "switchboard", ghost: .wraith, state: .waiting, hoursAgo: 0.07),
        FixtureSession(name: "offline sync", project: "fieldwork", ghost: .shade, state: .waiting, hoursAgo: 0.1),
        FixtureSession(name: "auth migration", project: "atlas-api", ghost: .hex, state: .needsAttention, hoursAgo: 0.03),
        FixtureSession(name: "chart polish", project: "pendulum", ghost: .spike, state: .inactive, hoursAgo: 2),
        FixtureSession(name: "docs pass", project: "silo", ghost: .drift, state: .inactive, hoursAgo: 24),
        FixtureSession(name: "build fix", project: "trove", ghost: .chill, state: .error, hoursAgo: 48),
        FixtureSession(name: "release notes", project: "trove", ghost: .clyde, state: .inactive, hoursAgo: 72),
        FixtureSession(name: "icon pass", project: "wren", ghost: .pinky, state: .inactive, hoursAgo: 168),
    ]

    #if DEBUG
    /// The long-list knob's extra cast, after `fixtureSessions`. They have
    /// rows but no terminal (`spawnedSessionIds` covers the default cast).
    private static let longListSessions: [FixtureSession] = [
        FixtureSession(name: "axis labels", project: "pendulum", ghost: .mist, state: .waiting, hoursAgo: 0.2),
        FixtureSession(name: "legend wrap", project: "pendulum", ghost: .gloom, state: .processing, hoursAgo: 0.3),
        FixtureSession(name: "tooltip lag", project: "pendulum", ghost: .polter, state: .waiting, hoursAgo: 0.4),
        FixtureSession(name: "index rebuild", project: "silo", ghost: .wraith, state: .processing, hoursAgo: 0.5),
        FixtureSession(name: "cold storage", project: "silo", ghost: .shade, state: .waiting, hoursAgo: 0.6),
        FixtureSession(name: "quota alerts", project: "silo", ghost: .hex, state: .waiting, hoursAgo: 0.7),
        FixtureSession(name: "import csv", project: "trove", ghost: .spike, state: .waiting, hoursAgo: 0.8),
        FixtureSession(name: "tag merge", project: "trove", ghost: .drift, state: .processing, hoursAgo: 0.9),
        FixtureSession(name: "search ranking", project: "trove", ghost: .chill, state: .waiting, hoursAgo: 1),
        FixtureSession(name: "theme audit", project: "wren", ghost: .clyde, state: .waiting, hoursAgo: 1.1),
        FixtureSession(name: "font fallback", project: "wren", ghost: .pinky, state: .waiting, hoursAgo: 1.2),
        FixtureSession(name: "empty states", project: "wren", ghost: .mist, state: .processing, hoursAgo: 1.3),
    ]
    #endif

    /// The dispatcher knob's threads, all opened from "flaky ci": one needs
    /// you, three working, three done, one stopped this launch, two
    /// archived (which the outline leaves to History).
    private static let dispatcherThreads: [FixtureSession] = [
        FixtureSession(name: "sparkle feed fix", project: "switchboard", ghost: .mist, state: .processing, hoursAgo: 0.06, parent: dispatcherName),
        FixtureSession(name: "notarize step", project: "switchboard", ghost: .gloom, state: .needsAttention, hoursAgo: 0.06, parent: dispatcherName),
        FixtureSession(name: "changelog draft", project: "switchboard", ghost: .polter, state: .waiting, hoursAgo: 0.07, parent: dispatcherName),
        FixtureSession(name: "appcast diff", project: "switchboard", ghost: .wraith, state: .processing, hoursAgo: 0.08, parent: dispatcherName),
        FixtureSession(name: "dmg background", project: "switchboard", ghost: .shade, state: .waiting, hoursAgo: 0.09, parent: dispatcherName),
        FixtureSession(name: "tap bump", project: "switchboard", ghost: .hex, state: .processing, hoursAgo: 0.1, parent: dispatcherName),
        FixtureSession(name: "release checklist", project: "switchboard", ghost: .spike, state: .waiting, hoursAgo: 0.11, parent: dispatcherName),
        FixtureSession(name: "codesign probe", project: "switchboard", ghost: .drift, state: .inactive, hoursAgo: 0.2, parent: dispatcherName, startedThisLaunch: true),
        FixtureSession(name: "old smoke run", project: "switchboard", ghost: .chill, state: .inactive, hoursAgo: 26, parent: dispatcherName),
        FixtureSession(name: "stale tag", project: "switchboard", ghost: .clyde, state: .inactive, hoursAgo: 50, parent: dispatcherName),
    ]

    /// The seeded cast: the default one, plus (DEBUG) the long-list and
    /// dispatcher knobs'.
    private static func seededCast(_ knobs: SeedKnobs) -> [FixtureSession] {
        #if DEBUG
        return fixtureSessions + (knobs.longList ? longListSessions : []) + (knobs.dispatcher ? dispatcherThreads : [])
        #else
        return fixtureSessions
        #endif
    }

    /// Round 6 follow-up: the one session the fixture marks focused, so a
    /// capture actually exercises the sidebar's selected-row styling
    /// (the expanded list's chip, `SidebarRowChipBackground`)
    /// instead of leaving every row in its resting state. The first entry ("reconnect race", switchboard, top of
    /// Active) — same row position Flow 07's own "portfolio" occupies.
    /// Wired in by `SessionCoordinator.applyCaptureFixtureFocusIfNeeded()`,
    /// called from both `WorkspaceSidebarView.onAppear` and
    /// `SidebarRailColumn.onAppear`.
    /// `GHOSTTIES_CAPTURE_FOCUS_SESSION=<fixture session name>` picks a
    /// different one, so a capture can show that session's terminal.
    static var focusedSessionId: UUID? {
        focusedSessionId(named: env("GHOSTTIES_CAPTURE_FOCUS_SESSION"), in: sessions)
    }

    /// The named session's id; unset or unknown names fall back to the
    /// first fixture session ("reconnect race").
    static func focusedSessionId(named name: String?, in sessions: [AgentSession]) -> UUID? {
        if let name, let match = sessions.first(where: { $0.name == name }) { return match.id }
        return sessions.first?.id
    }

    /// The fixture sessions that get a real terminal surface at launch: every
    /// session the fixture shows as running, plus the focused one. A row
    /// click (`SessionCoordinator.focusSession(id:)`) only switches to a
    /// session that has a surface, so without these the terminal never
    /// changed when a row was picked.
    static var spawnedSessionIds: [UUID] {
        let focused = focusedSessionId
        // The seeded cast, not the base list: the dispatcher knob adds
        // threads, and a zip against the base list would pair the wrong rows.
        return zip(seededCast(seedKnobs), sessions).compactMap { fs, session in
            let live = fs.state != .inactive && fs.state != .error
            return live || session.id == focused ? session.id : nil
        }
    }

    static func seededSessions(_ knobs: SeedKnobs, projects: [Project]) -> [AgentSession] {
        if knobs.zeroProjects { return [] }
        let cast = seededCast(knobs)
        func castId(_ index: Int) -> UUID { fixedId(String(format: "%04d", 100 + index)) }
        let idsByName = Dictionary(cast.enumerated().map { ($1.name, castId($0)) }, uniquingKeysWith: { first, _ in first })
        return cast.enumerated().map { index, fs in
            let now = Date()
            let usesInUseTemplate = knobs.templateInUse && inUseTemplateSessionNames.contains(fs.name)
            return AgentSession(
                id: castId(index),
                name: fs.name,
                templateId: usesInUseTemplate ? inUseTemplate.id : AgentTemplate.claudeCode.id,
                projectId: projects.first { $0.name == fs.project }!.id,
                sortOrder: index,
                lastActiveAt: now.addingTimeInterval(-fs.hoursAgo * 3600),
                lastOutputAt: now.addingTimeInterval(-fs.hoursAgo * 3600),
                isNamePinned: true,
                ghostCharacter: fs.ghost,
                resume: fs.launcher.map { AgentResume(agent: .claude, sessionId: "fixture-\(fs.name)", launcher: $0) },
                parentSessionId: fs.parent.flatMap { idsByName[$0] },
                isOpen: knobs.reopen.contains(fs.name)
            )
        }
    }

    static let sessions: [AgentSession] = seededSessions(seedKnobs, projects: projects)

    /// Build the seeded `WorkspaceStore` and apply the canned indicator
    /// states — indicator state is separate, ephemeral, non-persisted
    /// per-window state, so it can't be baked into the `AgentSession`
    /// records above and has to be pushed in after construction.
    ///
    /// `SessionBucket.membership` (the Active/Inactive/Archive rule, see
    /// `git show 1c0f78b2b`) keys off `SessionStatus.isAlive`, NOT indicator
    /// state — so a fixture session also needs a `SessionStatus` pushed in,
    /// or every session lands in Archive regardless of indicator state. The
    /// status reported mirrors what the real app would set for that
    /// indicator state, so the fixture honors the rule rather than
    /// special-casing it: `.error` reports a non-alive status (a real error
    /// means the process already exited) and lands wherever the rule sends
    /// a non-alive session; every other non-`.inactive` state reports
    /// `.running` (a real open terminal), landing in Active.
    @MainActor
    static func makeStore(knobs: SeedKnobs = seedKnobs) -> WorkspaceStore {
        let seededProjects = seededProjects(knobs)
        let store = WorkspaceStore(
            testingProjects: seededProjects,
            testingSessions: seededSessions(knobs, projects: seededProjects),
            hasShownPinMigrationNotice: true,
            hasDismissedPinMigrationNotice: true
        )
        if knobs.templateInUse { store.addTemplate(inUseTemplate) }
        for (fs, session) in zip(seededCast(knobs), store.sessions) {
            store.updateIndicatorState(id: session.id, state: fs.state)
            switch fs.state {
            case .inactive:
                // Stopped this launch: a closed terminal's status. The
                // coordinator records it as started (`seedCoordinator`).
                if fs.startedThisLaunch { store.updateSessionStatus(id: session.id, status: .exited) }
            case .error:
                store.updateSessionStatus(id: session.id, status: .error(exitCode: 1))
            default:
                store.updateSessionStatus(id: session.id, status: .running)
            }
        }
        if let mode = initialSidebarMode {
            store.updateSidebarMode(mode)
        }
        // `GHOSTTIES_CAPTURE_PINNED_PROJECTS`: only the listed projects stay
        // pinned, through the same `togglePin` the menu calls.
        let env = ProcessInfo.processInfo.environment
        if env["GHOSTTIES_CAPTURE_PINNED_PROJECTS"] != nil {
            let pinned = Set(projectOrder(env["GHOSTTIES_CAPTURE_PINNED_PROJECTS"]))
            for project in store.projects where project.isPinned != pinned.contains(project.name) {
                store.togglePin(id: project.id)
            }
        }
        // Listed projects first, in the given order, through the same
        // `moveProject` a header drop calls; the rest keep their order.
        // `moveProject` keeps each project in its pin group.
        for name in projectOrder(env["GHOSTTIES_CAPTURE_PROJECT_ORDER"]).reversed() {
            guard let id = store.projects.first(where: { $0.name == name })?.id else { continue }
            store.moveProject(id: id, before: store.projects.first?.id)
        }
        return store
    }

    /// `GHOSTTIES_CAPTURE_PROJECT_ORDER`: comma-separated project names.
    static func projectOrder(_ raw: String?) -> [String] {
        (raw ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    // MARK: - Coordinator seeding (D2)

    /// Far-future output timestamp, so `indicatorState(for:)` keeps reading
    /// "producing output" instead of decaying after the 2s activity window.
    private static let alwaysRecentOutputSecondsAgo = -31_536_000

    /// Seeds the coordinator for every fixture session that is alive, then
    /// copies what the coordinator derives into the store. The Sessions tab
    /// (store cache) and the Projects tab (`coordinator.indicatorState`) then
    /// read one source, as the live app does after each 1Hz tick. Sessions
    /// the coordinator cannot derive a state for (an agent session with no
    /// evidence resolves to `.idle`, never `.waiting`) show what the live app
    /// would show. Not-alive sessions (inactive, error) fall back to the
    /// store's statuses, which `makeStore` already set.
    @MainActor
    static func seedCoordinator(_ coordinator: SessionCoordinator, store: WorkspaceStore) {
        installAttentionStoreIfNeeded(on: coordinator)
        for (fs, session) in zip(fixtureSessions, sessions) {
            switch fs.state {
            case .processing, .longRunning:
                coordinator.seedIndicatorStateForTesting(
                    id: session.id, lastOutputSecondsAgo: alwaysRecentOutputSecondsAgo)
            case .needsAttention:
                coordinator.seedIndicatorStateForTesting(
                    id: session.id, lastSurfaceTitle: "Allow this edit? (y/n)")
            case .waiting, .idle:
                coordinator.seedIndicatorStateForTesting(id: session.id)
            case .inactive, .error:
                continue
            }
            store.updateIndicatorState(id: session.id, state: coordinator.indicatorState(for: session.id))
        }
        for (fs, session) in zip(seededCast(seedKnobs), sessions) where fs.startedThisLaunch {
            coordinator.markStartedThisLaunchForCapture(id: session.id)
        }
    }

    // MARK: - Attention fixture (hover approvals, C2)

    /// `GHOSTTIES_CAPTURE_ATTENTION=1`: two switchboard sessions genuinely
    /// need you, through invented Claude hook states in a throwaway
    /// directory the coordinator reads instead of `~/.ghostties/state/`:
    /// "flaky ci" asks to run `npm test` (bounded), "deps bump" asks a
    /// question (freeform). The header then reads "2 need you".
    static var attentionKnob: Bool { env("GHOSTTIES_CAPTURE_ATTENTION") == "1" }

    private static let attentionHooks: [(session: String, hook: String)] = [
        ("flaky ci", #"{"cwd":"/tmp","hook_event_name":"PermissionRequest","session_id":"fixture-1","tool_name":"Bash","tool_input":{"command":"npm test"}}"#),
        ("deps bump", #"{"cwd":"/tmp","hook_event_name":"PreToolUse","session_id":"fixture-2","tool_name":"AskUserQuestion","tool_use_id":"fixture-tu","tool_input":{"questions":[{"question":"Which env name?","header":"Env","options":[{"label":"staging"},{"label":"prod"}],"multiSelect":false}]}}"#),
    ]

    @MainActor
    static func installAttentionStoreIfNeeded(on coordinator: SessionCoordinator) {
        guard attentionKnob, coordinator.claudeStateStoreForTesting == nil else { return }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ghostties-capture-attention-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, hook) in attentionHooks {
            guard let id = sessions.first(where: { $0.name == name })?.id else { continue }
            let json = #"{"ghosttiesSessionId":"\#(id.uuidString)","updatedAt":\#(Int(Date().timeIntervalSince1970)),"hook":\#(hook)}"#
            try? json.write(to: dir.appendingPathComponent("\(id.uuidString).json"), atomically: true, encoding: .utf8)
        }
        let claude = ClaudeStateStore(directoryURL: dir)
        claude.resumeWriterForTesting = { _, _ in }
        claude.refreshForTesting()
        coordinator.claudeStateStoreForTesting = claude
    }

    /// `GHOSTTIES_CAPTURE_APPROVALS=1`: `ApprovalFlag` reads on for this
    /// process only (the registration domain is never written to disk), so
    /// a capture can show Approve/Deny.
    static func applyApprovalsKnobIfNeeded() {
        guard env("GHOSTTIES_CAPTURE_APPROVALS") == "1" else { return }
        UserDefaults.standard.register(defaults: [ApprovalFlag.defaultsKey: true])
    }

    // MARK: - Session popover fixture

    /// `GHOSTTIES_CAPTURE_POPOVER` (`needs-bash`, `needs-edit`, `running`, `done`):
    /// force the sidebar session popover open for one fixture session,
    /// without hovering. Nil unless fixture mode is active and the value is
    /// recognised.
    enum PopoverScenario: String {
        case needsBash = "needs-bash"
        case needsEdit = "needs-edit"
        /// A freeform question (AskUserQuestion).
        case needsAsk = "needs-ask"
        case running
        case done
    }

    static var popoverScenario: PopoverScenario? {
        guard isActive,
              let raw = ProcessInfo.processInfo.environment["GHOSTTIES_CAPTURE_POPOVER"] else { return nil }
        return PopoverScenario(rawValue: raw)
    }

    /// The fixture session the popover opens over: the row already in the
    /// "needs attention" state for the approval scenarios, the focused
    /// (processing) row for `running`.
    static var popoverTargetSessionId: UUID? {
        switch popoverScenario {
        case .needsBash, .needsEdit, .needsAsk: return sessions.first { $0.name == "auth migration" }?.id
        case .running: return sessions.first?.id
        case .done: return sessions.first { $0.name == "flaky ci" }?.id
        case nil: return nil
        }
    }

    /// Invented card content for the target session — never the fixture
    /// project's real temp-directory path or any real session data.
    struct PopoverOverride {
        let approval: ClaudeState?
        var summary: SessionSummary? = nil
        var indicator: SessionIndicatorState? = nil
    }

    static func popoverOverride(for id: UUID) -> PopoverOverride? {
        guard let scenario = popoverScenario, id == popoverTargetSessionId else { return nil }
        func permission(tool: String, input: ToolInputSummary) -> ClaudeState {
            ClaudeState(
                ghosttiesSessionId: id,
                claudeSessionId: "fixture-claude-session",
                cwd: "~/work/dab",
                state: .needsPermission,
                structuredPrompt: StructuredPrompt(toolName: tool, toolUseId: nil, toolInput: input),
                updatedAt: Date()
            )
        }
        switch scenario {
        case .needsBash:
            return PopoverOverride(approval: permission(
                tool: "Bash",
                input: ToolInputSummary(command: "rm -rf build/", description: "Clean stale artifacts before rebuild")
            ))
        case .needsEdit:
            return PopoverOverride(approval: permission(
                tool: "Edit",
                input: ToolInputSummary(description: "Raise the request timeout to 30s", filePath: "src/server/config.ts")
            ))
        case .needsAsk:
            return PopoverOverride(approval: ClaudeState(
                ghosttiesSessionId: id,
                claudeSessionId: "fixture-claude-session",
                cwd: "~/work/dab",
                state: .needsInput,
                structuredPrompt: StructuredPrompt(
                    toolName: "AskUserQuestion", toolUseId: "fixture-tu",
                    toolInput: ToolInputSummary(questions: ["Which env name?"])
                ),
                updatedAt: Date()
            ), indicator: .needsAttention)
        case .running:
            return PopoverOverride(approval: nil, summary: SessionSummary(
                prompt: "fix the flaky router tests",
                currentStep: "running npm test"
            ), indicator: .processing)
        case .done:
            return PopoverOverride(approval: nil, summary: SessionSummary(
                prompt: "fix the flaky router tests",
                isDone: true
            ), indicator: .idle)
        }
    }

    /// Optional starting sidebar mode for a capture, from
    /// `GHOSTTIES_CAPTURE_SIDEBAR_MODE` (`pinned`, `collapsed`, `closed`).
    /// The fixture store never persists, so without this every capture
    /// starts pinned and the rail/closed states need synthetic keystrokes.
    private static var initialSidebarMode: SidebarMode? {
        switch ProcessInfo.processInfo.environment["GHOSTTIES_CAPTURE_SIDEBAR_MODE"] {
        case "pinned": return .pinned
        case "collapsed": return .collapsed
        case "closed": return .closed
        default: return nil
        }
    }

    // MARK: - Launch-state hooks

    // Each hook opens the app straight into a state that otherwise needs a
    // click, by calling the same action that click calls. Agents may never
    // send synthetic input, so these are the only way a headless capture
    // reaches these states. All are nil unless fixture mode is active.
    // Parsing is split out as pure functions so the env-string grammar is
    // unit-testable without launching.

    /// `GHOSTTIES_CAPTURE_COMPOSER`: `open[:delay=<s>]` (the tray "+") or
    /// `prefilled:<project>[:delay=<s>]` (a project row's "+").
    struct ComposerHook: Equatable {
        enum Target: Equatable {
            case open
            case prefilled(projectName: String)
        }
        let target: Target
        /// Seconds after the window appears. The default leaves the window
        /// time to become key; a longer delay makes the open animation
        /// visible in a recording.
        let delay: TimeInterval
        static let defaultDelay: TimeInterval = 1
    }

    /// `GHOSTTIES_CAPTURE_COMPOSER_PROJECT_SEQUENCE=<seconds>:<project>,<project>,...`:
    /// once the composer is open, every `interval` seconds the next project
    /// is typed into its field (`SessionComposerPalette.runCaptureHooks`).
    struct ComposerProjectSequence: Equatable {
        let interval: TimeInterval
        let projectNames: [String]
    }

    static func parseComposerProjectSequence(_ raw: String?) -> ComposerProjectSequence? {
        guard let raw, let split = raw.firstIndex(of: ":"),
              let interval = parsePositiveSeconds(String(raw[..<split])) else { return nil }
        let names = raw[raw.index(after: split)...].split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard !names.isEmpty, !names.contains(where: \.isEmpty) else { return nil }
        return ComposerProjectSequence(interval: interval, projectNames: names)
    }

    /// `GHOSTTIES_CAPTURE_COMPOSER_DIALS=<key>=<number>,...`: composer dial
    /// values for this launch (e.g. `ghostties.composerWitnessGlowStrength=0`).
    /// Only `ghostties.composer` keys; anything else, or a non-number, makes
    /// the whole value invalid.
    static func parseComposerDials(_ raw: String?) -> [String: Double]? {
        guard let raw, !raw.isEmpty else { return nil }
        var dials: [String: Double] = [:]
        for entry in raw.split(separator: ",", omittingEmptySubsequences: false) {
            let pair = entry.split(separator: "=", omittingEmptySubsequences: false)
            guard pair.count == 2, pair[0].hasPrefix("ghostties.composer"),
                  let value = Double(pair[1]), value.isFinite else { return nil }
            dials[String(pair[0])] = value
        }
        return dials
    }

    /// `GHOSTTIES_CAPTURE_PROJECT_SETTINGS`:
    /// `<project>[:templates-edit|:templates-delete]`.
    struct ProjectSettingsHook: Equatable {
        enum TemplateAction: Equatable {
            case none
            case edit
            case delete
        }
        let projectName: String
        let templateAction: TemplateAction
    }

    static func parseComposerHook(_ raw: String?) -> ComposerHook? {
        guard let raw else { return nil }
        var parts = raw.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        var delay = ComposerHook.defaultDelay
        if let last = parts.last, last.hasPrefix("delay=") {
            guard let seconds = parsePositiveSeconds(String(last.dropFirst("delay=".count))) else { return nil }
            delay = seconds
            parts.removeLast()
        }
        switch parts.count {
        case 1 where parts[0] == "open":
            return ComposerHook(target: .open, delay: delay)
        case 2 where parts[0] == "prefilled" && !parts[1].isEmpty:
            return ComposerHook(target: .prefilled(projectName: parts[1]), delay: delay)
        default:
            return nil
        }
    }

    static func parseProjectSettingsHook(_ raw: String?) -> ProjectSettingsHook? {
        guard let raw else { return nil }
        let parts = raw.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard let name = parts.first, !name.isEmpty else { return nil }
        switch parts.count {
        case 1: return ProjectSettingsHook(projectName: name, templateAction: .none)
        case 2 where parts[1] == "templates-edit": return ProjectSettingsHook(projectName: name, templateAction: .edit)
        case 2 where parts[1] == "templates-delete": return ProjectSettingsHook(projectName: name, templateAction: .delete)
        default: return nil
        }
    }

    /// `GHOSTTIES_CAPTURE_EXPAND_PROJECT=<project>`.
    static func parseExpandProject(_ raw: String?) -> String? {
        guard let name = raw?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return nil }
        return name
    }

    /// `GHOSTTIES_CAPTURE_SIDEBAR_TOGGLE_AFTER=<seconds>`.
    static func parseSidebarToggleAfter(_ raw: String?) -> TimeInterval? {
        raw.flatMap(parsePositiveSeconds)
    }

    /// `GHOSTTIES_CAPTURE_MORPH_STEPS=<n>:<holdMs>`: holds the sidebar at
    /// `n` evenly spaced steps of the pinned ⇄ rail morph, 0 through 1, each
    /// for `holdMs` (`WorkspaceViewContainer.applyMorphStep`), so a capture
    /// can screenshot every step without synthetic input. At least 2 steps.
    struct MorphSteps: Equatable {
        let count: Int
        let hold: TimeInterval
    }

    static func parseMorphSteps(_ raw: String?) -> MorphSteps? {
        guard let parts = raw?.split(separator: ":"), parts.count == 2,
              let count = Int(parts[0]), count >= 2,
              let holdMs = Double(parts[1]), holdMs.isFinite, holdMs > 0 else { return nil }
        return MorphSteps(count: count, hold: holdMs / 1000)
    }

    static var morphSteps: MorphSteps? { parseMorphSteps(env("GHOSTTIES_CAPTURE_MORPH_STEPS")) }

    /// `GHOSTTIES_CAPTURE_SIDEBAR_RAIL_CLOSE_PIN_AFTER=<seconds>` — drives
    /// pinned -> rail -> closed -> pinned, one step per interval.
    static func parseSidebarRailClosePinAfter(_ raw: String?) -> TimeInterval? {
        raw.flatMap(parsePositiveSeconds)
    }

    private static func parsePositiveSeconds(_ raw: String) -> TimeInterval? {
        guard let value = Double(raw), value.isFinite, value > 0 else { return nil }
        return value
    }

    private static func env(_ key: String) -> String? {
        gatedEnv(key, active: isActive, in: ProcessInfo.processInfo.environment)
    }

    /// The fixture gate: a hook's env value is visible only when fixture
    /// mode is active. Takes the environment so a test can inject it.
    static func gatedEnv(_ key: String, active: Bool, in environment: [String: String]) -> String? {
        guard active else { return nil }
        return environment[key]
    }

    static var composerHook: ComposerHook? { parseComposerHook(env("GHOSTTIES_CAPTURE_COMPOSER")) }
    /// `GHOSTTIES_CAPTURE_COMPOSER_RESUME=open`: once the composer is open,
    /// its Resume list is revealed the way ↓ does (the default list layout).
    static var composerResumeOpen: Bool { env("GHOSTTIES_CAPTURE_COMPOSER_RESUME") == "open" }
    static var composerProjectSequence: ComposerProjectSequence? {
        parseComposerProjectSequence(env("GHOSTTIES_CAPTURE_COMPOSER_PROJECT_SEQUENCE"))
    }
    static var composerDials: [String: Double] { parseComposerDials(env("GHOSTTIES_CAPTURE_COMPOSER_DIALS")) ?? [:] }
    /// `GHOSTTIES_CAPTURE_COMPOSER_TEXT=<text>`: written into the composer's
    /// field once the `GHOSTTIES_CAPTURE_COMPOSER` hook has opened it, as
    /// if typed (e.g. `theme gru`).
    static var composerText: String? { env("GHOSTTIES_CAPTURE_COMPOSER_TEXT") }
    /// `GHOSTTIES_CAPTURE_THEME_SELECT=<index>`: the composer theme result
    /// selected (and previewed) after the text, as an arrow key would.
    static var themeSelection: Int? { env("GHOSTTIES_CAPTURE_THEME_SELECT").flatMap { Int($0) } }
    /// `GHOSTTIES_CAPTURE_THEME_BENCH=<steps>[:<ms>]`: after the selection,
    /// steps it right `steps` times, `ms` apart (default 500; 30 is a held
    /// key), through the arrow key's own path, so the preview latency log
    /// has samples without synthetic input.
    static var themeBench: (steps: Int, interval: TimeInterval)? {
        guard let parts = env("GHOSTTIES_CAPTURE_THEME_BENCH")?.split(separator: ":"),
              let steps = parts.first.flatMap({ Int($0) }) else { return nil }
        let ms = parts.count > 1 ? Double(parts[1]) ?? 500 : 500
        return (steps, ms / 1000)
    }
    /// `GHOSTTIES_CAPTURE_THEME_PRESENTATION=chips|grid`: the composer theme
    /// picker's presentation for this launch, written to the fixture's
    /// throwaway defaults suite, never the Dev app's domain.
    static func applyThemePresentation() {
        guard let raw = env("GHOSTTIES_CAPTURE_THEME_PRESENTATION"),
              let presentation = ComposerThemePresentation(rawValue: raw) else { return }
        presentation.save(to: defaults(fixtureActive: true))
    }
    static var projectSettingsHook: ProjectSettingsHook? {
        parseProjectSettingsHook(env("GHOSTTIES_CAPTURE_PROJECT_SETTINGS"))
    }
    static var expandProjectName: String? { parseExpandProject(env("GHOSTTIES_CAPTURE_EXPAND_PROJECT")) }
    static var sidebarRailClosePinAfter: TimeInterval? {
        parseSidebarRailClosePinAfter(env("GHOSTTIES_CAPTURE_SIDEBAR_RAIL_CLOSE_PIN_AFTER"))
    }
    static var sidebarToggleAfter: TimeInterval? {
        parseSidebarToggleAfter(env("GHOSTTIES_CAPTURE_SIDEBAR_TOGGLE_AFTER"))
    }
    /// `GHOSTTIES_CAPTURE_RAIL_REVEAL_AFTER=<seconds>`: on the rail, reveal
    /// the sidebar as a completed hover dwell would (`RailHoverReveal.revealNow`),
    /// so the revealed state can be captured without a pointer. Pair with
    /// `GHOSTTIES_CAPTURE_SIDEBAR_MODE=collapsed`.
    static var railRevealAfter: TimeInterval? {
        env("GHOSTTIES_CAPTURE_RAIL_REVEAL_AFTER").flatMap(parsePositiveSeconds)
    }
    /// `GHOSTTIES_CAPTURE_REVEAL_STYLE=push|overlay`: seeds the rail reveal's
    /// style dial in the fixture's throwaway suite (`fixtureDefaults`).
    static func parseRevealStyle(_ raw: String?) -> RailRevealStyle? {
        raw.flatMap(RailRevealStyle.init(rawValue:))
    }
    static var revealStyle: RailRevealStyle? { parseRevealStyle(env("GHOSTTIES_CAPTURE_REVEAL_STYLE")) }

    /// `GHOSTTIES_CAPTURE_RAIL_REVEAL_COLLAPSE_AFTER=<seconds>`: that long
    /// after the `RAIL_REVEAL_AFTER` reveal, the pointer "leaves"
    /// (`RailHoverReveal.pointerExited`: exit grace, then the collapse).
    static var railRevealCollapseAfter: TimeInterval? {
        parseRailRevealCollapseAfter(env("GHOSTTIES_CAPTURE_RAIL_REVEAL_COLLAPSE_AFTER"))
    }

    static func parseRailRevealCollapseAfter(_ raw: String?) -> TimeInterval? {
        raw.flatMap(parsePositiveSeconds)
    }

    /// `GHOSTTIES_CAPTURE_HOVER_REVEAL_LOOP=<seconds>`: with the sidebar
    /// closed (`GHOSTTIES_CAPTURE_SIDEBAR_MODE=closed`) and the "Hover shows
    /// full sidebar" dial seeded ON, that long after launch the closed edge
    /// strip's reveal runs (its `mouseEntered` path), then after
    /// `hoverRevealLoopHold` its close (its `mouseExited` path), then another
    /// hold; `hoverRevealLoopCycles` times.
    static var hoverRevealLoopStart: TimeInterval? {
        env("GHOSTTIES_CAPTURE_HOVER_REVEAL_LOOP").flatMap(parsePositiveSeconds)
    }
    /// Each hold, open or closed: the 300ms animation plus ~1s at rest.
    static let hoverRevealLoopHold: TimeInterval = 1.3
    static let hoverRevealLoopCycles = 3

    /// `GHOSTTIES_CAPTURE_SELECT_SEQUENCE=<seconds>:<steps>`: every
    /// `interval` seconds, focus the session `steps` places along the
    /// shortcut order (Cmd+Shift+], wrapping), in any sidebar mode.
    struct SelectSequence: Equatable {
        let interval: TimeInterval
        let steps: Int
    }

    static let selectSequenceTicks = 12

    static func parseSelectSequence(_ raw: String?) -> SelectSequence? {
        guard let parts = raw?.split(separator: ":", omittingEmptySubsequences: false), parts.count == 2,
              let interval = parsePositiveSeconds(String(parts[0])),
              let steps = Int(parts[1]), steps != 0 else { return nil }
        return SelectSequence(interval: interval, steps: steps)
    }

    static var selectSequence: SelectSequence? { parseSelectSequence(env("GHOSTTIES_CAPTURE_SELECT_SEQUENCE")) }
    /// `GHOSTTIES_CAPTURE_MIX_FREEZE_MS=<ms>`: the selected-row mix's clock
    /// (`SelectedRowMixDriver`) stops that many ms into each selection
    /// event, so a capture holds one mid-event frame.
    static let mixFreezeMs: Double? = env("GHOSTTIES_CAPTURE_MIX_FREEZE_MS").flatMap(Double.init)

    /// `GHOSTTIES_CAPTURE_NEW_TAB=<project>:<seconds>`: after `seconds`, a
    /// new session in that project takes the canvas the way a new tab does
    /// (`SessionCoordinator.insertSessionForCapture`), without a terminal.
    struct NewTab: Equatable {
        let projectName: String
        let delay: TimeInterval
    }

    static var newTab: NewTab? {
        guard let parts = env("GHOSTTIES_CAPTURE_NEW_TAB")?.split(separator: ":", omittingEmptySubsequences: false), parts.count == 2,
              let delay = parsePositiveSeconds(String(parts[1])) else { return nil }
        return NewTab(projectName: String(parts[0]), delay: delay)
    }

    /// `GHOSTTIES_CAPTURE_FOLD_TOGGLE=<project>:<seconds>`: every `interval`
    /// seconds (`foldToggleCycles` times), toggle that project's accordion
    /// fold as its header click does. Projects tab.
    struct FoldToggle: Equatable {
        let projectName: String
        let interval: TimeInterval
    }

    static let foldToggleCycles = 6

    static func parseFoldToggle(_ raw: String?) -> FoldToggle? {
        guard let raw, let split = raw.lastIndex(of: ":") else { return nil }
        let name = String(raw[..<split]).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, let interval = parsePositiveSeconds(String(raw[raw.index(after: split)...])) else { return nil }
        return FoldToggle(projectName: name, interval: interval)
    }

    static var foldToggle: FoldToggle? { parseFoldToggle(env("GHOSTTIES_CAPTURE_FOLD_TOGGLE")) }

    /// `GHOSTTIES_CAPTURE_TRAY_HOVER=<SidebarTrayItem.id>` (e.g. `newSession`):
    /// draws that tray button's hover highlight without a pointer, so the
    /// hovered state can be captured without synthetic input.
    static var trayHoverItemId: String? { env("GHOSTTIES_CAPTURE_TRAY_HOVER").flatMap { $0.isEmpty ? nil : $0 } }
    /// `GHOSTTIES_CAPTURE_SIDEBAR_ICONS=none|small|large`: Settings >
    /// Appearance > Sidebar's Icons for this capture (`SidebarRowIcons`),
    /// without writing the setting anywhere.
    static var sidebarIcons: SidebarRowIcons? { env("GHOSTTIES_CAPTURE_SIDEBAR_ICONS").flatMap(SidebarRowIcons.init(rawValue:)) }
    /// `GHOSTTIES_CAPTURE_SIDEBAR_TEXT=standard|detailed`: the Sidebar
    /// Text setting for this capture (`SidebarRowText`).
    static var sidebarText: SidebarRowText? { env("GHOSTTIES_CAPTURE_SIDEBAR_TEXT").flatMap(SidebarRowText.init(rawValue:)) }
    #if DEBUG
    /// `GHOSTTIES_CAPTURE_HEADER_HOVER=<project>[,<project>]`: draws those
    /// one-view project headers' hover state (the quick-create "+" chip)
    /// without a pointer. A trailing `!` on a name (`wren!`) also draws the
    /// chip as it is under the pointer.
    static var headerHoverProjects: Set<String> { Set(projectOrder(env("GHOSTTIES_CAPTURE_HEADER_HOVER"))) }
    #endif
    /// `GHOSTTIES_CAPTURE_BACKGROUND=1`: the capture app never activates
    /// itself (`suppressActivation`), and opens its first window at launch
    /// instead of on first activation (`AppDelegate`), so a capture launched
    /// with `open -g` never takes focus or keystrokes from the app in use.
    static var staysInBackground: Bool { env("GHOSTTIES_CAPTURE_BACKGROUND") == "1" }

    /// Turns every `NSApp.activate(ignoringOtherApps:)` into a no-op for
    /// this process. Called once at launch, only when `staysInBackground`.
    @MainActor static func suppressActivation() {
        guard let original = class_getInstanceMethod(NSApplication.self, #selector(NSApplication.activate(ignoringOtherApps:))),
              let replacement = class_getInstanceMethod(NSApplication.self, #selector(NSApplication.captureBackground_activate(ignoringOtherApps:)))
        else { return }
        method_exchangeImplementations(original, replacement)
    }

    /// `GHOSTTIES_CAPTURE_WINDOW_SIZE=<width>x<height>` (points, e.g.
    /// `900x500`): the content size the first workspace window is set to
    /// once it is up, so a capture can show a short window.
    static var windowContentSize: CGSize? { parseWindowContentSize(env("GHOSTTIES_CAPTURE_WINDOW_SIZE")) }

    static func parseWindowContentSize(_ raw: String?) -> CGSize? {
        guard let parts = raw?.lowercased().split(separator: "x"), parts.count == 2,
              let width = Double(parts[0]), let height = Double(parts[1]),
              width > 0, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }

    /// `GHOSTTIES_CAPTURE_WINDOW_SIZE_SEQUENCE=<seconds>:<w>x<h>,<w>x<h>,...`:
    /// every `interval` seconds after the window is up, its content size is
    /// set to the next one, so a capture can show the composer as the
    /// window shrinks and grows.
    struct WindowSizeSequence: Equatable {
        let interval: TimeInterval
        let sizes: [CGSize]
    }

    static var windowSizeSequence: WindowSizeSequence? {
        parseWindowSizeSequence(env("GHOSTTIES_CAPTURE_WINDOW_SIZE_SEQUENCE"))
    }

    /// One bad size makes the whole value invalid.
    static func parseWindowSizeSequence(_ raw: String?) -> WindowSizeSequence? {
        guard let raw, let split = raw.firstIndex(of: ":"),
              let interval = parsePositiveSeconds(String(raw[..<split])) else { return nil }
        let sizes = raw[raw.index(after: split)...].split(separator: ",", omittingEmptySubsequences: false)
            .map { parseWindowContentSize(String($0)) }
        guard !sizes.isEmpty, !sizes.contains(nil) else { return nil }
        return WindowSizeSequence(interval: interval, sizes: sizes.compactMap { $0 })
    }

    /// `GHOSTTIES_CAPTURE_REDUCE_MOTION=1`: the composer behaves as it does
    /// with the Mac's Reduce Motion setting on, for this launch only.
    static var reduceMotion: Bool { env("GHOSTTIES_CAPTURE_REDUCE_MOTION") == "1" }
    /// `GHOSTTIES_CAPTURE_SETTINGS`: opens the Settings window shortly after
    /// launch, on one pane, so it can be captured without a keystroke:
    /// `general`, `appearance` (also `1`), `sidebar`, `templates`, `mcp`,
    /// `project:<name>` (a fixture project; unknown names open the window
    /// on its last pane). `app` and `projects[:<name>]` are the old names.
    static var settingsHook: SettingsHook? { parseSettingsHook(env("GHOSTTIES_CAPTURE_SETTINGS")) }

    enum SettingsHook: Equatable {
        case pane(SettingsPane)
        case project(name: String)
    }

    static func parseSettingsHook(_ raw: String?) -> SettingsHook? {
        switch raw {
        case nil: return nil
        case "general", "app": return .pane(.general)
        case "appearance", "1": return .pane(.appearance)
        case "sidebar": return .pane(.sidebar)
        case "templates": return .pane(.templates)
        case "mcp": return .pane(.mcpSources)
        case "projects": return .pane(.general)
        case let value? where value.hasPrefix("project:") || value.hasPrefix("projects:"):
            let name = String(value.drop(while: { $0 != ":" }).dropFirst())
            return name.isEmpty ? nil : .project(name: name)
        default: return nil
        }
    }

    /// `GHOSTTIES_CAPTURE_SETTINGS_ICONS=<from>,<to>,<seconds>`: Settings >
    /// Sidebar sets Icons to `from` when it appears and to `to` `seconds`
    /// later, through the pane's own control binding, so a capture shows
    /// the preview strip redraw. The stored value from before is put back
    /// `seconds` after that (the capture domain is shared by worktrees).
    struct SettingsIconsFlip: Equatable {
        let from: SidebarRowIcons
        let to: SidebarRowIcons
        let delay: TimeInterval
    }

    static var settingsIconsFlip: SettingsIconsFlip? { parseSettingsIconsFlip(env("GHOSTTIES_CAPTURE_SETTINGS_ICONS")) }

    static func parseSettingsIconsFlip(_ raw: String?) -> SettingsIconsFlip? {
        let parts = (raw ?? "").split(separator: ",").map(String.init)
        guard parts.count == 3,
              let from = SidebarRowIcons(rawValue: parts[0]),
              let to = SidebarRowIcons(rawValue: parts[1]),
              let delay = parsePositiveSeconds(parts[2]) else { return nil }
        return SettingsIconsFlip(from: from, to: to, delay: delay)
    }

    /// `GHOSTTIES_CAPTURE_PROJECT_ICON=<project>=<png path>[,<project>=<png path>…]`:
    /// the projects pane's Choose Image… for each listed fixture project,
    /// with that file, as if picked in the open panel.
    struct ProjectIcon: Equatable {
        let projectName: String
        let path: String
    }

    static var projectIconHooks: [ProjectIcon] { parseProjectIcons(env("GHOSTTIES_CAPTURE_PROJECT_ICON")) }

    /// Entries without a `=`, or with an empty name or path, are skipped.
    static func parseProjectIcons(_ raw: String?) -> [ProjectIcon] {
        (raw ?? "").split(separator: ",").compactMap { entry in
            guard let split = entry.firstIndex(of: "=") else { return nil }
            let name = entry[..<split].trimmingCharacters(in: .whitespaces)
            let path = entry[entry.index(after: split)...].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !path.isEmpty else { return nil }
            return ProjectIcon(projectName: name, path: path)
        }
    }

    /// `GHOSTTIES_CAPTURE_THEME_PICKS=<light>|<dark>`: the Appearance pick
    /// for this launch, written to the fixture's throwaway defaults suite
    /// (`SidebarDialTuning.store`), never the Dev app's domain.
    static func applyThemePicks() {
        guard let raw = env("GHOSTTIES_CAPTURE_THEME_PICKS") else { return }
        let sides = raw.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard sides.count == 2 else { return }
        GhosttiesThemePicks(light: sides[0].isEmpty ? nil : sides[0], dark: sides[1].isEmpty ? nil : sides[1])
            .save(to: defaults(fixtureActive: true))
    }

    /// `GHOSTTIES_CAPTURE_APPEARANCE=light|dark`: the launch value of
    /// `SidebarAppearancePreview`, so a capture can show either glass set
    /// regardless of the terminal theme.
    static var appearancePreview: String? { env("GHOSTTIES_CAPTURE_APPEARANCE") }
    /// `GHOSTTIES_CAPTURE_SIDEBAR_TAB=projects|sessions`: the sidebar tab
    /// for this launch. Set in the process's volatile argument domain, which
    /// outranks the persistent one and is never written to disk, so the
    /// capture shows the tab without touching the Dev app's saved tab.
    static func applySidebarTabOverride() {
        guard isActive, let raw = env("GHOSTTIES_CAPTURE_SIDEBAR_TAB"),
              let tab = SidebarTab(rawValue: raw) else { return }
        var arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        arguments["ghostties.sidebarTab"] = tab.rawValue
        // Setting a volatile domain that already exists raises; replace it.
        UserDefaults.standard.removeVolatileDomain(forName: UserDefaults.argumentDomain)
        UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
    }

    /// Each hook fires once per process. The views that host them re-appear
    /// (a rail/pinned toggle remounts the sidebar), and a second firing would
    /// re-select or re-open state the capture didn't ask for.
    @MainActor private static var firedHooks: Set<String> = []
    @MainActor static func claimHook(_ key: String) -> Bool {
        firedHooks.insert(key).inserted
    }

    #endif

    // MARK: - Transcript Script Writer

    /// Writes `script` to a uniquely-named launcher script under
    /// `~/.ghostties/cache/launchers` (the same directory and permissions
    /// the real launch-banner script mechanism already uses — see
    /// `SessionCoordinator.captureFixtureCommand(for:)` and
    /// `createSession`'s banner-script block) and returns its path. Shared
    /// by every surface-creation call site that needs to substitute a
    /// canned transcript for a real shell while fixture mode is active:
    /// `SessionCoordinator.createSession` (session rows) and
    /// `TerminalController.init` (the default/untitled window opened at
    /// cold launch, before any Ghosties project or session is picked).
    /// Falls back to `/bin/true` (an inert, silent no-op) if the write
    /// fails, so a broken fixture never accidentally falls through to a
    /// real shell and leaks real state.
    static func writeTranscriptScript(id: String, script: String) -> String {
        let scriptDir = ("~/.ghostties/cache/launchers" as NSString).expandingTildeInPath
        let fm = FileManager.default
        if !fm.fileExists(atPath: scriptDir) {
            try? fm.createDirectory(atPath: scriptDir, withIntermediateDirectories: true, attributes: [
                .posixPermissions: 0o700,
            ])
        }
        let scriptPath = (scriptDir as NSString).appendingPathComponent("capture-fixture-\(id).sh")
        guard (try? script.write(toFile: scriptPath, atomically: true, encoding: .utf8)) != nil else {
            return "/bin/true"
        }
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptPath)
        return scriptPath
    }

    // MARK: - Canned Terminal Transcripts

    /// The script a fixture session's terminal runs: that session's own
    /// transcript from `sessionTranscripts`, so selecting a different row
    /// shows a different terminal. Any session the fixture didn't seed (one
    /// created during a capture) gets `newSessionTranscript`.
    static func transcriptScript(forSessionId id: UUID?) -> String {
        #if DEBUG
        if let id, let name = sessions.first(where: { $0.id == id })?.name,
           let body = sessionTranscripts[name] {
            return script(body)
        }
        #endif
        return script(newSessionTranscript)
    }

    /// The cold-launch window shows the focused fixture session's transcript,
    /// so the terminal matches the row the sidebar marks selected.
    static var defaultWindowTranscriptScript: String {
        #if DEBUG
        return transcriptScript(forSessionId: focusedSessionId)
        #else
        return script(newSessionTranscript)
        #endif
    }

    static func script(_ body: String) -> String {
        "#!/bin/zsh\nclear\n" + banner + "printf '\\n'\n" + body + "printf '\\n'\nexec cat > /dev/null\n"
    }

    /// `printf` lines for a bold box. Padding is computed from each row's
    /// `plain` (visible) text, so every row is the same cell width whatever
    /// escapes `styled` carries. Rows must not contain `'` or `%`.
    static func boxLines(_ rows: [(plain: String, styled: String)], minWidth: Int = 0) -> String {
        let inner = max(minWidth, rows.map(\.plain.count).max() ?? 0)
        let rule = String(repeating: "─", count: inner + 2)
        var out = #"printf '\033[1m╭"# + rule + #"╮\033[0m\n'"# + "\n"
        for row in rows {
            let pad = String(repeating: " ", count: inner - row.plain.count)
            out += #"printf '\033[1m│\033[0m "# + row.styled + pad + #" \033[1m│\033[0m\n'"# + "\n"
        }
        out += #"printf '\033[1m╰"# + rule + #"╯\033[0m\n'"# + "\n"
        return out
    }

    private static let banner = boxLines(
        [(plain: "✻ Claude Code", styled: #"\033[35m✻\033[0m\033[1m Claude Code\033[0m"#)],
        minWidth: 39
    )

    /// A session the fixture didn't seed: an empty Claude Code prompt.
    static let newSessionTranscript = #"""
        printf '\033[2m  Try "fix the flaky test in dispatch"\033[0m\n'

        """#

    /// One canned transcript per fixture session (all 11), keyed by session name
    /// (fixture names are unique). Invented engineering work scoped to each
    /// fixture project; no real hostname or path, links only under
    /// github.com/example. Each fits a 1280x705pt window without scrolling
    /// the banner away. A live state ends mid-work, a done one ends on the
    /// result, the needs-you one ends on a permission prompt.
    static let sessionTranscripts: [String: String] = [
        "reconnect race": #"""
            printf '\033[1m> \033[0mFix the race condition in the reconnect handler and add a regression test\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Read(sync/reconnect.go)\n'
            printf '  \033[2m⎿  Read 142 lines\033[0m\n'
            printf '\n'
            printf '\033[35m⏺\033[0m I see it — the retry loop swaps the socket without holding the\n'
            printf '  connection lock, so a concurrent Send() can grab a half-closed fd.\n'
            printf '  Checking the call sites before widening the lock scope.\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Search(pattern: "reconnect(", path: "sync/")\n'
            printf '  \033[2m⎿  Found 3 matches across 2 files\033[0m\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Edit(sync/reconnect.go)\n'
            printf '  \033[2m⎿  Updated sync/reconnect.go with 8 additions and 2 removals\033[0m\n'
            printf '  \033[2m     41\033[0m   func (c *Client) reconnect(ctx context.Context) error {\n'
            printf '  \033[2m42\033[0m \033[31m-\033[0m    c.socket = nil\n'
            printf '  \033[2m43\033[0m \033[32m+\033[0m    c.mu.Lock()\n'
            printf '  \033[2m44\033[0m \033[32m+\033[0m    defer c.mu.Unlock()\n'
            printf '  \033[2m45\033[0m \033[32m+\033[0m    old := c.socket\n'
            printf '  \033[2m46\033[0m \033[32m+\033[0m    c.socket = nil\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Write(sync/reconnect_test.go)\n'
            printf '  \033[2m⎿  Wrote 38 lines\033[0m\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Bash(go test ./sync/... -run TestReconnect -race -v)\n'
            printf '  \033[2m⎿  === RUN   TestReconnect_ConcurrentSend\033[0m\n'
            printf '\n'
            printf '\033[35m✻ Running tests…\033[0m \033[2m(14s · esc to interrupt)\033[0m\n'

            """#,
        "rate limiter": #"""
            printf '\033[1m> \033[0mAdd a token-bucket rate limiter to the public API, 100 requests a minute per key\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Search(pattern: "func .*Middleware", path: "middleware/")\n'
            printf '  \033[2m⎿  Found 4 matches across 3 files\033[0m\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Read(middleware/chain.go)\n'
            printf '  \033[2m⎿  Read 64 lines\033[0m\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Plan: a per-key token bucket in middleware/ratelimit.go, refilled\n'
            printf '  lazily on each request and wired in after auth, so the key is\n'
            printf '  already resolved. An empty bucket answers 429 with Retry-After.\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Write(middleware/ratelimit.go)\n'
            printf '  \033[2m⎿  Wrote 71 lines\033[0m\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Edit(middleware/ratelimit.go)\n'
            printf '  \033[2m⎿  Updated middleware/ratelimit.go with 5 additions and 1 removal\033[0m\n'
            printf '  \033[2m     28\033[0m   func (l *Limiter) Allow(key string) bool {\n'
            printf '  \033[2m29\033[0m \033[31m-\033[0m    b := l.buckets[key]\n'
            printf '  \033[2m29\033[0m \033[32m+\033[0m    l.mu.Lock()\n'
            printf '  \033[2m30\033[0m \033[32m+\033[0m    defer l.mu.Unlock()\n'
            printf '  \033[2m31\033[0m \033[32m+\033[0m    b, ok := l.buckets[key]\n'
            printf '  \033[2m32\033[0m \033[32m+\033[0m    if !ok {\n'
            printf '  \033[2m33\033[0m \033[32m+\033[0m        b = newBucket(l.rate, l.burst)\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Edit(middleware/chain.go)\n'
            printf '\n'
            printf '\033[35m✻ Editing…\033[0m \033[2m(6s · esc to interrupt)\033[0m\n'

            """#,
        "flaky ci": #"""
            printf '\033[1m> \033[0mTestDispatch_Timeout fails about 1 in 10 CI runs. Find out why and fix it\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Bash(go test ./dispatch/... -run TestDispatch_Timeout -count=50)\n'
            printf '  \033[2m⎿  --- FAIL: TestDispatch_Timeout (0.21s)\033[0m\n'
            printf '  \033[2m       dispatch_test.go:88: expected ErrTimeout, got <nil>\033[0m\n'
            printf '  \033[2m   FAIL  4 of 50 runs\033[0m\n'
            printf '\n'
            printf '\033[35m⏺\033[0m The test sleeps 200ms and expects a 200ms timeout to have fired.\n'
            printf '  On a loaded runner the timer and the sleep race. It needs a clock\n'
            printf '  the test controls, not wall time.\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Edit(dispatch/dispatch.go)\n'
            printf '  \033[2m⎿  Updated dispatch/dispatch.go with 3 additions and 2 removals\033[0m\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Edit(dispatch/dispatch_test.go)\n'
            printf '  \033[2m⎿  Updated dispatch/dispatch_test.go with 9 additions and 4 removals\033[0m\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Bash(go test ./dispatch/... -run TestDispatch_Timeout -count=500)\n'
            printf '  \033[2m⎿  ok      switchboard/dispatch    1.904s\033[0m\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Bash(gh workflow run ci.yml --ref fix/dispatch-clock)\n'
            printf '  \033[2m⎿  \033[0m\033[32m✓\033[0m\033[2m ci #812   \033[0m\033[32m✓\033[0m\033[2m ci #813   \033[0m\033[32m✓\033[0m\033[2m ci #814\033[0m\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Fixed. Dispatch now takes a Clock, and the test advances a fake\n'
            printf '  clock past the deadline instead of sleeping.\n'
            printf '  CI green on 3 consecutive runs.\n'

            """#,
        "deps bump": #"""
            printf '\033[1m> \033[0mBump our Go dependencies, minor versions only, and make sure tests pass\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Bash(go list -m -u all)\n'
            printf '  \033[2m⎿  github.com/example/pgx v1.14.2 [v1.15.0]\033[0m\n'
            printf '  \033[2m   github.com/example/zap v1.26.0 [v1.27.1]\033[0m\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Bash(go get -u ./... && go mod tidy)\n'
            printf '  \033[2m⎿  go: upgraded github.com/example/pgx v1.14.2 => v1.15.0\033[0m\n'
            printf '  \033[2m   go: upgraded github.com/example/zap v1.26.0 => v1.27.1\033[0m\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Bash(go test ./...)\n'
            printf '  \033[2m⎿  ok      switchboard/api         0.512s\033[0m\n'
            printf '  \033[2m   ok      switchboard/dispatch    0.204s\033[0m\n'
            printf '  \033[2m   ok      switchboard/sync        0.331s\033[0m\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Bumped pgx to v1.15.0 and zap to v1.27.1. All tests pass.\n'

            """#,
        "offline sync": #"""
            printf '\033[1m> \033[0mEdits queued offline overwrite newer server changes on reconnect. Fix it\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Read(sync/queue.ts)\n'
            printf '  \033[2m⎿  Read 188 lines\033[0m\n'
            printf '\n'
            printf '\033[35m⏺\033[0m The queue replays edits blindly. Each edit needs the server revision\n'
            printf '  it was based on, so a stale edit can be detected and merged.\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Edit(sync/queue.ts)\n'
            printf '  \033[2m⎿  Updated sync/queue.ts with 14 additions and 3 removals\033[0m\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Write(sync/resolve.ts)\n'
            printf '  \033[2m⎿  Wrote 52 lines\033[0m\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Bash(npm test -- sync)\n'
            printf '  \033[2m⎿  PASS  sync/queue.test.ts (9 tests)\033[0m\n'
            printf '  \033[2m   PASS  sync/resolve.test.ts (6 tests)\033[0m\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Bash(gh pr create --title "fix: resolve offline edit conflicts by revision")\n'
            printf '  \033[2m⎿  https://github.com/example/fieldwork/pull/88\033[0m\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Done. Stale edits now carry their base revision. Field-level changes\n'
            printf '  merge; a true conflict keeps the server value and flags the edit.\n'

            """#,
        "auth migration": #"""
            printf '\033[1m> \033[0mMove session storage from the sessions table to signed JWTs\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Read(migrations/0041_sessions_index.sql)\n'
            printf '  \033[2m⎿  Read 12 lines\033[0m\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Write(migrations/0042_sessions_to_jwt.sql)\n'
            printf '  \033[2m⎿  Wrote 27 lines\033[0m\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Edit(auth/session.go)\n'
            printf '  \033[2m⎿  Updated auth/session.go with 31 additions and 18 removals\033[0m\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Bash(go test ./auth/...)\n'
            printf '  \033[2m⎿  ok      atlas-api/auth    0.418s\033[0m\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Code and tests are ready. Next, apply the migration to the local\n'
            printf '  database.\n'
            printf '\n'

            """# + boxLines([
                (plain: "Bash command", styled: #"\033[1mBash command\033[0m"#),
                (plain: "", styled: ""),
                (plain: "  psql -f migrations/0042_sessions_to_jwt.sql", styled: "  psql -f migrations/0042_sessions_to_jwt.sql"),
                (plain: "  Apply migration 0042: move sessions to JWT", styled: #"\033[2m  Apply migration 0042: move sessions to JWT\033[0m"#),
                (plain: "", styled: ""),
                (plain: "Do you want to proceed?", styled: "Do you want to proceed?"),
                (plain: "❯ 1. Yes", styled: #"\033[36m❯ 1. Yes\033[0m"#),
                (plain: "  2. Yes, and do not ask again for psql commands", styled: "  2. Yes, and do not ask again for psql commands"),
                (plain: "  3. No, and tell Claude what to do differently (esc)", styled: "  3. No, and tell Claude what to do differently (esc)"),
            ]),
        "chart polish": #"""
            printf '\033[1m> \033[0mTighten the axis labels on the latency chart and fix the legend overlap\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Edit(src/charts/LatencyChart.tsx)\n'
            printf '  \033[2m⎿  Updated src/charts/LatencyChart.tsx with 5 additions and 3 removals\033[0m\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Bash(npm test -- LatencyChart)\n'
            printf '  \033[2m⎿  PASS  src/charts/LatencyChart.test.tsx (4 tests)\033[0m\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Axis labels now use compact units (1.2k, 340ms) and the legend sits\n'
            printf '  below the plot, clear of the p99 line.\n'

            """#,
        "docs pass": #"""
            printf '\033[1m> \033[0mThe README install steps are out of date. Update them for v2\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Edit(README.md)\n'
            printf '  \033[2m⎿  Updated README.md with 11 additions and 14 removals\033[0m\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Install now takes one command, and the old config migration\n'
            printf '  steps moved to docs/upgrading.md.\n'

            """#,
        "build fix": #"""
            printf '\033[1m> \033[0mThe release build fails on the asset step. Fix it\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Bash(make release)\n'
            printf '  \033[2m⎿  \033[0m\033[31merror: assets/manifest.json: unexpected end of JSON input\033[0m\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Read(assets/manifest.json)\n'
            printf '  \033[2m⎿  Read 0 lines\033[0m\n'
            printf '\n'
            printf '\033[31mProcess exited with code 1\033[0m\n'

            """#,
        "release notes": #"""
            printf '\033[1m> \033[0mDraft release notes for v1.8 from the merged PRs\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Bash(gh pr list --state merged --base main --limit 30)\n'
            printf '  \033[2m⎿  23 pull requests\033[0m\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Write(CHANGELOG.md)\n'
            printf '  \033[2m⎿  Wrote 19 lines\033[0m\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Drafted v1.8: 4 features, 9 fixes, grouped by area.\n'

            """#,
        "icon pass": #"""
            printf '\033[1m> \033[0mExport the new toolbar icons at 1x and 2x\n'
            printf '\n'
            printf '\033[35m⏺\033[0m Bash(npm run icons)\n'
            printf '  \033[2m⎿  Exported 24 icons to public/icons\033[0m\n'
            printf '\n'
            printf '\033[35m⏺\033[0m All 12 toolbar icons exported at 1x and 2x.\n'

            """#,
    ]
}

#if DEBUG
extension NSApplication {
    /// `CaptureFixture.suppressActivation`: activation does nothing.
    @objc fileprivate func captureBackground_activate(ignoringOtherApps flag: Bool) {}
}
#endif
