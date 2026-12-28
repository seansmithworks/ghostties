import Foundation
import Testing
import GhosttiesCore
@testable import Ghostty

/// Two coordinators stand in for two windows.
@MainActor
struct TwoWindowSessionTests {
    @MainActor
    private struct Fixture {
        let store: WorkspaceStore
        let thread: AgentSession
        let first = SessionCoordinator()
        let second = SessionCoordinator()
    }

    /// A thread running in the first window only.
    private func makeFixture() -> Fixture {
        let project = Project(name: "Fixture", rootPath: "/tmp/fixture")
        let thread = AgentSession(name: "Thread", templateId: AgentTemplate.shell.id, projectId: project.id)
        let store = WorkspaceStore(testingProjects: [project], testingSessions: [thread])
        let fixture = Fixture(store: store, thread: thread)
        fixture.first.agentKindLookupStoreForTesting = store
        fixture.second.agentKindLookupStoreForTesting = store
        fixture.first.seedEmptySessionTreeForTesting(id: thread.id)
        fixture.first.seedRunningSessionForTesting(id: thread.id)
        return fixture
    }

    @Test func runningIsSeenFromTheOtherWindow() {
        let fixture = makeFixture()

        #expect(!fixture.second.isRunning(id: fixture.thread.id))
        #expect(fixture.second.isRunningInAnyWindow(id: fixture.thread.id))
    }

    @Test func otherWindowCannotDeleteARunningThread() {
        let fixture = makeFixture()

        fixture.second.deleteSession(id: fixture.thread.id, from: fixture.store)
        #expect(fixture.store.sessions.map(\.id) == [fixture.thread.id])

        fixture.first.closeSession(id: fixture.thread.id)
        fixture.second.deleteSession(id: fixture.thread.id, from: fixture.store)
        #expect(fixture.store.sessions.isEmpty)
    }

    @Test func otherWindowCannotRelaunchARunningThread() async {
        let fixture = makeFixture()
        // A relaunch begins by clearing this window's runtime state.
        fixture.second.setStatusForTesting(.killed, for: fixture.thread.id)

        await fixture.second.relaunch(session: fixture.thread, mode: .fresh)

        #expect(fixture.second.statuses[fixture.thread.id] == .killed)
    }

    @Test func stopFromTheOtherWindowStopsTheThread() {
        let fixture = makeFixture()

        fixture.second.stopSessionWithConfirmation(id: fixture.thread.id)

        #expect(!fixture.first.isRunningInAnyWindow(id: fixture.thread.id))
    }

    @Test func removingAProjectAsksWhenAThreadRunsInAnotherWindow() {
        let fixture = makeFixture()
        var question: [String] = []
        var proceed: (() -> Void)?
        fixture.second.confirmCloseOverrideForTesting = { title, text, confirmed in
            question = [title, text]
            proceed = confirmed
        }

        fixture.second.removeProjectWithConfirmation(id: fixture.thread.projectId, from: fixture.store)

        #expect(question == ["Remove Project?", "Its running threads will be stopped."])
        #expect(fixture.store.projects.count == 1)
        #expect(fixture.store.sessions.count == 1)

        proceed?()
        #expect(fixture.store.projects.isEmpty)
        #expect(fixture.store.sessions.isEmpty)
    }

    @Test func removingAProjectWithNothingRunningDoesNotAsk() {
        let fixture = makeFixture()
        fixture.first.closeSession(id: fixture.thread.id)
        var asked = false
        fixture.second.confirmCloseOverrideForTesting = { _, _, _ in asked = true }

        fixture.second.removeProjectWithConfirmation(id: fixture.thread.projectId, from: fixture.store)

        #expect(!asked)
        #expect(fixture.store.projects.isEmpty)
    }

    @Test(arguments: [true, false])
    func aLaunchingThreadCannotBeRelaunchedOrDeleted(launchSucceeds: Bool) async {
        let fixture = makeFixture()
        fixture.first.closeSession(id: fixture.thread.id)
        var launches = 0
        fixture.second.launchOverrideForTesting = {
            launches += 1
            return true
        }
        fixture.first.launchOverrideForTesting = {
            // The first window is still resolving the command here.
            #expect(fixture.second.isRunningInAnyWindow(id: fixture.thread.id))
            await fixture.second.relaunch(session: fixture.thread, mode: .fresh)
            fixture.second.deleteSession(id: fixture.thread.id, from: fixture.store)
            #expect(fixture.store.sessions.count == 1)
            return launchSucceeds
        }

        await fixture.first.relaunch(session: fixture.thread, mode: .fresh)

        #expect(launches == 0)
        // Cleared whether the launch worked or not.
        #expect(!fixture.second.isRunningInAnyWindow(id: fixture.thread.id))
    }

    /// A thread stopped in one window and started in another keeps its status
    /// when the first window closes.
    @Test func closingAWindowKeepsTheStatusOfAThreadRunningElsewhere() {
        let fixture = makeFixture()
        weak var closed: SessionCoordinator?
        // The pool lets go of anything still holding the window on return.
        autoreleasepool {
            let closing = SessionCoordinator()
            closed = closing
            closing.agentKindLookupStoreForTesting = fixture.store
            closing.setStatusForTesting(.killed, for: fixture.thread.id)
            fixture.first.setStatusForTesting(.running, for: fixture.thread.id)
        }

        #expect(closed == nil, "precondition: the window is gone")
        #expect(fixture.store.globalStatuses[fixture.thread.id] == .running)
    }

    /// Stop, from either window, while the command is still being found. The
    /// launch gives up, and the thread is free to be started again at once.
    @Test(arguments: [true, false])
    func stoppingALaunchingThreadCallsItOff(fromItsOwnWindow: Bool) async {
        let fixture = makeFixture()
        let id = fixture.thread.id
        fixture.first.closeSession(id: id)
        fixture.store.setSessionOpen(id: id, isOpen: true)
        var restarted = false
        fixture.second.launchOverrideForTesting = { true }
        fixture.first.launchOverrideForTesting = {
            let window = fromItsOwnWindow ? fixture.first : fixture.second
            window.stopSessionWithConfirmation(id: id)
            #expect(!fixture.second.isRunningInAnyWindow(id: id))
            #expect(fixture.store.sessions.first?.isOpen == false, "it must not reopen at the next launch")
            restarted = await fixture.second.relaunch(session: fixture.thread, mode: .fresh)
            return true
        }

        let opened = await fixture.first.relaunch(session: fixture.thread, mode: .fresh)

        #expect(!opened, "a stopped launch must not open a terminal")
        #expect(restarted, "starting it again works")
        #expect(!fixture.second.isRunningInAnyWindow(id: id))
    }

    /// Deleted while it waited its turn to reopen at launch.
    @Test func aDeletedThreadIsNotRelaunched() async {
        let fixture = makeFixture()
        fixture.first.closeSession(id: fixture.thread.id)
        fixture.first.deleteSession(id: fixture.thread.id, from: fixture.store)
        var launches = 0
        fixture.first.launchOverrideForTesting = { launches += 1; return true }

        await fixture.first.relaunch(session: fixture.thread, mode: .resume)

        #expect(launches == 0)
    }
}
