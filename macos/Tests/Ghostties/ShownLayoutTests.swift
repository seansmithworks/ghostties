import AppKit
import GhosttiesCore
import XCTest
@testable import Ghostty

/// The layout on screen is filed under the thread it belongs to, never lost
/// and never filed under another: across reselection, browser sessions (a
/// terminal stays on screen beside one and can be split) and Cmd+Z.
@MainActor
final class ShownLayoutTests: XCTestCase {
    /// A surface must never outlive the `ghostty_app_t` it was created from.
    private static var apps: [Ghostty.App] = []

    private var app: Ghostty.App!
    private var controller: TerminalController!
    private var coordinator: SessionCoordinator!
    private var config = Ghostty.SurfaceConfiguration()
    private var project: Project!
    private var thread: AgentSession!
    private var other: AgentSession!
    private var browser: AgentSession!
    /// Each thread's one pane before any split.
    private var threadPane: Ghostty.SurfaceView!
    private var otherPane: Ghostty.SurfaceView!

    /// Two running threads and a browser, with `thread` on screen.
    private func makeWindow() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ShownLayout-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let configURL = dir.appendingPathComponent("config.ghostty")
        try "confirm-close-surface = false\nundo-timeout = 60s\n".write(to: configURL, atomically: true, encoding: .utf8)
        app = Ghostty.App(configPath: configURL.path)
        Self.apps.append(app)
        try XCTSkipIf(app.app == nil, "libghostty app failed to load")

        config.command = "/bin/cat"
        config.workingDirectory = NSTemporaryDirectory()
        threadPane = Ghostty.SurfaceView(try XCTUnwrap(app.app), baseConfig: config)
        otherPane = Ghostty.SurfaceView(try XCTUnwrap(app.app), baseConfig: config)
        controller = TerminalController(app, withSurfaceTree: SplitTree(view: threadPane))
        let window = try XCTUnwrap(controller.window)
        tearDownWindow(window)
        coordinator = try XCTUnwrap(window.contentView as? WorkspaceViewContainer).coordinatorForTesting
        coordinator.sessionDraftStore = nil

        project = Project(name: "p", rootPath: NSTemporaryDirectory())
        thread = AgentSession(name: "thread", templateId: AgentTemplate.shell.id, projectId: project.id)
        other = AgentSession(name: "other", templateId: AgentTemplate.shell.id, projectId: project.id)
        browser = AgentSession(name: "browser", templateId: AgentTemplate.browser.id, projectId: project.id,
                               browserPresentation: .split)
        coordinator.agentKindLookupStoreForTesting = WorkspaceStore(
            testingProjects: [project], testingSessions: [thread, other, browser])
        coordinator.seedSessionTreeForTesting(id: thread.id, tree: SplitTree(view: threadPane))
        coordinator.seedSessionTreeForTesting(id: other.id, tree: SplitTree(view: otherPane))
        coordinator.setStatusForTesting(.running, for: thread.id)
        coordinator.setStatusForTesting(.running, for: other.id)
        coordinator.seedBrowserSessionForTesting(id: browser.id)

        coordinator.focusSession(id: thread.id)
    }

    private func split(_ view: Ghostty.SurfaceView) throws -> Ghostty.SurfaceView {
        try XCTUnwrap(controller.newSplit(at: view, direction: .right, baseConfig: config))
    }

    private func ids(_ views: [Ghostty.SurfaceView]) -> Set<ObjectIdentifier> {
        Set(views.map { ObjectIdentifier($0) })
    }

    private var onScreen: Set<ObjectIdentifier> { ids(Array(controller.surfaceTree)) }

    private func stored(_ session: AgentSession) -> Set<ObjectIdentifier> {
        coordinator.sessionTrees[session.id].map { ids(Array($0)) } ?? []
    }

    /// The thread is on screen with both panes and neither process was ended.
    private func assertThreadIntact(_ pane: Ghostty.SurfaceView, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(onScreen, ids([threadPane, pane]), "every pane is still there", file: file, line: line)
        XCTAssertFalse(threadPane.processExited, file: file, line: line)
        XCTAssertFalse(pane.processExited, file: file, line: line)
    }

    /// As a click on its own row or leaving History does.
    func testASplitSurvivesSelectingItsOwnThreadAgain() throws {
        try makeWindow()
        let pane = try split(threadPane)

        coordinator.focusSession(id: thread.id)

        assertThreadIntact(pane)
        coordinator.focusSession(id: other.id)
        XCTAssertEqual(stored(thread), ids([threadPane, pane]))
        XCTAssertEqual(stored(other), ids([otherPane]))
    }

    func testASplitBesideABrowserSurvivesSelectingItsThread() throws {
        try makeWindow()
        coordinator.focusSession(id: browser.id)
        let pane = try split(threadPane)
        XCTAssertTrue(coordinator.isSplit(session: thread.id), "an inline answer must see both panes")

        coordinator.focusSession(id: thread.id)

        assertThreadIntact(pane)
    }

    /// Cmd+B on the browser.
    func testASplitBesideABrowserSurvivesHidingIt() throws {
        try makeWindow()
        coordinator.focusSession(id: browser.id)
        let pane = try split(threadPane)

        XCTAssertTrue(coordinator.selectTerminalBehindActiveBrowser())

        assertThreadIntact(pane)
    }

    func testASplitBesideABrowserSurvivesClosingIt() throws {
        try makeWindow()
        coordinator.focusSession(id: browser.id)
        let pane = try split(threadPane)

        coordinator.closeSession(id: browser.id)

        XCTAssertEqual(coordinator.activeSessionId, thread.id)
        assertThreadIntact(pane)
        coordinator.focusSession(id: other.id)
        coordinator.focusSession(id: thread.id)
        assertThreadIntact(pane)
    }

    func testASplitBesideABrowserSurvivesLeavingForAnotherThread() throws {
        try makeWindow()
        coordinator.focusSession(id: browser.id)
        let pane = try split(threadPane)

        coordinator.focusSession(id: other.id)
        XCTAssertEqual(onScreen, ids([otherPane]))
        coordinator.focusSession(id: thread.id)

        assertThreadIntact(pane)
    }

    func testASplitBesideABrowserSurvivesOpeningANewThread() async throws {
        try makeWindow()
        coordinator.focusSession(id: browser.id)
        let pane = try split(threadPane)
        let new = AgentSession(name: "new", templateId: AgentTemplate.shell.id, projectId: project.id)
        addTeardownBlock { SessionCoordinator.removeLauncherScript(for: new.id) }

        let created = await coordinator.createSession(
            session: new, template: .shell, project: project, commandOverride: "/bin/cat")

        XCTAssertTrue(created)
        XCTAssertEqual(stored(thread), ids([threadPane, pane]))
        coordinator.focusSession(id: thread.id)
        assertThreadIntact(pane)
    }

    /// The shell in the first pane exits while the browser is selected: the
    /// thread lives on in the other one.
    func testClosingThePaneASplitCameFromBesideABrowserKeepsTheThread() async throws {
        try makeWindow()
        coordinator.focusSession(id: browser.id)
        let pane = try split(threadPane)

        NotificationCenter.default.post(
            name: Ghostty.Notification.ghosttyCloseSurface, object: threadPane,
            userInfo: ["process_alive": false])
        // The coordinator handles the close one main-queue turn later.
        let handled = expectation(description: "close handled")
        DispatchQueue.main.async { handled.fulfill() }
        await fulfillment(of: [handled], timeout: 5)

        XCTAssertEqual(onScreen, ids([pane]))
        XCTAssertEqual(stored(thread), ids([pane]))
        coordinator.focusSession(id: other.id)
        coordinator.focusSession(id: thread.id)
        XCTAssertEqual(onScreen, ids([pane]))
        XCTAssertFalse(pane.processExited)
    }

    /// Returns once the close has been handled, a main-queue turn later.
    private func closeHandled() async {
        let handled = expectation(description: "close handled")
        DispatchQueue.main.async { handled.fulfill() }
        await fulfillment(of: [handled], timeout: 5)
    }

    /// The thread is over and the other one has the screen, as after closing it.
    private func assertThreadEnded(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(coordinator.sessionTrees[thread.id], file: file, line: line)
        XCTAssertNotEqual(coordinator.statuses[thread.id], .running, file: file, line: line)
        XCTAssertEqual(coordinator.activeSessionId, other.id, file: file, line: line)
        XCTAssertEqual(onScreen, ids([otherPane]), "a blank canvas", file: file, line: line)
    }

    /// `exit` in the selected thread's only pane.
    func testExitingTheOnlyPaneEndsTheThread() async throws {
        try makeWindow()

        NotificationCenter.default.post(
            name: Ghostty.Notification.ghosttyCloseSurface, object: threadPane,
            userInfo: ["process_alive": false])
        await closeHandled()

        assertThreadEnded()
    }

    /// What a confirmed "Close Terminal?", AppleScript and Shortcuts run: no
    /// close notification says the pane went.
    func testClosingTheOnlyPaneWithoutANotificationEndsTheThread() async throws {
        try makeWindow()

        controller.closeSurface(threadPane, withConfirmation: false)
        await closeHandled()

        assertThreadEnded()
        XCTAssertEqual(coordinator.statuses[thread.id], .killed)
    }

    func testSwitchingAsTheLastPaneClosesStillEndsTheThread() throws {
        try makeWindow()

        controller.closeSurface(threadPane, withConfirmation: false)
        coordinator.focusSession(id: other.id)

        assertThreadEnded()
    }

    /// Closing a window with tabs empties each tab's tree on the way out; the
    /// thread must still be open at the next launch.
    func testTearingDownTheWindowNeverEndsAThread() async throws {
        try makeWindow()

        controller.surfaceTree = .init()
        await closeHandled()

        XCTAssertEqual(coordinator.statuses[thread.id], .running)
        XCTAssertNotNil(coordinator.sessionTrees[thread.id])
    }

    func testExitingOneOfTwoPanesKeepsTheThread() async throws {
        try makeWindow()
        let pane = try split(threadPane)
        coordinator.focusSession(id: thread.id)

        NotificationCenter.default.post(
            name: Ghostty.Notification.ghosttyCloseSurface, object: threadPane,
            userInfo: ["process_alive": false])
        await closeHandled()

        XCTAssertEqual(coordinator.activeSessionId, thread.id)
        XCTAssertEqual(coordinator.statuses[thread.id], .running)
        XCTAssertEqual(onScreen, ids([pane]))
        XCTAssertEqual(stored(thread), ids([pane]))
    }

    func testAClosedThreadIsNeverSavedBack() throws {
        try makeWindow()
        coordinator.focusSession(id: browser.id)
        let pane = try split(threadPane)

        coordinator.closeSession(id: thread.id)

        XCTAssertFalse(onScreen.contains(ObjectIdentifier(pane)), "a pane split beside the browser closes with its thread")
        coordinator.focusSession(id: other.id)
        coordinator.focusSession(id: browser.id)
        coordinator.focusSession(id: other.id)
        XCTAssertNil(coordinator.sessionTrees[thread.id])
        XCTAssertEqual(stored(other), ids([otherPane]))
        XCTAssertEqual(onScreen, ids([otherPane]))
    }

    func testTwoThreadsLayoutsNeverCross() throws {
        try makeWindow()
        let threadSplit = try split(threadPane)
        coordinator.focusSession(id: other.id)
        coordinator.focusSession(id: browser.id)
        let otherSplit = try split(otherPane)

        coordinator.focusSession(id: thread.id)

        assertThreadIntact(threadSplit)
        XCTAssertEqual(stored(other), ids([otherPane, otherSplit]))
        coordinator.focusSession(id: other.id)
        XCTAssertEqual(onScreen, ids([otherPane, otherSplit]))
        XCTAssertEqual(stored(thread), ids([threadPane, threadSplit]))
    }

    /// The launch reopen relaunches, in the background, the thread that is
    /// already selected.
    func testSelectingAThreadRelaunchedBehindTheScreenShowsItsNewTerminal() async throws {
        try makeWindow()
        let id = thread.id
        addTeardownBlock { SessionCoordinator.removeLauncherScript(for: id) }
        coordinator.clearRuntime(id: id)
        let relaunched = await coordinator.createSession(
            session: thread, template: .shell, project: project, commandOverride: "/bin/cat", takesFocus: false)
        XCTAssertTrue(relaunched)
        let newTerminal = stored(thread)
        XCTAssertFalse(newTerminal.contains(ObjectIdentifier(threadPane)))

        coordinator.focusSession(id: id)

        XCTAssertEqual(onScreen, newTerminal, "the old screen was saved over the new terminal")
        XCTAssertEqual(stored(thread), newTerminal)
    }

    // MARK: Undo

    /// The window's undo manager, grouped by hand so that each `event` is one
    /// Cmd+Z, as each user event is in the app.
    private func startUndoHistory() throws -> UndoManager {
        let undo = try XCTUnwrap(controller.undoManager)
        undo.removeAllActions()
        undo.groupsByEvent = false
        addTeardownBlock { @MainActor in
            undo.removeAllActions()
            undo.groupsByEvent = true
        }
        XCTAssertEqual(undo.groupingLevel, 0)
        return undo
    }

    private func event<T>(_ undo: UndoManager, _ action: () throws -> T) rethrows -> T {
        undo.beginUndoGrouping()
        defer { undo.endUndoGrouping() }
        return try action()
    }

    /// Cmd+Z until there is nothing left; the screen never changes.
    ///
    /// A switch or close that registers nothing is never wrapped in `event`:
    /// the app opens a group only on registering, and dropping a window's
    /// entries inside one leaves the stack stuck.
    private func assertUndoLeaves(
        _ views: [Ghostty.SurfaceView], _ undo: UndoManager,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        // Bounded: a stuck stack must fail, not hang.
        for _ in 0..<10 where undo.canUndo {
            undo.undo()
            XCTAssertEqual(onScreen, ids(views), "Cmd+Z moved another thread's panes here", file: file, line: line)
        }
        XCTAssertFalse(undo.canUndo, "Cmd+Z never runs out", file: file, line: line)
    }

    func testUndoAfterSwitchingFromABrowserNeverCrossesThreads() throws {
        try makeWindow()
        let undo = try startUndoHistory()
        event(undo) { coordinator.focusSession(id: other.id) }
        coordinator.focusSession(id: browser.id)

        assertUndoLeaves([otherPane], undo)

        event(undo) { coordinator.focusSession(id: thread.id) }
        XCTAssertEqual(onScreen, ids([threadPane]))
        XCTAssertEqual(stored(other), ids([otherPane]))
    }

    func testUndoAfterSwitchingThreadsNeverCrossesThem() throws {
        try makeWindow()
        let undo = try startUndoHistory()
        event(undo) { coordinator.focusSession(id: other.id) }
        event(undo) { coordinator.focusSession(id: thread.id) }

        assertUndoLeaves([threadPane], undo)

        event(undo) { coordinator.focusSession(id: other.id) }
        XCTAssertEqual(onScreen, ids([otherPane]))
        XCTAssertEqual(stored(thread), ids([threadPane]))
    }

    func testUndoAfterClosingAThreadDoesNotPutItUnderTheNext() throws {
        try makeWindow()
        let undo = try startUndoHistory()
        _ = try event(undo) { try split(threadPane) }
        coordinator.closeSession(id: thread.id)

        assertUndoLeaves([otherPane], undo)

        XCTAssertEqual(coordinator.approvalSurfaceId(forSession: other.id), otherPane.id)
        coordinator.focusSession(id: browser.id)
        event(undo) { coordinator.focusSession(id: other.id) }
        XCTAssertEqual(stored(other), ids([otherPane]))
    }

    func testUndoAfterClosingTheLastThreadsPaneBringsNothingBack() async throws {
        try makeWindow()
        coordinator.closeSession(id: other.id)
        let undo = try startUndoHistory()
        let pane = try event(undo) { try split(threadPane) }
        event(undo) { controller.closeSurface(pane, withConfirmation: false) }
        // No event group: the last pane registers nothing.
        controller.closeSurface(threadPane, withConfirmation: false)
        await closeHandled()

        assertUndoLeaves([], undo)
    }

    /// Stop, with nothing else to show: the thread's panes must stay gone.
    func testUndoAfterStoppingASplitThreadBringsNothingBack() throws {
        try makeWindow()
        coordinator.closeSession(id: other.id)
        let undo = try startUndoHistory()
        _ = try event(undo) { try split(threadPane) }
        // No event group: a stop registers nothing.
        coordinator.stopSessionWithConfirmation(id: thread.id)
        XCTAssertEqual(onScreen, [])

        assertUndoLeaves([], undo)
    }

    /// Moving it would end the thread while its process ran on elsewhere.
    func testAThreadsOnlyPaneCannotBeDraggedToAnotherWindow() throws {
        try makeWindow()
        let destination = Ghostty.SurfaceView(try XCTUnwrap(app.app), baseConfig: config)
        let second = try makeSecondWindow(destination)

        second.performSplitAction(.drop(.init(payload: threadPane, destination: destination, zone: .right)))

        XCTAssertEqual(onScreen, ids([threadPane]))
        XCTAssertEqual(coordinator.statuses[thread.id], .running)
        XCTAssertEqual(ids(Array(second.surfaceTree)), ids([destination]))
    }

    func testAPaneDraggedOutToItsOwnWindowCanBeDraggedBack() throws {
        try makeWindow()
        let pane = try split(threadPane)
        NotificationCenter.default.post(name: .ghosttySurfaceDragEndedNoTarget, object: pane)
        let moved = try XCTUnwrap(TerminalController.all.first { $0 !== controller && $0.surfaceTree.contains(pane) })
        tearDownWindow(try XCTUnwrap(moved.window))
        XCTAssertEqual(onScreen, ids([threadPane]))

        controller.performSplitAction(.drop(.init(payload: pane, destination: threadPane, zone: .right)))

        assertThreadIntact(pane)
    }

    /// Stop while the command is still being found: no terminal opens.
    func testStoppingALaunchingThreadCallsItOff() async throws {
        try makeWindow()
        coordinator.closeSession(id: other.id)
        // Not a real program, so finding it asks the login shell.
        let template = AgentTemplate(name: "slow", kind: .custom, command: "ghostties-no-such-program")
        let launch = _Concurrency.Task { [coordinator, other, project] in
            await coordinator!.createSession(session: other!, template: template, project: project!, takesFocus: false)
        }
        while !coordinator.isRunningInAnyWindow(id: other.id) { await _Concurrency.Task.yield() }
        XCTAssertFalse(coordinator.isRunning(id: other.id), "precondition: still launching")

        coordinator.stopSessionWithConfirmation(id: other.id)
        XCTAssertFalse(coordinator.isRunningInAnyWindow(id: other.id), "it can be deleted or started again")
        let opened = await launch.value

        XCTAssertFalse(opened)
        XCTAssertNil(coordinator.sessionTrees[other.id])
    }

    private func makeSecondWindow(_ pane: Ghostty.SurfaceView) throws -> TerminalController {
        let second = TerminalController(app, withSurfaceTree: SplitTree(view: pane))
        tearDownWindow(try XCTUnwrap(second.window))
        return second
    }

    private func tearDownWindow(_ window: NSWindow) {
        addTeardownBlock { @MainActor in
            window.orderOut(nil)
            window.windowController = nil
        }
    }

    func testUndoAfterDraggingAPaneToAnotherWindowKeepsItThere() throws {
        try makeWindow()
        let pane = try split(threadPane)
        let destination = Ghostty.SurfaceView(try XCTUnwrap(app.app), baseConfig: config)
        let second = try makeSecondWindow(destination)
        let undo = try startUndoHistory()
        event(undo) {
            second.performSplitAction(.drop(.init(payload: pane, destination: destination, zone: .right)))
        }
        coordinator.focusSession(id: other.id)

        assertUndoLeaves([otherPane], undo)

        XCTAssertEqual(ids(Array(second.surfaceTree)), ids([destination, pane]))
    }

    func testUndoAfterDraggingAPaneToANewWindowKeepsThatWindow() async throws {
        try makeWindow()
        let pane = try split(threadPane)
        let undo = try startUndoHistory()
        event(undo) {
            NotificationCenter.default.post(name: .ghosttySurfaceDragEndedNoTarget, object: pane)
        }
        let moved = try XCTUnwrap(TerminalController.all.first { $0 !== controller && $0.surfaceTree.contains(pane) })
        let window = try XCTUnwrap(moved.window)
        tearDownWindow(window)
        coordinator.focusSession(id: other.id)
        let closed = XCTNSNotificationExpectation(name: NSWindow.willCloseNotification, object: window)
        closed.isInverted = true

        assertUndoLeaves([otherPane], undo)

        await fulfillment(of: [closed], timeout: 1)
        XCTAssertEqual(ids(Array(moved.surfaceTree)), ids([pane]))
    }

    func testUndoingASplitDoesNothingInAnotherThread() throws {
        try makeWindow()
        let undo = try startUndoHistory()
        let pane = try event(undo) { try split(threadPane) }
        coordinator.focusSession(id: other.id)

        assertUndoLeaves([otherPane], undo)

        event(undo) { coordinator.focusSession(id: thread.id) }
        assertThreadIntact(pane)
        XCTAssertEqual(stored(other), ids([otherPane]))
    }

    func testUndoAndRedoStillWorkWithinAThread() throws {
        try makeWindow()
        let undo = try startUndoHistory()
        let pane = try event(undo) { try split(threadPane) }

        undo.undo()
        XCTAssertEqual(onScreen, ids([threadPane]))
        undo.redo()
        XCTAssertEqual(onScreen, ids([threadPane, pane]))

        event(undo) { controller.closeSurface(pane, withConfirmation: false) }
        XCTAssertEqual(onScreen, ids([threadPane]))
        undo.undo()
        assertThreadIntact(pane)
    }

    func testUndoSurvivesSelectingTheSameThreadAgain() throws {
        try makeWindow()
        let undo = try startUndoHistory()
        // One group: a selection that registers nothing must not leave an
        // empty one on top.
        let pane = try event(undo) {
            let pane = try split(threadPane)
            coordinator.focusSession(id: thread.id)
            return pane
        }
        assertThreadIntact(pane)

        undo.undo()

        XCTAssertEqual(onScreen, ids([threadPane]))
    }
}
