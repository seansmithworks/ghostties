import AppKit
import GhosttiesCore
import XCTest
@testable import Ghostty

/// A terminal can stay on screen, and be split, while a browser session is the
/// selection. Its layout is filed under the thread on screen, never lost and
/// never filed under another.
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
        try "confirm-close-surface = false\n".write(to: configURL, atomically: true, encoding: .utf8)
        app = Ghostty.App(configPath: configURL.path)
        Self.apps.append(app)
        try XCTSkipIf(app.app == nil, "libghostty app failed to load")

        config.command = "/bin/cat"
        config.workingDirectory = NSTemporaryDirectory()
        threadPane = Ghostty.SurfaceView(try XCTUnwrap(app.app), baseConfig: config)
        otherPane = Ghostty.SurfaceView(try XCTUnwrap(app.app), baseConfig: config)
        controller = TerminalController(app, withSurfaceTree: SplitTree(view: threadPane))
        let window = try XCTUnwrap(controller.window)
        addTeardownBlock { @MainActor in
            window.orderOut(nil)
            window.windowController = nil
        }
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
}
