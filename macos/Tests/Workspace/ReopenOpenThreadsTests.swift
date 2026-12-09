import AppKit
import Foundation
import Testing
import GhosttiesCore
@testable import Ghostty

/// "Threads reopen after an update, quit or crash": the open mark persists
/// when a thread opens and clears only on a user close, never on teardown;
/// launch reopens exactly the marked sessions. The state directory is
/// injected, never `GHOSTTIES_STATE_DIR`.
@MainActor
struct ReopenOpenThreadsTests {
    private let project = Project(name: "Proj", rootPath: "/tmp/proj")

    private func session(
        _ name: String, sortOrder: Int? = nil, lastActiveAt: Date? = nil, isOpen: Bool = false
    ) -> AgentSession {
        AgentSession(
            name: name, templateId: AgentTemplate.shell.id, projectId: project.id,
            sortOrder: sortOrder, lastActiveAt: lastActiveAt, isOpen: isOpen)
    }

    private func rig(_ sessions: [AgentSession]) -> (SessionCoordinator, WorkspaceStore) {
        let store = WorkspaceStore(testingProjects: [project], testingSessions: sessions)
        let coordinator = SessionCoordinator()
        coordinator.agentKindLookupStoreForTesting = store
        return (coordinator, store)
    }

    private func isOpen(_ s: AgentSession, in store: WorkspaceStore) -> Bool {
        store.sessions.first { $0.id == s.id }?.isOpen == true
    }

    @Test func openingMarksAndUserCloseClears() {
        let s = session("a")
        let (coordinator, store) = rig([s])
        coordinator.setStatusForTesting(.running, for: s.id)
        #expect(isOpen(s, in: store))
        coordinator.setStatusForTesting(.killed, for: s.id)
        #expect(!isOpen(s, in: store))
    }

    @Test func shellExitCountsAsUserClose() {
        let s = session("a")
        let (coordinator, store) = rig([s])
        coordinator.setStatusForTesting(.running, for: s.id)
        coordinator.setStatusForTesting(.completed, for: s.id)
        #expect(!isOpen(s, in: store))
    }

    @Test func teardownLeavesTheMarksSet() {
        let a = session("a"), b = session("b")
        let (coordinator, store) = rig([a, b])
        coordinator.setStatusForTesting(.running, for: a.id)
        coordinator.setStatusForTesting(.running, for: b.id)
        coordinator.beginTeardown()
        // What quit does: every terminal closes, killed and exited alike.
        coordinator.setStatusForTesting(.killed, for: a.id)
        coordinator.setStatusForTesting(.exited, for: b.id)
        #expect(isOpen(a, in: store))
        #expect(isOpen(b, in: store))
    }

    @Test func launchReopensExactlyTheMarkedSessionsInOrderResumed() async {
        let first = session("first", sortOrder: 0, isOpen: true)
        let closed = session("closed", sortOrder: 1)
        let third = session("third", sortOrder: 2, isOpen: true)
        let (coordinator, _) = rig([third, closed, first])

        var reopened: [(String, SessionCoordinator.RelaunchMode)] = []
        await coordinator.reopenThreadsFromLastRun { session, mode in reopened.append((session.name, mode)) }

        #expect(reopened.map(\.0) == ["first", "third"])
        #expect(reopened.allSatisfy { $0.1 == .resume })
    }

    @Test func launchFocusesTheThreadTheUserLastFocusedNotTheOneThatPrintedLast() async {
        let looked = session("looked", sortOrder: 0, isOpen: true)
        let printed = session("printed", sortOrder: 1, isOpen: true)
        let (coordinator, store) = rig([looked, printed])

        // The user focuses one thread; another then produces output, which
        // advances its `lastActiveAt` past the focused one's.
        coordinator.setActiveSessionIdForTesting(printed.id)
        coordinator.setActiveSessionIdForTesting(looked.id)
        store.recordActivity(sessionId: printed.id, projectId: project.id, isOutput: true)
        #expect(store.sessions.first { $0.id == printed.id }?.lastActiveAt != nil)

        var events: [String] = []
        await coordinator.reopenThreadsFromLastRun(
            relaunch: { s, _ in events.append("open \(s.name)") },
            focus: { id in events.append("focus \(id == looked.id ? "looked" : "other")") })

        // Focus lands once, after every relaunch, on the focused thread.
        #expect(events == ["open looked", "open printed", "focus looked"])
    }

    @Test func teardownDoesNotMoveTheLastFocusedThread() {
        let a = session("a", isOpen: true), b = session("b", isOpen: true)
        let (coordinator, store) = rig([a, b])
        coordinator.setActiveSessionIdForTesting(a.id)
        coordinator.beginTeardown()
        // Closing terminals during quit moves the selection.
        coordinator.setActiveSessionIdForTesting(b.id)
        #expect(store.lastFocusedSessionId == a.id)
    }

    @Test func lastFocusedSurvivesAWriteAndReload() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReopenOpenThreadsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let s = session("a")
        WorkspacePersistence.save(WorkspacePersistence.State(projects: [project], sessions: [s]), to: dir)
        let store = WorkspaceStore(testingStateDirectory: dir)
        #expect(store.lastFocusedSessionId == nil)  // a file without the field
        store.lastFocusedSessionId = s.id
        await store.flushPersistenceForTesting()
        #expect(WorkspaceStore(testingStateDirectory: dir).lastFocusedSessionId == s.id)
    }

    @Test func launchFocusesTheFirstWhenTheLastFocusedWasNotOpen() async {
        let a = session("a", sortOrder: 0, isOpen: true)
        let b = session("b", sortOrder: 1, isOpen: true)
        let closed = session("closed", sortOrder: 2)
        let (coordinator, _) = rig([b, a, closed])
        coordinator.setActiveSessionIdForTesting(closed.id)
        var focused: UUID?
        await coordinator.reopenThreadsFromLastRun(relaunch: { _, _ in }, focus: { focused = $0 })
        #expect(focused == a.id)
    }

    @Test func launchWithNothingMarkedFocusesNothing() async {
        let (coordinator, _) = rig([session("a")])
        var focused = false
        await coordinator.reopenThreadsFromLastRun(relaunch: { _, _ in }, focus: { _ in focused = true })
        #expect(!focused)
    }

    @Test func realTerminateNotificationBeginsTeardown() {
        let center = NotificationCenter()
        let coordinator = SessionCoordinator(ghostty: Ghostty.App(), notificationCenter: center)
        #expect(!coordinator.isTearingDown)
        center.post(name: NSApplication.willTerminateNotification, object: nil)
        #expect(coordinator.isTearingDown)
    }

    @Test func launchReopensOnlyOnce() async {
        let (coordinator, _) = rig([session("a", isOpen: true)])
        var count = 0
        await coordinator.reopenThreadsFromLastRun { _, _ in count += 1 }
        await coordinator.reopenThreadsFromLastRun { _, _ in count += 1 }
        #expect(count == 1)
    }

    @Test func markSurvivesAWriteAndReload() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReopenOpenThreadsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let s = session("a")
        WorkspacePersistence.save(
            WorkspacePersistence.State(projects: [project], sessions: [s]), to: dir)
        let store = WorkspaceStore(testingStateDirectory: dir)
        store.setSessionOpen(id: s.id, isOpen: true)
        await store.flushPersistenceForTesting()

        let reloaded = WorkspaceStore(testingStateDirectory: dir)
        #expect(reloaded.sessions.first?.isOpen == true)
    }

    @Test func legacySessionWithoutTheFieldDecodesAsNotOpen() throws {
        let json = """
        {
            "id": "\(UUID().uuidString)",
            "name": "Legacy",
            "templateId": "\(AgentTemplate.shell.id.uuidString)",
            "projectId": "\(project.id.uuidString)"
        }
        """
        let decoded = try JSONDecoder().decode(AgentSession.self, from: Data(json.utf8))
        #expect(decoded.isOpen == false)
    }
}
