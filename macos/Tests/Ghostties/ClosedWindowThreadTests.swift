import AppKit
import GhosttiesCore
import XCTest
@testable import Ghostty

/// A closed window's threads run for as long as Undo can bring it back, and
/// belong to it: another window can't start them meanwhile, and an undo returns
/// them to the reopened window. After that another window can start them again.
///
/// Closed the app's way, with real terminals.
@MainActor
final class ClosedWindowThreadTests: XCTestCase {
    /// A surface must never outlive the `ghostty_app_t` it was created from.
    private static var apps: [Ghostty.App] = []

    private let project = Project(name: "p", rootPath: NSTemporaryDirectory())
    private lazy var thread = AgentSession(name: "t", templateId: AgentTemplate.shell.id, projectId: project.id)
    private lazy var background = AgentSession(name: "b", templateId: AgentTemplate.shell.id, projectId: project.id)
    private lazy var store = WorkspaceStore(testingProjects: [project], testingSessions: [thread, background])
    private weak var closedWindowsCoordinator: SessionCoordinator?

    private var seenOnboarding: Any?
    private let onboardingKey = "ghostties.hasSeenOnboarding"

    override func setUp() {
        super.setUp()
        seenOnboarding = AppDefaults.store.object(forKey: onboardingKey)
        AppDefaults.store.set(true, forKey: onboardingKey)
    }

    override func tearDown() {
        AppDefaults.store.set(seenOnboarding, forKey: onboardingKey)
        super.tearDown()
    }

    /// Before any terminal: loading CEF swaps memory functions under whatever
    /// other threads are doing, and can crash them.
    private func loadCEF() {
        CEFBridgeManager.initializeIfNeeded()
        XCTAssertTrue(CEFBridgeManager.isInitialized, "CEF did not initialize (this must fail, not skip)")
    }

    private func settle(_ seconds: Double) async throws {
        try await _Concurrency.Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private func makeWindow(undoTimeout: String, confirms: Bool = false) throws -> (TerminalController, SessionCoordinator) {
        let config = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).ghostty")
        try "undo-timeout = \(undoTimeout)\nconfirm-close-surface = \(confirms)\n".write(to: config, atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(at: config) }
        let app = Ghostty.App(configPath: config.path)
        Self.apps.append(app)
        let controller = TerminalController(app)
        let window = try XCTUnwrap(controller.window)
        let coordinator = try XCTUnwrap(window.contentView as? WorkspaceViewContainer).coordinator
        coordinator.agentKindLookupStoreForTesting = store
        window.orderBack(nil)
        return (controller, coordinator)
    }

    private func waitUntil(_ timeout: Double = 10, _ done: () -> Bool) async throws -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !done(), Date() < deadline { try await settle(0.1) }
        return done()
    }

    private func isAlive(_ pid: Int) -> Bool { kill(pid_t(pid), 0) == 0 }

    // MARK: Once the window is gone for good

    /// The first run's sheet, when the window closes.
    private enum Welcome { case seen, up, dismissed }

    /// Runs the thread in a new window, shows it a browser if asked, and
    /// closes the window. Nothing here outlives the call.
    private func runThreadAndCloseItsWindow(browser: Bool, welcome: Welcome) async throws {
        let (controller, coordinator) = try makeWindow(undoTimeout: "3s")
        closedWindowsCoordinator = coordinator
        let launched = await coordinator.relaunch(session: thread, mode: .fresh)
        XCTAssertTrue(launched)
        if browser {
            XCTAssertTrue(coordinator.showPairedBrowserForActiveTerminal())
            XCTAssertNotNil((controller.window?.contentView as? WorkspaceViewContainer)?.browserPresentation)
        }
        // Whatever the window does once it is up has started.
        try await settle(3)
        XCTAssertEqual(controller.window?.attachedSheet != nil, welcome != .seen, "the welcome sheet")
        if welcome == .dismissed {
            // What its button does.
            AppDefaults.store.set(true, forKey: onboardingKey)
            try await settle(2)
            XCTAssertNil(controller.window?.attachedSheet, "the welcome sheet is dismissed")
        }
        controller.closeWindowImmediately()
    }

    private func checkTheThreadStartsElsewhere(browser: Bool = false, welcome: Welcome = .seen) async throws {
        if browser { loadCEF() }
        if welcome != .seen { AppDefaults.store.set(false, forKey: onboardingKey) }
        try await runThreadAndCloseItsWindow(browser: browser, welcome: welcome)
        let other = SessionCoordinator()
        other.agentKindLookupStoreForTesting = store
        var launches = 0
        other.launchOverrideForTesting = { launches += 1; return true }

        for _ in 0..<150 where other.isRunningInAnyWindow(id: thread.id) {
            try await settle(0.1)
        }
        XCTAssertNil(closedWindowsCoordinator, "the closed window's coordinator is still alive")
        await other.relaunch(session: thread, mode: .fresh)
        XCTAssertEqual(launches, 1, "the thread starts in the other window")
    }

    func testAClosedWindowsThreadStartsInAnother() async throws {
        try await checkTheThreadStartsElsewhere()
    }

    func testAClosedWindowsThreadWithABrowserStartsInAnother() async throws {
        try await checkTheThreadStartsElsewhere(browser: true)
    }

    func testAWindowClosedUnderTheWelcomeSheetLetsItsThreadGo() async throws {
        try await checkTheThreadStartsElsewhere(welcome: .up)
    }

    func testAWindowClosedAfterTheWelcomeSheetLetsItsThreadGo() async throws {
        try await checkTheThreadStartsElsewhere(welcome: .dismissed)
    }

    // MARK: While Undo can bring it back

    /// The shells running as `id`, wherever their terminals are.
    private func processes(of id: UUID) -> Set<Int> {
        Set(NSApp.windows.compactMap { $0.contentView as? WorkspaceViewContainer }.flatMap { container in
            let shown = (container.window?.windowController as? TerminalController).map { Array($0.surfaceTree) } ?? []
            return container.coordinator.sessionTrees.values.flatMap { Array($0) } + shown
        }.filter { $0.ghosttiesSessionId == id && !$0.processExited }.compactMap { $0.surfaceModel?.foregroundPID })
    }

    /// Closes a window, clicks its threads in another, undoes the close, and
    /// clicks them again.
    private func checkUndoingTheClose(browser: Bool) async throws {
        if browser { loadCEF() }
        let (other, otherCoordinator) = try makeWindow(undoTimeout: "30s")
        let undoManager = try XCTUnwrap((NSApp.delegate as? AppDelegate)?.undoManager)
        undoManager.removeAllActions()
        let before = Set(TerminalController.all.map(ObjectIdentifier.init))
        func closeOne() async throws -> (shown: Set<Int>, hidden: Set<Int>) {
            let (closing, coordinator) = try makeWindow(undoTimeout: "30s")
            for session in [background, thread] {
                let launched = await coordinator.relaunch(session: session, mode: .fresh)
                XCTAssertTrue(launched)
            }
            if browser { XCTAssertTrue(coordinator.showPairedBrowserForActiveTerminal()) }
            try await settle(3)
            let running = (processes(of: thread.id), processes(of: background.id))
            closing.closeWindowImmediately()
            return running
        }
        let running = try await closeOne()
        XCTAssertEqual(running.shown.count, 1, "setup")
        XCTAssertEqual(running.hidden.count, 1, "setup")
        try await settle(2)

        func click(_ message: String) async throws {
            for session in [thread, background] {
                let started = await otherCoordinator.relaunch(session: session, mode: .fresh, takesFocus: false)
                XCTAssertFalse(started, "\(session.name) \(message)")
            }
            try await settle(1)
        }
        try await click("started while its window could come back")
        undoManager.undo()
        try await settle(2)

        let reopened = try XCTUnwrap(TerminalController.all.first { !before.contains(ObjectIdentifier($0)) && $0.window?.isVisible == true })
        let container = try XCTUnwrap(reopened.window?.contentView as? WorkspaceViewContainer)
        XCTAssertEqual(processes(of: thread.id), running.shown, "the same shell, and only that")
        XCTAssertEqual(processes(of: background.id), running.hidden, "the one not on screen as well")
        XCTAssertEqual(container.coordinator.activeSessionId, thread.id, "its row is selected")
        XCTAssertEqual(container.browserPresentation != nil, browser, "and its browser beside it")
        try await click("started again beside the reopened window")
        container.coordinator.focusSession(id: background.id)
        XCTAssertEqual(reopened.surfaceTree.first?.ghosttiesSessionId, background.id, "its row works")

        undoManager.removeAllActions()
        for controller in [reopened, other] { controller.window?.close() }
    }

    func testUndoingTheCloseBringsBackTheOneCopyOfEachThread() async throws {
        try await checkUndoingTheClose(browser: false)
    }

    func testUndoingTheCloseBringsBackTheBrowserToo() async throws {
        try await checkUndoingTheClose(browser: true)
    }

    /// Runs both threads in a window, `thread` on screen, and closes it with
    /// Undo able to bring it back.
    private func closeAWindowWithBothThreads() async throws -> (coordinator: SessionCoordinator, shown: Int, hidden: Int) {
        let (closing, coordinator) = try makeWindow(undoTimeout: "30s")
        let undoManager = try XCTUnwrap((NSApp.delegate as? AppDelegate)?.undoManager)
        undoManager.removeAllActions()
        for session in [background, thread] {
            let launched = await coordinator.relaunch(session: session, mode: .fresh)
            XCTAssertTrue(launched)
        }
        try await settle(3)
        let shown = try XCTUnwrap(processes(of: thread.id).first), hidden = try XCTUnwrap(processes(of: background.id).first)
        closing.closeWindowImmediately()
        return (coordinator, shown, hidden)
    }

    /// Cmd+Z, and the window it brings back.
    private func undoTheClose() async throws -> (TerminalController, WorkspaceViewContainer) {
        let before = Set(TerminalController.all.map(ObjectIdentifier.init))
        let undoManager = try XCTUnwrap((NSApp.delegate as? AppDelegate)?.undoManager)
        undoManager.undo()
        try await settle(1)
        let reopened = try XCTUnwrap(
            TerminalController.all.first { !before.contains(ObjectIdentifier($0)) && $0.window?.isVisible == true }, "the window is back")
        addTeardownBlock { @MainActor in
            undoManager.removeAllActions()
            reopened.window?.close()
        }
        return (reopened, try XCTUnwrap(reopened.window?.contentView as? WorkspaceViewContainer))
    }

    /// The row, the terminal and what Cmd+W would close are one thread.
    private func assertShows(_ session: AgentSession, _ window: (TerminalController, WorkspaceViewContainer), line: UInt = #line) {
        XCTAssertEqual(window.1.coordinator.activeSessionId, session.id, "the selected row", line: line)
        XCTAssertEqual(window.0.surfaceTree.compactMap(\.ghosttiesSessionId), [session.id], "the terminal on screen", line: line)
    }

    private func checkStoppingEndsTheProcess(_ stop: (SessionCoordinator) -> Void) async throws {
        let closed = try await closeAWindowWithBothThreads()
        let (other, otherCoordinator) = try makeWindow(undoTimeout: "30s")
        defer { other.window?.close() }
        stop(otherCoordinator)
        let ended = try await waitUntil { !self.isAlive(closed.shown) }
        XCTAssertTrue(ended, "the stopped thread's process is still running")
        XCTAssertFalse(otherCoordinator.isRunningInAnyWindow(id: thread.id))
    }

    func testStoppingAClosedWindowsThreadEndsItAndUndoDoesNotBringItBack() async throws {
        try await checkStoppingEndsTheProcess { $0.stopSessionWithConfirmation(id: self.thread.id) }
        let window = try await undoTheClose()
        XCTAssertFalse(window.1.coordinator.isRunning(id: thread.id))
        XCTAssertEqual(processes(of: thread.id), [])
        assertShows(background, window)
    }

    func testRemovingTheProjectEndsAClosedWindowsThreads() async throws {
        try await checkStoppingEndsTheProcess { _ in self.store.removeProject(id: self.project.id) }
        let window = try await undoTheClose()
        XCTAssertEqual(processes(of: thread.id).union(processes(of: background.id)), [])
        XCTAssertTrue(window.0.surfaceTree.isEmpty)
    }

    func testAThreadThatEndsWhileItsWindowIsClosedIsNotRunningAfterUndo() async throws {
        let closed = try await closeAWindowWithBothThreads()
        XCTAssertEqual(kill(pid_t(closed.shown), SIGKILL), 0)
        let ended = try await waitUntil { !closed.coordinator.isRunning(id: self.thread.id) }
        XCTAssertTrue(ended, "its row still says running")
        assertShows(background, try await undoTheClose())
    }

    func testPickingAClosedWindowsThreadShowsItAfterUndo() async throws {
        _ = try await closeAWindowWithBothThreads()
        // The menu bar's row.
        NotificationCenter.default.post(name: .menuBarFocusSession, object: nil, userInfo: ["sessionId": background.id])
        try await settle(0.5)
        assertShows(background, try await undoTheClose())
    }

    func testUndoBringsBackAWindowWithNothingOnScreenAndItsThread() async throws {
        let (closing, coordinator) = try makeWindow(undoTimeout: "30s")
        let undoManager = try XCTUnwrap((NSApp.delegate as? AppDelegate)?.undoManager)
        undoManager.removeAllActions()
        let launched = await coordinator.relaunch(session: background, mode: .fresh, takesFocus: false)
        XCTAssertTrue(launched)
        try await settle(2)
        // The new window's own shell, which is no thread.
        closing.closeSurface(try XCTUnwrap(closing.surfaceTree.first), withConfirmation: false)
        XCTAssertTrue(closing.surfaceTree.isEmpty, "setup")
        let running = processes(of: background.id)
        XCTAssertEqual(running.count, 1, "setup")
        closing.closeWindowImmediately()
        try await settle(1)
        _ = try await undoTheClose()
        XCTAssertEqual(processes(of: background.id), running)
    }

    // MARK: A thread that moved to another window

    func testClosingAThreadsOldWindowLeavesItRunningInItsNewOne() async throws {
        var old: (TerminalController, SessionCoordinator)? = try makeWindow(undoTimeout: "0s")
        closedWindowsCoordinator = old?.1
        let first = await old?.1.relaunch(session: thread, mode: .fresh)
        XCTAssertEqual(first, true)
        old?.1.stopSessionWithConfirmation(id: thread.id)
        let (new, newCoordinator) = try makeWindow(undoTimeout: "0s")
        defer { new.window?.close() }
        let second = await newCoordinator.relaunch(session: thread, mode: .fresh)
        XCTAssertTrue(second)
        store.updateIndicatorState(id: thread.id, state: .processing)
        old?.0.closeWindowImmediately()
        old = nil
        let freed = try await waitUntil { self.closedWindowsCoordinator == nil }
        XCTAssertTrue(freed, "setup")
        XCTAssertEqual(store.globalStatuses[thread.id], .running)
        XCTAssertNotNil(store.globalIndicatorStates[thread.id], "Cmd+W asks before closing it")
    }

    // MARK: Asking first

    /// A window with an idle shell on screen and `background` busy behind it.
    private func makeWindowBusyBehindTheScreen() async throws -> TerminalController {
        let (controller, coordinator) = try makeWindow(undoTimeout: "0s", confirms: true)
        for session in [background, thread] {
            let launched = await coordinator.relaunch(session: session, mode: .fresh)
            XCTAssertTrue(launched)
        }
        let hidden = try XCTUnwrap(coordinator.sessionTrees[background.id]?.first)
        let idle = try await waitUntil { !controller.surfaceTree.contains { $0.needsConfirmQuit } && !hidden.needsConfirmQuit }
        XCTAssertTrue(idle, "setup: both shells are at their prompts")
        // Text is a paste, which the shell doesn't run by itself.
        hidden.surfaceModel?.sendText("sleep 1000")
        hidden.surfaceModel?.sendKeyEvent(.init(key: .enter, text: "\r"))
        let busy = try await waitUntil { hidden.needsConfirmQuit }
        XCTAssertTrue(busy, "setup")
        XCTAssertFalse(controller.surfaceTree.contains { $0.needsConfirmQuit }, "setup")
        return controller
    }

    private func sheet(on controller: TerminalController) async throws -> NSWindow? {
        _ = try await waitUntil(2) { controller.window?.attachedSheet != nil }
        return controller.window?.attachedSheet
    }

    private func texts(_ view: NSView?) -> [String] {
        guard let view else { return [] }
        return ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(texts)
    }

    func testClosingAWindowAsksForAThreadThatIsNotOnScreen() async throws {
        let controller = try await makeWindowBusyBehindTheScreen()
        controller.closeWindow(nil)
        let sheet = try await sheet(on: controller)
        XCTAssertTrue(texts(sheet?.contentView).contains("Close Window?"), "it closed without asking")
        if let sheet { controller.window?.endSheet(sheet, returnCode: .alertSecondButtonReturn) }
        try await settle(0.5)
        XCTAssertEqual(controller.window?.isVisible, true, "Cancel keeps it")
        controller.closeWindowImmediately()
    }

    func testClosingAllWindowsAsksForAThreadThatIsNotOnScreen() async throws {
        let controller = try await makeWindowBusyBehindTheScreen()
        TerminalController.closeAllWindows()
        let sheet = try await sheet(on: controller)
        XCTAssertTrue(texts(sheet?.contentView).contains("Close All Windows?"), "they closed without asking")
        if let sheet { controller.window?.endSheet(sheet, returnCode: .alertSecondButtonReturn) }
        try await settle(0.5)
        XCTAssertEqual(controller.window?.isVisible, true, "Cancel keeps it")
        controller.closeWindowImmediately()
    }
}
