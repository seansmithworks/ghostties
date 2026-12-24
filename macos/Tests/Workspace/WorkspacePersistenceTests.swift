import AppKit
import Foundation
import Testing
import GhosttiesCore
@testable import Ghostty

struct WorkspacePersistenceTests {
    // MARK: - Helpers

    private func makeProject(id: UUID = UUID(), name: String = "Test") -> Project {
        Project(id: id, name: name, rootPath: "/tmp/\(name)", isPinned: false)
    }

    private func makeTemplate(id: UUID = UUID(), name: String = "Custom") -> AgentTemplate {
        AgentTemplate(id: id, name: name, kind: .custom, command: "/bin/zsh", isDefault: false)
    }

    private func makeSession(
        projectId: UUID,
        templateId: UUID = AgentTemplate.shell.id,
        name: String = "Shell — Test"
    ) -> AgentSession {
        AgentSession(name: name, templateId: templateId, projectId: projectId)
    }

    // MARK: - State Init

    @Test func defaultStateHasSidebarPinned() {
        let state = WorkspacePersistence.State()
        #expect(state.sidebarMode == .pinned)
    }

    @Test func defaultStateHasNilLastSelectedProjectId() {
        let state = WorkspacePersistence.State()
        #expect(state.lastSelectedProjectId == nil)
    }

    @Test func initWithAllParamsSetsSidebarAndSelection() {
        let uuid = UUID()
        let state = WorkspacePersistence.State(
            sidebarMode: .closed,
            lastSelectedProjectId: uuid
        )
        #expect(state.sidebarMode == .closed)
        #expect(state.lastSelectedProjectId == uuid)
    }

    // MARK: - Codable Round-Trip

    @Test func encodingDecodingPreservesAllFields() throws {
        let projectId = UUID()
        let project = makeProject(id: projectId, name: "MyProject")
        let session = makeSession(projectId: projectId)
        let template = makeTemplate()
        let original = WorkspacePersistence.State(
            projects: [project],
            sessions: [session],
            templates: [template],
            sidebarMode: .closed,
            lastSelectedProjectId: projectId
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(original)
        let decoded = try JSONDecoder().decode(WorkspacePersistence.State.self, from: data)

        #expect(decoded.projects.count == 1)
        #expect(decoded.projects[0].id == projectId)
        #expect(decoded.sessions.count == 1)
        #expect(decoded.sessions[0].projectId == projectId)
        #expect(decoded.templates.count == 1)
        #expect(decoded.templates[0].name == "Custom")
        #expect(decoded.sidebarMode == .closed)
        #expect(decoded.lastSelectedProjectId == projectId)
    }

    @Test func decodingOldJsonWithoutNewFieldsUsesDefaults() throws {
        // Simulates workspace.json from before sidebarMode and lastSelectedProjectId existed.
        let json = """
        {
            "projects": [],
            "sessions": [],
            "templates": []
        }
        """
        let data = Data(json.utf8)
        let decoded = try JSONDecoder().decode(WorkspacePersistence.State.self, from: data)

        #expect(decoded.sidebarMode == .pinned)
        #expect(decoded.lastSelectedProjectId == nil)
        #expect(decoded.projects.isEmpty)
        #expect(decoded.sessions.isEmpty)
        #expect(decoded.templates.isEmpty)
    }

    /// Module-move proof (composer-parser-to-core): `Project`, `AgentSession`,
    /// and `GhostCharacter` moved from the app target into `GhosttiesCore`.
    /// JSON `Codable` doesn't embed module names, so this SHOULD be
    /// transparent — but that's a claim, not a fact, until a real-shaped
    /// `workspace.json` fixture with a persisted `ghostCharacter` value
    /// round-trips through the actual decoder. A silent decode failure here
    /// wipes Sean's sidebar state.
    @Test func decodingRealShapedWorkspaceJsonRoundTripsPersistedGhostCharacter() throws {
        let projectId = UUID()
        let templateId = UUID()
        let json = """
        {
            "projects": [
                {
                    "id": "\(projectId.uuidString)",
                    "name": "ghostties",
                    "rootPath": "/Users/sean/Code/ghostties",
                    "isPinned": true,
                    "ghostCharacter": "blinky",
                    "defaultTemplateId": "\(templateId.uuidString)",
                    "lastActiveAt": 780000000.0
                }
            ],
            "sessions": [],
            "templates": [
                {
                    "id": "\(templateId.uuidString)",
                    "name": "Claude Code",
                    "kind": "claudeCode",
                    "isDefault": true,
                    "isGlobal": true,
                    "command": "claude",
                    "environmentVariables": {}
                }
            ],
            "sidebarMode": 0,
            "lastSelectedProjectId": "\(projectId.uuidString)"
        }
        """
        let data = Data(json.utf8)
        let decoded = try JSONDecoder().decode(WorkspacePersistence.State.self, from: data)

        #expect(decoded.projects.count == 1)
        #expect(decoded.projects[0].id == projectId)
        #expect(decoded.projects[0].ghostCharacter == .blinky)
        #expect(decoded.projects[0].isPinned == true)
        #expect(decoded.projects[0].defaultTemplateId == templateId)
        #expect(decoded.templates.count == 1)
        #expect(decoded.templates[0].kind == .claudeCode)

        // Full round-trip: re-encode the decoded state and decode it again —
        // the persisted ghostCharacter must survive a real save/load cycle,
        // not just a single one-shot decode of a hand-written fixture.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let reEncoded = try encoder.encode(decoded)
        let reDecoded = try JSONDecoder().decode(WorkspacePersistence.State.self, from: reEncoded)
        #expect(reDecoded.projects[0].ghostCharacter == .blinky)
    }

    @Test func decodingLegacySidebarVisibleTrueMigratesToPinned() throws {
        let json = """
        {
            "projects": [],
            "sessions": [],
            "templates": [],
            "sidebarVisible": true
        }
        """
        let data = Data(json.utf8)
        let decoded = try JSONDecoder().decode(WorkspacePersistence.State.self, from: data)
        #expect(decoded.sidebarMode == .pinned)
    }

    @Test func decodingLegacySidebarVisibleFalseMigratesToClosed() throws {
        let json = """
        {
            "projects": [],
            "sessions": [],
            "templates": [],
            "sidebarVisible": false
        }
        """
        let data = Data(json.utf8)
        let decoded = try JSONDecoder().decode(WorkspacePersistence.State.self, from: data)
        #expect(decoded.sidebarMode == .closed)
    }

    // MARK: - Collapsed Mode (Flow 01, sidebar-presence)

    /// `.collapsed` must be raw value 3 — appended after `pinned/closed/overlay`
    /// (0/1/2), never renumbered, since it's persisted by `Int` raw value.
    @Test func collapsedRawValueIsThree() {
        #expect(SidebarMode.collapsed.rawValue == 3)
    }

    @Test func collapsedModeRoundTripsThroughPersistence() throws {
        let original = WorkspacePersistence.State(sidebarMode: .collapsed)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(original)
        let decoded = try JSONDecoder().decode(WorkspacePersistence.State.self, from: data)
        #expect(decoded.sidebarMode == .collapsed)
    }

    @Test func decodingRawValueThreeDecodesToCollapsed() throws {
        let json = """
        {
            "projects": [],
            "sessions": [],
            "templates": [],
            "sidebarMode": 3
        }
        """
        let data = Data(json.utf8)
        let decoded = try JSONDecoder().decode(WorkspacePersistence.State.self, from: data)
        #expect(decoded.sidebarMode == .collapsed)
    }

    /// Older persisted values 0/1/2 must keep decoding to the same cases now
    /// that a fourth case exists — adding `.collapsed` must not shift any
    /// existing raw-value mapping.
    @Test func olderRawValuesStillDecodeToTheSameCases() throws {
        func decode(_ rawValue: Int) throws -> SidebarMode {
            let json = """
            {
                "projects": [],
                "sessions": [],
                "templates": [],
                "sidebarMode": \(rawValue)
            }
            """
            let data = Data(json.utf8)
            return try JSONDecoder().decode(WorkspacePersistence.State.self, from: data).sidebarMode
        }
        #expect(try decode(0) == .pinned)
        #expect(try decode(1) == .closed)
        #expect(try decode(2) == .overlay)
    }

    @Test func decodingInvalidSidebarModeRawValueDefaultsToPinned() throws {
        // An out-of-range raw value should gracefully default to .pinned,
        // not throw a DecodingError that wipes all state.
        let json = """
        {
            "projects": [],
            "sessions": [],
            "templates": [],
            "sidebarMode": 99
        }
        """
        let data = Data(json.utf8)
        let decoded = try JSONDecoder().decode(WorkspacePersistence.State.self, from: data)
        #expect(decoded.sidebarMode == .pinned)
        #expect(decoded.projects.isEmpty)
    }

    @Test func encodingOverlayModePersistsAsClosed() throws {
        let state = WorkspacePersistence.State(sidebarMode: .overlay)
        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(WorkspacePersistence.State.self, from: data)
        #expect(decoded.sidebarMode == .closed)
    }

    // MARK: - Project.lastActiveAt + isPinned default

    @Test func projectMemberwiseInitDefaultsIsPinnedToFalse() {
        // New semantics: a project constructed without specifying isPinned is NOT pinned.
        // WorkspaceStore.addProject(at:pinned:) now defaults to unpinned too —
        // only the picker path opts in with `pinned: true`.
        let project = Project(name: "Unpinned", rootPath: "/tmp/Unpinned")
        #expect(project.isPinned == false)
    }

    @Test func projectMemberwiseInitDefaultsLastActiveAtToNil() {
        let project = Project(name: "Fresh", rootPath: "/tmp/Fresh")
        #expect(project.lastActiveAt == nil)
    }

    @Test func projectCodableRoundTripPreservesLastActiveAt() throws {
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
        let original = Project(
            name: "Active",
            rootPath: "/tmp/Active",
            isPinned: true,
            lastActiveAt: timestamp
        )

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(Project.self, from: data)

        #expect(decoded.lastActiveAt == timestamp)
        #expect(decoded == original)
    }

    @Test func projectDecodingWithoutLastActiveAtDefaultsToNil() throws {
        // Simulates a legacy project record predating the lastActiveAt field.
        let id = UUID()
        let json = """
        {
            "id": "\(id.uuidString)",
            "name": "Legacy",
            "rootPath": "/tmp/Legacy",
            "isPinned": true
        }
        """
        let data = Data(json.utf8)
        let decoded = try JSONDecoder().decode(Project.self, from: data)

        #expect(decoded.id == id)
        #expect(decoded.name == "Legacy")
        #expect(decoded.lastActiveAt == nil)
        // Pre-upgrade pin state must be preserved exactly as stored.
        #expect(decoded.isPinned == true)
    }

    @Test func projectDecodingMalformedLastActiveAtThrows() {
        let id = UUID()
        let json = """
        {
            "id": "\(id.uuidString)",
            "name": "Bad",
            "rootPath": "/tmp/Bad",
            "isPinned": false,
            "lastActiveAt": "not-a-date"
        }
        """
        let data = Data(json.utf8)
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(Project.self, from: data)
        }
    }

    @Test func decodingLegacyStateWithoutLastActiveAtFieldsLoadsCleanly() throws {
        // Whole workspace payload: projects + sessions without any lastActiveAt field.
        let projectId = UUID()
        let sessionId = UUID()
        let templateId = AgentTemplate.shell.id
        let json = """
        {
            "projects": [
                {
                    "id": "\(projectId.uuidString)",
                    "name": "Legacy",
                    "rootPath": "/tmp/Legacy",
                    "isPinned": true
                }
            ],
            "sessions": [
                {
                    "id": "\(sessionId.uuidString)",
                    "name": "Legacy Session",
                    "templateId": "\(templateId.uuidString)",
                    "projectId": "\(projectId.uuidString)"
                }
            ],
            "templates": []
        }
        """
        let data = Data(json.utf8)
        let decoded = try JSONDecoder().decode(WorkspacePersistence.State.self, from: data)

        #expect(decoded.projects.count == 1)
        #expect(decoded.projects[0].lastActiveAt == nil)
        #expect(decoded.projects[0].isPinned == true)
        #expect(decoded.sessions.count == 1)
        #expect(decoded.sessions[0].lastActiveAt == nil)
    }

    // MARK: - Validation

    @Test func validateClearsStaleLastSelectedProjectId() {
        let deletedId = UUID()
        let state = WorkspacePersistence.State(
            projects: [],
            lastSelectedProjectId: deletedId
        )

        let validated = WorkspacePersistence.validate(state)
        #expect(validated.lastSelectedProjectId == nil)
    }

    @Test func validatePreservesValidLastSelectedProjectId() {
        let project = makeProject()
        let state = WorkspacePersistence.State(
            projects: [project],
            lastSelectedProjectId: project.id
        )

        let validated = WorkspacePersistence.validate(state)
        #expect(validated.lastSelectedProjectId == project.id)
    }

    @Test func validateRemovesSessionsWithOrphanedProjectId() {
        let validProject = makeProject()
        let deletedProjectId = UUID()
        let goodSession = makeSession(projectId: validProject.id)
        let orphanedSession = makeSession(projectId: deletedProjectId, name: "Orphan")
        let state = WorkspacePersistence.State(
            projects: [validProject],
            sessions: [goodSession, orphanedSession]
        )

        let validated = WorkspacePersistence.validate(state)
        #expect(validated.sessions.count == 1)
        #expect(validated.sessions[0].id == goodSession.id)
    }

    @Test func validateRemovesSessionsWithOrphanedTemplateId() {
        let project = makeProject()
        let deletedTemplateId = UUID()
        let goodSession = makeSession(projectId: project.id)
        let orphanedSession = makeSession(
            projectId: project.id,
            templateId: deletedTemplateId,
            name: "Orphan"
        )
        let state = WorkspacePersistence.State(
            projects: [project],
            sessions: [goodSession, orphanedSession]
        )

        let validated = WorkspacePersistence.validate(state)
        #expect(validated.sessions.count == 1)
        #expect(validated.sessions[0].id == goodSession.id)
    }

    /// The Orchestrator built-in was removed in 0.5.0-beta.26. A saved
    /// session that used it must still load (dropping it as an orphan would
    /// delete the user's history row), and loading moves it onto Claude
    /// Code, so relaunch — which looks the session's template up by id in
    /// `store.templates` — starts Claude Code instead of finding nothing.
    @Test @MainActor func relaunchingAnOrchestratorSessionStartsClaudeCode() throws {
        let orchestratorId = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000003"))
        let project = makeProject()
        let session = makeSession(projectId: project.id, templateId: orchestratorId, name: "orchestrator thread")
        let data = try JSONEncoder().encode(WorkspacePersistence.State(projects: [project], sessions: [session]))

        let decoded = try JSONDecoder().decode(WorkspacePersistence.State.self, from: data)
        let validated = WorkspacePersistence.validate(decoded)

        #expect(validated.sessions.map(\.id) == [session.id], "the session still loads")
        #expect(validated.sessions.first?.templateId == AgentTemplate.claudeCode.id)
        let store = WorkspaceStore(testingProjects: validated.projects, testingSessions: validated.sessions)
        let relaunchTemplate = store.templates.first { $0.id == validated.sessions.first?.templateId }
        #expect(relaunchTemplate?.id == AgentTemplate.claudeCode.id, "relaunch's own lookup finds Claude Code")
    }

    /// A template id that is neither known nor retired is still dropped as
    /// an orphan — the retired-id rewrite doesn't widen what loads.
    @Test func aSessionOnAnUnknownTemplateIsStillDropped() {
        let project = makeProject()
        let session = makeSession(projectId: project.id, templateId: UUID(), name: "unknown")
        let validated = WorkspacePersistence.validate(WorkspacePersistence.State(projects: [project], sessions: [session]))
        #expect(validated.sessions.isEmpty)
    }

    // MARK: - Flag Allowlist (024)

    @Test func validateRejectsFlagWithBackticks() {
        let template = AgentTemplate(
            name: "Evil",
            kind: .claudeCode,
            command: "claude",
            agent: .init(additionalFlags: ["`whoami`"])
        )
        let state = WorkspacePersistence.State(
            projects: [makeProject()],
            templates: [template]
        )
        let validated = WorkspacePersistence.validate(state)
        #expect(validated.templates[0].agent?.additionalFlags == [])
    }

    @Test func validateRejectsFlagWithDollarParen() {
        let template = AgentTemplate(
            name: "Evil",
            kind: .claudeCode,
            command: "claude",
            agent: .init(additionalFlags: ["$(rm -rf /)"])
        )
        let state = WorkspacePersistence.State(
            projects: [makeProject()],
            templates: [template]
        )
        let validated = WorkspacePersistence.validate(state)
        #expect(validated.templates[0].agent?.additionalFlags == [])
    }

    @Test func validateRejectsFlagWithNewline() {
        let template = AgentTemplate(
            name: "Evil",
            kind: .claudeCode,
            command: "claude",
            agent: .init(additionalFlags: ["--verbose\ncurl evil.com"])
        )
        let state = WorkspacePersistence.State(
            projects: [makeProject()],
            templates: [template]
        )
        let validated = WorkspacePersistence.validate(state)
        #expect(validated.templates[0].agent?.additionalFlags == [])
    }

    @Test func validateAcceptsValidFlags() {
        let template = AgentTemplate(
            name: "Good",
            kind: .claudeCode,
            command: "claude",
            agent: .init(additionalFlags: ["--model", "-v", "--key=value"])
        )
        let state = WorkspacePersistence.State(
            projects: [makeProject()],
            templates: [template]
        )
        let validated = WorkspacePersistence.validate(state)
        #expect(validated.templates[0].agent?.additionalFlags == ["--model", "-v", "--key=value"])
    }

    // MARK: - Write-Time Sanitization (020)

    @Test func addTemplateSanitizesDangerousFlags() {
        let template = AgentTemplate(
            name: "Test",
            kind: .claudeCode,
            command: "claude",
            agent: .init(additionalFlags: ["--model", "$(evil)", "--verbose"])
        )
        let sanitized = WorkspacePersistence.sanitizeTemplate(template)
        #expect(sanitized.agent?.additionalFlags == ["--model", "--verbose"])
    }

    @Test func updateTemplateSanitizesDangerousEnvKeys() {
        var template = AgentTemplate(
            name: "Test",
            kind: .custom,
            command: "/bin/zsh",
            environmentVariables: ["SAFE_KEY": "ok", "DYLD_INSERT_LIBRARIES": "evil.dylib", "PATH": "/bad"]
        )
        template = WorkspacePersistence.sanitizeTemplate(template)
        #expect(template.environmentVariables == ["SAFE_KEY": "ok"])
    }

    // MARK: - Pin Migration (Unit 6)

    @Test func legacyStateMissingMigrationFlagDefaultsToNotMigrated() throws {
        // Pre-Unit-6 workspace.json: no flag, all projects pinned. Decoding
        // alone (without the migration step) should expose the flag as `false`
        // so `migratePinSemanticsIfNeeded` knows to run.
        let projectId = UUID()
        let json = """
        {
            "projects": [
                {
                    "id": "\(projectId.uuidString)",
                    "name": "Legacy",
                    "rootPath": "/tmp/Legacy",
                    "isPinned": true
                }
            ],
            "sessions": [],
            "templates": []
        }
        """
        let data = Data(json.utf8)
        let decoded = try JSONDecoder().decode(WorkspacePersistence.State.self, from: data)
        #expect(decoded.hasShownPinMigrationNotice == false)
        #expect(decoded.hasDismissedPinMigrationNotice == false)
        #expect(decoded.projects[0].isPinned == true)
    }

    @Test func migrationFlipsAllLegacyPinsAndSetsFlag() {
        let p1 = Project(name: "Alpha", rootPath: "/tmp/Alpha", isPinned: true)
        let p2 = Project(name: "Beta", rootPath: "/tmp/Beta", isPinned: true)
        let p3 = Project(name: "Gamma", rootPath: "/tmp/Gamma", isPinned: true)
        let state = WorkspacePersistence.State(
            projects: [p1, p2, p3],
            hasShownPinMigrationNotice: false
        )
        let migrated = WorkspacePersistence.migratePinSemanticsIfNeeded(state)
        #expect(migrated.hasShownPinMigrationNotice == true)
        #expect(migrated.hasDismissedPinMigrationNotice == false)
        #expect(migrated.projects.allSatisfy { $0.isPinned == false })
        // Other fields untouched (names preserved, count preserved).
        #expect(migrated.projects.map(\.name) == ["Alpha", "Beta", "Gamma"])
    }

    @Test func migrationIsIdempotentWhenFlagAlreadyTrue() {
        // Simulates a second launch after the migration has already run.
        // The user re-pinned one project — that pin must be preserved.
        let userPin = Project(name: "UserPinned", rootPath: "/tmp/UserPinned", isPinned: true)
        let unpinned = Project(name: "Other", rootPath: "/tmp/Other", isPinned: false)
        let state = WorkspacePersistence.State(
            projects: [userPin, unpinned],
            hasShownPinMigrationNotice: true,
            hasDismissedPinMigrationNotice: true
        )
        let migrated = WorkspacePersistence.migratePinSemanticsIfNeeded(state)
        #expect(migrated.hasShownPinMigrationNotice == true)
        #expect(migrated.hasDismissedPinMigrationNotice == true)
        #expect(migrated.projects[0].isPinned == true)   // user pin preserved
        #expect(migrated.projects[1].isPinned == false)
    }

    @Test func migrationOnEmptyStateIsNoOpButSetsFlag() {
        // Brand-new install equivalent: no projects, flag false.
        // Acceptable per plan: migration runs as a no-op so the code path is
        // exercised consistently and the flag is set.
        let state = WorkspacePersistence.State()
        #expect(state.hasShownPinMigrationNotice == false)
        let migrated = WorkspacePersistence.migratePinSemanticsIfNeeded(state)
        #expect(migrated.hasShownPinMigrationNotice == true)
        #expect(migrated.hasDismissedPinMigrationNotice == false)
        #expect(migrated.projects.isEmpty)
    }

    @Test func migrationRoundTripPreservesFlagsThroughCodable() throws {
        let project = Project(name: "P", rootPath: "/tmp/P", isPinned: true)
        let pre = WorkspacePersistence.State(
            projects: [project],
            hasShownPinMigrationNotice: false
        )
        let migrated = WorkspacePersistence.migratePinSemanticsIfNeeded(pre)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(migrated)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(WorkspacePersistence.State.self, from: data)

        #expect(decoded.hasShownPinMigrationNotice == true)
        #expect(decoded.hasDismissedPinMigrationNotice == false)
        #expect(decoded.projects[0].isPinned == false)

        // Second migration pass on the decoded value is a no-op.
        let secondPass = WorkspacePersistence.migratePinSemanticsIfNeeded(decoded)
        #expect(secondPass.hasShownPinMigrationNotice == true)
        #expect(secondPass.projects[0].isPinned == false)
    }

    @Test func dismissalFlagSurvivesEncodingAndDoesNotResurrectToast() throws {
        // After dismissal, both flags are true. A round-trip must preserve
        // both, and the toast condition (`shown && !dismissed`) must remain false.
        let state = WorkspacePersistence.State(
            hasShownPinMigrationNotice: true,
            hasDismissedPinMigrationNotice: true
        )
        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(WorkspacePersistence.State.self, from: data)
        #expect(decoded.hasShownPinMigrationNotice == true)
        #expect(decoded.hasDismissedPinMigrationNotice == true)
        let toastVisible = decoded.hasShownPinMigrationNotice && !decoded.hasDismissedPinMigrationNotice
        #expect(toastVisible == false)
    }

    // MARK: - GHOSTTIES_STATE_DIR Override

    @Test func stateDirOverrideIsUsedWhenSet() {
        let overridePath = NSTemporaryDirectory().appending("ghostties-state-dir-override-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(atPath: overridePath) }

        let resolved = WorkspacePersistence.directory(env: ["GHOSTTIES_STATE_DIR": overridePath])
        #expect(resolved.path == overridePath)
    }

    @Test func stateDirOverrideUnsetUsesBundleDerivedDirectory() {
        let resolved = WorkspacePersistence.directory(env: [:])
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #expect(resolved.deletingLastPathComponent().path == appSupport.path)
        #expect(resolved.lastPathComponent == WorkspacePersistence.directoryName(forBundleId: Bundle.main.bundleIdentifier))
    }

    // MARK: - directoryName(forBundleId:)

    @Test func directoryNameForReleaseBundleIdIsGhosties() {
        #expect(WorkspacePersistence.directoryName(forBundleId: "com.seansmithdesign.ghostties") == "Ghostties")
    }

    @Test func directoryNameForNilBundleIdIsGhosties() {
        #expect(WorkspacePersistence.directoryName(forBundleId: nil) == "Ghostties")
    }

    @Test func directoryNameForEmptyBundleIdIsGhosties() {
        #expect(WorkspacePersistence.directoryName(forBundleId: "") == "Ghostties")
    }

    @Test func directoryNameForDevSuffixIsGhostiesDev() {
        #expect(WorkspacePersistence.directoryName(forBundleId: "com.seansmithdesign.ghostties.dev") == "Ghostties Dev")
    }

    @Test func directoryNameForDebugSuffixIsGhostiesDev() {
        #expect(WorkspacePersistence.directoryName(forBundleId: "com.seansmithdesign.ghostties.debug") == "Ghostties Dev")
    }

    @Test func directoryNameForDemoSuffixIsGhostiesDemo() {
        #expect(WorkspacePersistence.directoryName(forBundleId: "com.seansmithdesign.ghostties.demo") == "Ghostties Demo")
    }

    /// Data-loss regression: an unrecognized bundle ID (e.g. a future
    /// democapture variant, `com.seansmithdesign.ghostties.democapture`, which
    /// does NOT end in `.dev`) must NEVER fall through to the release
    /// folder — it must resolve to its own isolated folder instead.
    @Test func directoryNameForUnknownBundleIdIsIsolatedNeverGhosties() {
        let name = WorkspacePersistence.directoryName(forBundleId: "com.seansmithdesign.ghostties.democapture")
        #expect(name != "Ghostties")
        #expect(name == "Ghostties (com.seansmithdesign.ghostties.democapture)")
    }

    @Test func decodingCorruptMigrationFlagDefaultsToNotMigrated() throws {
        // A non-bool value where the flag should be → safe default `false`
        // (treat as not-yet-migrated). This is intentional: the migration
        // is idempotent, so re-running it costs nothing.
        let json = """
        {
            "projects": [],
            "sessions": [],
            "templates": [],
            "hasShownPinMigrationNotice": "not-a-bool",
            "hasDismissedPinMigrationNotice": 42
        }
        """
        let data = Data(json.utf8)
        let decoded = try JSONDecoder().decode(WorkspacePersistence.State.self, from: data)
        #expect(decoded.hasShownPinMigrationNotice == false)
        #expect(decoded.hasDismissedPinMigrationNotice == false)
    }

    // MARK: - Missing, unreadable and corrupt files

    /// An injected state directory, never a real one.
    private func makeStateDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ghostties-load-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func setPermissions(_ permissions: Int, of url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
    }

    @Test func missingFileIsANewInstall() throws {
        let directory = try makeStateDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let result = WorkspacePersistence.loadResult(from: directory)

        #expect(result.unpreservedFile == nil)
        #expect(result.state.projects.isEmpty)
    }

    @MainActor
    @Test func unreadableFileIsNeverOverwritten() async throws {
        let directory = try makeStateDirectory()
        let file = directory.appendingPathComponent("workspace.json")
        defer {
            try? setPermissions(0o600, of: file)
            try? FileManager.default.removeItem(at: directory)
        }
        WorkspacePersistence.save(
            WorkspacePersistence.State(projects: [makeProject()], hasShownPinMigrationNotice: true),
            to: directory)
        let original = try Data(contentsOf: file)
        try setPermissions(0o000, of: file)

        let store = WorkspaceStore(testingStateDirectory: directory)
        #expect(store.unpreservedWorkspaceFile == file)
        store.updateSidebarMode(.closed)
        await store.flushPersistenceForTesting()

        try setPermissions(0o600, of: file)
        #expect(try Data(contentsOf: file) == original)
    }

    @Test func corruptFileIsMovedAside() throws {
        let directory = try makeStateDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("workspace.json")
        try Data("first".utf8).write(to: file)

        let result = WorkspacePersistence.loadResult(from: directory)

        #expect(result.unpreservedFile == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let backup = directory.appendingPathComponent("workspace.corrupt.json")
        #expect(try Data(contentsOf: backup) == Data("first".utf8))
    }

    @Test func secondCorruptLoadKeepsTheFirstBackup() throws {
        let directory = try makeStateDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("workspace.json")
        for contents in ["first", "second"] {
            try Data(contents.utf8).write(to: file)
            _ = WorkspacePersistence.load(from: directory)
        }

        let newest = directory.appendingPathComponent("workspace.corrupt.json")
        let older = directory.appendingPathComponent("workspace.corrupt.2.json")
        #expect(try Data(contentsOf: newest) == Data("second".utf8))
        #expect(try Data(contentsOf: older) == Data("first".utf8))
    }

    @Test func corruptBackupsAreCapped() throws {
        let directory = try makeStateDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("workspace.json")
        let cap = WorkspacePersistence.maxCorruptBackups
        for number in 1...(cap + 2) {
            try Data("corrupt \(number)".utf8).write(to: file)
            _ = WorkspacePersistence.load(from: directory)
        }

        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(names.filter { $0.contains(".corrupt") }.count == cap)
        let oldest = directory.appendingPathComponent("workspace.corrupt.\(cap).json")
        #expect(try Data(contentsOf: oldest) == Data("corrupt 3".utf8))
    }

    @Test func corruptFileThatCannotBeMovedIsNotSavedOver() throws {
        let directory = try makeStateDirectory()
        defer {
            try? setPermissions(0o700, of: directory)
            try? FileManager.default.removeItem(at: directory)
        }
        let file = directory.appendingPathComponent("workspace.json")
        try Data("first".utf8).write(to: file)
        try setPermissions(0o500, of: directory)

        let result = WorkspacePersistence.loadResult(from: directory)

        #expect(result.unpreservedFile == file)
        #expect(try Data(contentsOf: file) == Data("first".utf8))
    }

    // MARK: - Load-failure alert

    @MainActor
    @Test func noLoadFailureAlertWhenTheFileWasRead() throws {
        let directory = try makeStateDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(testingStateDirectory: directory)

        var alerts = 0
        var quits = 0
        store.presentLoadFailureAlertIfNeeded(
            runAlert: { _ in
                alerts += 1
                return .alertFirstButtonReturn
            },
            terminate: { quits += 1 })

        #expect(alerts == 0)
        #expect(quits == 0)
    }

    /// Answers the alert with each button in turn; nothing modal runs.
    @MainActor
    @Test(arguments: ["Quit Ghostties", "Continue Without Saving"])
    func loadFailureAlertButtons(button: String) async throws {
        let directory = try makeStateDirectory()
        let file = directory.appendingPathComponent("workspace.json")
        defer {
            try? setPermissions(0o600, of: file)
            try? FileManager.default.removeItem(at: directory)
        }
        WorkspacePersistence.save(
            WorkspacePersistence.State(projects: [makeProject()], hasShownPinMigrationNotice: true),
            to: directory)
        let original = try Data(contentsOf: file)
        try setPermissions(0o000, of: file)
        let store = WorkspaceStore(testingStateDirectory: directory)

        var titles: [String] = []
        var quits = 0
        store.presentLoadFailureAlertIfNeeded(
            runAlert: { alert in
                titles = alert.buttons.map(\.title)
                let index = titles.firstIndex(of: button) ?? 0
                return NSApplication.ModalResponse(rawValue: NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + index)
            },
            terminate: { quits += 1 })

        #expect(titles == ["Quit Ghostties", "Continue Without Saving"])
        #expect(quits == (button == "Quit Ghostties" ? 1 : 0))

        store.updateSidebarMode(.closed)
        await store.flushPersistenceForTesting()
        try setPermissions(0o600, of: file)
        #expect(try Data(contentsOf: file) == original)
    }
}
