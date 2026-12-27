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

    private func makeWindow(undoTimeout: String) throws -> (TerminalController, SessionCoordinator) {
        let config = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).ghostty")
        try "undo-timeout = \(undoTimeout)\nconfirm-close-surface = false\n".write(to: config, atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(at: config) }
        let app = Ghostty.App(configPath: config.path)
        Self.apps.append(app)
        let controller = TerminalController(app)
        let window = try XCTUnwrap(controller.window)
        let coordinator = try XCTUnwrap(window.contentView as? WorkspaceViewContainer).coordinatorForTesting
        coordinator.agentKindLookupStoreForTesting = store
        window.orderBack(nil)
        return (controller, coordinator)
    }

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
            return container.coordinatorForTesting.sessionTrees.values.flatMap { Array($0) } + shown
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
        XCTAssertEqual(container.coordinatorForTesting.activeSessionId, thread.id, "its row is selected")
        XCTAssertEqual(container.browserPresentation != nil, browser, "and its browser beside it")
        try await click("started again beside the reopened window")
        container.coordinatorForTesting.focusSession(id: background.id)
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
}
