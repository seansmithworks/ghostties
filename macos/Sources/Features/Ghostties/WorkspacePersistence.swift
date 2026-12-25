import Foundation
import OSLog
import GhosttiesCore

/// Reads and writes workspace state (projects) to a JSON file
/// at ~/Library/Application Support/Ghostties/workspace.json (release),
/// ~/Library/Application Support/Ghostties Dev/workspace.json (dev build), or
/// ~/Library/Application Support/Ghostties Demo/workspace.json (demo build).
/// Partitioning by bundle ID keeps dev, demo, and release state separate so
/// they can coexist on the same machine. Any bundle ID this mapping doesn't
/// recognize gets its own isolated folder rather than falling through to the
/// release folder — see `directoryName(forBundleId:)`.
struct WorkspacePersistence {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.seansmithdesign.ghostties",
        category: "WorkspacePersistence"
    )

    /// The directory name for workspace data, derived from a bundle ID.
    /// - Exact `com.seansmithdesign.ghostties` (or nil/empty) → `Ghostties`
    ///   (the real release workspace).
    /// - Suffix `.dev` or `.debug` → `Ghostties Dev`.
    /// - Suffix `.demo` → `Ghostties Demo`.
    /// - Any other bundle ID → an isolated `Ghostties (<bundleId>)` folder
    ///   that is never the release folder. This is what keeps an unrecognized
    ///   or future rebundled variant (e.g. a demo-capture build) from
    ///   silently reading/writing Sean's real workspace.json.
    static func directoryName(forBundleId bundleId: String?) -> String {
        let bundleId = bundleId ?? ""
        if bundleId.isEmpty || bundleId == "com.seansmithdesign.ghostties" {
            return "Ghostties"
        }
        if bundleId.hasSuffix(".dev") || bundleId.hasSuffix(".debug") {
            return "Ghostties Dev"
        }
        if bundleId.hasSuffix(".demo") {
            return "Ghostties Demo"
        }
        return "Ghostties (\(bundleId))"
    }

    private static var directoryName: String {
        directoryName(forBundleId: Bundle.main.bundleIdentifier)
    }

    /// The directory where workspace data is stored. Honors
    /// `GHOSTTIES_STATE_DIR` when set to a non-empty value, so a UI test or
    /// lab launch can isolate `workspace.json` from the real user's state
    /// without touching the shipping path. Unset/empty → unaffected, exactly
    /// today's bundle-ID-derived Application Support path.
    static var directory: URL {
        directory(env: ProcessInfo.processInfo.environment)
    }

    /// `directory` with the environment injected, so a test can exercise the
    /// override without mutating the process-wide environment.
    static func directory(env: [String: String]) -> URL {
        if let raw = env["GHOSTTIES_STATE_DIR"],
           !raw.isEmpty {
            let expanded = (raw as NSString).expandingTildeInPath
            let overrideURL = URL(fileURLWithPath: expanded, isDirectory: true)
            do {
                try FileManager.default.createDirectory(
                    at: overrideURL,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
                return overrideURL
            } catch {
                logger.error("GHOSTTIES_STATE_DIR override (\(expanded, privacy: .public)) unusable: \(error.localizedDescription) — falling back to default state directory")
            }
        }
        // An XCTest host shares Dev's bundle id, so the default path below is
        // Sean's real Dev state. Never resolve it under test: use a per-process
        // temp directory instead.
        if QuietTestHost.isActive(env: env) {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("ghostties-xctest-state-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(directoryName, isDirectory: true)
    }

    private static var fileURL: URL {
        fileURL(in: directory)
    }

    private static func fileURL(in directory: URL) -> URL {
        directory.appendingPathComponent("workspace.json")
    }

    // MARK: - Persistence Model

    /// Top-level container for everything we persist.
    ///
    /// Uses a custom `Decodable` init so that new fields (sessions, templates)
    /// are decoded with defaults when missing from older workspace.json files.
    /// Without this, adding a new field would fail to decode existing JSON and
    /// silently wipe the user's projects.
    struct State: Codable {
        var projects: [Project]
        var sessions: [AgentSession]
        var templates: [AgentTemplate]

        /// Sidebar mode when the app last saved state.
        /// `.overlay` and `.hoverRevealed` are transient — always persisted
        /// as `.closed`.
        var sidebarMode: SidebarMode

        /// The last selected project ID, for restoring selection on launch.
        var lastSelectedProjectId: UUID?

        /// The thread the user last had in front of them, written on focus
        /// only (never by output), so a launch reopen can select it again.
        var lastFocusedSessionId: UUID?

        /// True once the one-time pin-semantics migration has run. Legacy
        /// `workspace.json` files (pre-smart-sections) decoded with this flag
        /// absent default to `false`, which triggers the migration on next load.
        var hasShownPinMigrationNotice: Bool

        /// True once the user has dismissed the post-migration toast in the
        /// sidebar. Decoupled from `hasShownPinMigrationNotice` so the toast
        /// stays visible until the user actively dismisses it (and never
        /// re-appears after that).
        var hasDismissedPinMigrationNotice: Bool

        init(
            projects: [Project] = [],
            sessions: [AgentSession] = [],
            templates: [AgentTemplate] = [],
            sidebarMode: SidebarMode = .pinned,
            lastSelectedProjectId: UUID? = nil,
            lastFocusedSessionId: UUID? = nil,
            hasShownPinMigrationNotice: Bool = false,
            hasDismissedPinMigrationNotice: Bool = false
        ) {
            self.projects = projects
            self.sessions = sessions
            self.templates = templates
            self.sidebarMode = sidebarMode
            self.lastSelectedProjectId = lastSelectedProjectId
            self.lastFocusedSessionId = lastFocusedSessionId
            self.hasShownPinMigrationNotice = hasShownPinMigrationNotice
            self.hasDismissedPinMigrationNotice = hasDismissedPinMigrationNotice
        }

        private enum CodingKeys: String, CodingKey {
            case projects, sessions, templates, sidebarMode, lastSelectedProjectId, lastFocusedSessionId
            case hasShownPinMigrationNotice, hasDismissedPinMigrationNotice
            // Legacy key for backward compatibility.
            case sidebarVisible
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.projects = try container.decodeIfPresent([Project].self, forKey: .projects) ?? []
            self.sessions = try container.decodeIfPresent([AgentSession].self, forKey: .sessions) ?? []
            self.templates = try container.decodeIfPresent([AgentTemplate].self, forKey: .templates) ?? []
            self.lastSelectedProjectId = try container.decodeIfPresent(UUID.self, forKey: .lastSelectedProjectId)
            self.lastFocusedSessionId = try container.decodeIfPresent(UUID.self, forKey: .lastFocusedSessionId)

            // Migration-related flags. Missing/corrupt → safe default `false`,
            // which means "treat as not-yet-migrated." The migration step is
            // idempotent because it flips `hasShownPinMigrationNotice` to true
            // immediately and persists, so the second load skips it.
            self.hasShownPinMigrationNotice = (try? container.decodeIfPresent(Bool.self, forKey: .hasShownPinMigrationNotice)) ?? false
            self.hasDismissedPinMigrationNotice = (try? container.decodeIfPresent(Bool.self, forKey: .hasDismissedPinMigrationNotice)) ?? false

            // Try new sidebarMode first; fall back to legacy sidebarVisible bool.
            // Decode as raw Int to avoid a DecodingError (and full state wipe) on
            // unknown raw values — gracefully fall through to the default instead.
            if let rawMode = try container.decodeIfPresent(Int.self, forKey: .sidebarMode),
               let mode = SidebarMode(rawValue: rawMode) {
                self.sidebarMode = mode
            } else if let visible = try container.decodeIfPresent(Bool.self, forKey: .sidebarVisible) {
                self.sidebarMode = visible ? .pinned : .closed
            } else {
                self.sidebarMode = .pinned
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(projects, forKey: .projects)
            try container.encode(sessions, forKey: .sessions)
            try container.encode(templates, forKey: .templates)
            // The overlay and the hover reveal are transient — always persist as closed.
            try container.encode(sidebarMode.persisted, forKey: .sidebarMode)
            try container.encodeIfPresent(lastSelectedProjectId, forKey: .lastSelectedProjectId)
            try container.encodeIfPresent(lastFocusedSessionId, forKey: .lastFocusedSessionId)
            // Always encode migration flags so once flipped they survive future writes.
            try container.encode(hasShownPinMigrationNotice, forKey: .hasShownPinMigrationNotice)
            try container.encode(hasDismissedPinMigrationNotice, forKey: .hasDismissedPinMigrationNotice)
            // Omit the legacy sidebarVisible key on new writes.
        }
    }

    // MARK: - Read / Write

    /// What a load produced. When `unpreservedFile` is set, `state` is an
    /// empty stand-in while the user's data is still in that file (unreadable,
    /// or corrupt and impossible to back up), so nothing may be saved over it.
    struct LoadResult {
        var state: State
        var unpreservedFile: URL?
    }

    static func load(from directory: URL) -> State {
        loadResult(from: directory).state
    }

    static func loadResult(from directory: URL) -> LoadResult {
        let signpostState = Perf.signposter.beginInterval("workspace.load")
        defer { Perf.signposter.endInterval("workspace.load", signpostState) }
        let url = fileURL(in: directory)
        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let state = try decoder.decode(State.self, from: data)
            let migrated = migratePinSemanticsIfNeeded(validate(state))
            // If migration actually changed state, persist immediately so the
            // flag survives even if the user quits before the next debounced write.
            if migrated.hasShownPinMigrationNotice && !state.hasShownPinMigrationNotice {
                save(migrated, to: directory)
            }
            return LoadResult(state: migrated)
        } catch is DecodingError {
            logger.error("Corrupted workspace.json, backing up and starting fresh")
            let backedUp = backupCorruptFile(at: url)
            // Brand-new install equivalent: no legacy pins to clear, but we run
            // the migration anyway so the flag is set and the toast won't fire.
            return LoadResult(state: migratePinSemanticsIfNeeded(State()), unpreservedFile: backedUp ? nil : url)
        } catch {
            // Only a file that isn't there is a new install. `attributesOfItem`
            // doesn't follow links, so a dangling symlink counts as present.
            let isMissing = (error as? CocoaError)?.code == .fileReadNoSuchFile
                && (try? FileManager.default.attributesOfItem(atPath: url.path)) == nil
            if !isMissing {
                logger.error("Can't read workspace.json, not saving this session: \(error.localizedDescription)")
            }
            // Brand-new install: no toast, no legacy pins, flag flipped to true.
            return LoadResult(state: migratePinSemanticsIfNeeded(State()), unpreservedFile: isMissing ? nil : url)
        }
    }

    /// One-time migration for the pin-semantics change introduced in the
    /// smart-sections sidebar. Idempotent: once `hasShownPinMigrationNotice`
    /// is `true`, this function is a no-op.
    ///
    /// On first run for a legacy workspace.json (flag absent → defaults to
    /// `false`), every project's `isPinned` flips to `false` and the flag
    /// flips to `true`. The `hasDismissedPinMigrationNotice` flag stays
    /// `false` so the sidebar renders the explanatory toast on next launch.
    ///
    /// Brand-new installs (no legacy pins) also run the migration as a no-op
    /// so the code path is consistent and the flag is set; the toast still
    /// renders on a brand-new install but has nothing surprising to explain
    /// — this is acceptable polish drift, not a correctness issue.
    static func migratePinSemanticsIfNeeded(_ state: State) -> State {
        guard !state.hasShownPinMigrationNotice else { return state }
        var migrated = state
        for index in migrated.projects.indices {
            migrated.projects[index].isPinned = false
        }
        migrated.hasShownPinMigrationNotice = true
        return migrated
    }

    /// Regex pattern matching valid CLI flags: single or double dash, then
    /// alphanumeric/underscore/hyphen identifier, with an optional =value suffix.
    /// Rejects shell metacharacters in flag names; restricts values to safe characters.
    private static let validFlagPattern = "^--?[a-zA-Z][a-zA-Z0-9_-]*(=[a-zA-Z0-9_./:@=-]+)?$"

    /// Sanitize a single template by stripping dangerous env keys and
    /// validating additionalFlags against an allowlist regex.
    ///
    /// Called both at load time (via `validate`) and at write time
    /// (via `WorkspaceStore.addTemplate` / `updateTemplate`).
    static func sanitizeTemplate(_ template: AgentTemplate) -> AgentTemplate {
        var sanitized = template

        // Strip dangerous env keys.
        let dangerousKeys = AgentTemplate.dangerousEnvKeys
        sanitized.environmentVariables = sanitized.environmentVariables
            .filter { !dangerousKeys.contains($0.key.uppercased()) }

        // Validate additionalFlags with allowlist regex.
        if var agent = sanitized.agent {
            agent.additionalFlags = (agent.additionalFlags ?? []).filter { flag in
                flag.range(of: validFlagPattern, options: .regularExpression) != nil
            }
            sanitized.agent = agent
        }

        return sanitized
    }

    /// Validates referential integrity of loaded state.
    static func validate(_ state: State) -> State {
        var validated = state

        // A session on a retired built-in (Orchestrator) is moved onto its
        // replacement (Claude Code) here, once, at load — so relaunch, the
        // status indicator and every other template lookup agree, and the
        // orphan filter below keeps it.
        for i in validated.sessions.indices {
            if let replacement = AgentTemplate.replacement(forRetiredId: validated.sessions[i].templateId) {
                validated.sessions[i].templateId = replacement.id
            }
        }

        // Remove sessions whose template no longer exists.
        // Include built-in defaults AND file-based preset IDs so sessions
        // referencing presets survive across app launches.
        let presetIds = PresetLoader.loadPresets().map(\.id)
        let knownTemplateIds = Set(state.templates.map(\.id))
            .union(AgentTemplate.defaults.map(\.id))
            .union(presetIds)
        validated.sessions = validated.sessions.filter { session in
            knownTemplateIds.contains(session.templateId)
        }

        // Remove sessions whose project no longer exists.
        let knownProjectIds = Set(state.projects.map(\.id))
        validated.sessions = validated.sessions.filter { session in
            knownProjectIds.contains(session.projectId)
        }

        // Clear stale lastSelectedProjectId if the project was deleted.
        if let lastId = validated.lastSelectedProjectId,
           !knownProjectIds.contains(lastId) {
            validated.lastSelectedProjectId = nil
        }

        // Clear orphaned project-scoped templates whose project was deleted.
        validated.templates = validated.templates.filter { template in
            if let projectId = template.projectId {
                return knownProjectIds.contains(projectId)
            }
            return true
        }

        // Sanitize each template (env keys + flag allowlist).
        for i in validated.templates.indices {
            validated.templates[i] = Self.sanitizeTemplate(validated.templates[i])
        }

        return validated
    }

    /// How many corrupt files are kept: `workspace.corrupt.json` (newest),
    /// then `workspace.corrupt.2.json` and up.
    static let maxCorruptBackups = 5

    /// Renames a corrupt workspace file so the user can recover data manually.
    /// Earlier backups shift up one; only the oldest of a full set is dropped.
    /// False when the file could not be moved and is still in place.
    private static func backupCorruptFile(at url: URL) -> Bool {
        let base = url.deletingPathExtension()
        func backup(_ number: Int) -> URL {
            base.appendingPathExtension(number == 1 ? "corrupt.json" : "corrupt.\(number).json")
        }
        let fileManager = FileManager.default

        var free = 1
        while free < maxCorruptBackups, fileManager.fileExists(atPath: backup(free).path) {
            free += 1
        }
        try? fileManager.removeItem(at: backup(free))
        for number in stride(from: free, to: 1, by: -1) {
            try? fileManager.moveItem(at: backup(number - 1), to: backup(number))
        }

        do {
            try fileManager.moveItem(at: url, to: backup(1))
            return true
        } catch {
            logger.error("Failed to back up corrupt workspace.json: \(error.localizedDescription)")
            return false
        }
    }

    /// Safety net for `WorkspaceStore.pruneStaleSessionsAtLaunch()` — copies
    /// the on-disk `workspace.json` to a sibling `workspace.json.pre-prune.bak`
    /// (overwriting any previous backup) BEFORE the caller commits a
    /// destructive prune. Unlike `backupCorruptFile(at:)` above, this uses
    /// `copyItem` (not `moveItem`) — the original file must survive so the
    /// caller's subsequent `persist()` call still overwrites it normally.
    ///
    /// Silent no-op if `workspace.json` doesn't exist yet on disk (fresh
    /// install, or the test-only in-memory init path where
    /// `persistenceDisabled` is `true` and nothing was ever written) — there's
    /// nothing to back up.
    static func backUpBeforePrune(prunedCount: Int) {
        let url = fileURL
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let backupURL = url.appendingPathExtension("pre-prune.bak")
        try? FileManager.default.removeItem(at: backupURL)
        do {
            try FileManager.default.copyItem(at: url, to: backupURL)
            logger.notice("Pruned \(prunedCount) stale session(s) at launch — backed up prior workspace.json to \(backupURL.path, privacy: .public)")
        } catch {
            logger.error("Failed to back up workspace.json before session prune: \(error.localizedDescription)")
        }
    }

    static func save(_ state: State) {
        save(state, to: directory)
    }

    static func save(_ state: State, to directory: URL) {
        let signpostState = Perf.signposter.beginInterval("workspace.save")
        defer { Perf.signposter.endInterval("workspace.save", signpostState) }
        let url = fileURL(in: directory)
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(state)
            try data.write(to: url, options: .atomic)
            // Atomic write inherits default umask; restrict to owner-only.
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: url.path
            )
        } catch {
            logger.error("Failed to save workspace state: \(error.localizedDescription)")
        }
    }
}
