import AppKit
import Combine
import XCTest
import GhosttiesCore
@testable import Ghostty

/// A thread's terminal and its browser are two views of it, and neither is
/// the main one: the thread shows either or both, remembers which, and comes
/// back to it (`SessionCanvas`; its own rules are tested in GhosttiesCore).
/// Every store is the injected persistence-disabled kind, never
/// `WorkspaceStore.shared`, and no test needs CEF.
@MainActor
final class ThreadCanvasTests: XCTestCase {
    private let atlas = Project(name: "atlas-api", rootPath: "~/Code/atlas-api")

    private func terminal(_ name: String) -> AgentSession {
        AgentSession(name: name, templateId: UUID(), projectId: atlas.id)
    }

    private func browser(_ name: String, made presentation: BrowserPresentation? = nil) -> AgentSession {
        AgentSession(
            name: name, templateId: AgentTemplate.browser.id, projectId: atlas.id,
            browserPresentation: presentation
        )
    }

    /// `pairs`: each thread and its browser.
    private func seed(
        _ coordinator: SessionCoordinator,
        _ sessions: [AgentSession],
        pairs: [(AgentSession, AgentSession)]
    ) {
        for session in sessions {
            if session.templateId == AgentTemplate.browser.id {
                coordinator.seedBrowserSessionForTesting(id: session.id)
            } else {
                coordinator.seedEmptySessionTreeForTesting(id: session.id)
                coordinator.seedRunningSessionForTesting(id: session.id)
            }
        }
        for (thread, page) in pairs {
            coordinator.seedPairedBrowserForTesting(terminal: thread.id, browser: page.id)
        }
    }

    private func makeCoordinator(
        _ sessions: [AgentSession],
        pairs: [(AgentSession, AgentSession)]
    ) -> SessionCoordinator {
        let store = WorkspaceStore(testingProjects: [atlas], testingSessions: sessions)
        let coordinator = SessionCoordinator()
        coordinator.agentKindLookupStoreForTesting = store
        seed(coordinator, sessions, pairs: pairs)
        return coordinator
    }

    // MARK: What a thread shows

    func testAThreadShowsEitherViewOrBoth() {
        let race = terminal("reconnect race"), page = browser("Browser 1")
        let coordinator = makeCoordinator([race, page], pairs: [(race, page)])
        coordinator.focusSession(id: race.id)
        XCTAssertEqual(coordinator.canvas(for: race.id), .both, "a new browser starts beside the terminal")
        XCTAssertEqual(coordinator.shownBrowserPresentation, .split)

        coordinator.setCanvas(.browser, for: race.id)
        XCTAssertEqual(coordinator.shownBrowserSessionId, page.id)
        XCTAssertEqual(coordinator.shownBrowserPresentation, .fullCanvas)
        XCTAssertEqual(coordinator.activeSessionId, race.id, "still the same thread, showing its other view")

        coordinator.setCanvas(.terminal, for: race.id)
        XCTAssertNil(coordinator.shownBrowserSessionId)
        XCTAssertNil(coordinator.shownBrowserPresentation)
        XCTAssertEqual(coordinator.activeSessionId, race.id)
        XCTAssertTrue(coordinator.isSessionBrowser(page.id), "put away, not closed")
    }

    func testEachThreadComesBackToWhatItWasShowing() {
        let race = terminal("reconnect race"), racePage = browser("Browser 1")
        let docs = terminal("docs"), docsPage = browser("Browser 2")
        let coordinator = makeCoordinator(
            [race, racePage, docs, docsPage], pairs: [(race, racePage), (docs, docsPage)])
        coordinator.focusSession(id: race.id)
        coordinator.setCanvas(.browser, for: race.id)
        coordinator.focusSession(id: docs.id)
        coordinator.setCanvas(.terminal, for: docs.id)

        coordinator.focusSession(id: race.id)
        XCTAssertEqual(coordinator.shownBrowserSessionId, racePage.id)
        XCTAssertEqual(coordinator.shownBrowserPresentation, .fullCanvas)

        coordinator.focusSession(id: docs.id)
        XCTAssertNil(coordinator.shownBrowserSessionId, "its browser was put away, so it stays away")
    }

    func testMovingAnotherThreadsBrowserLeavesTheCanvasAlone() {
        let race = terminal("reconnect race"), page = browser("Browser 1"), shell = terminal("shell")
        let coordinator = makeCoordinator([race, page, shell], pairs: [(race, page)])
        coordinator.focusSession(id: shell.id)

        coordinator.setCanvas(.browser, for: race.id)

        XCTAssertNil(coordinator.shownBrowserSessionId)
        XCTAssertEqual(coordinator.canvas(for: race.id), .browser, "for when it is next selected")
    }

    func testAThreadWithNoBrowserShowsItsTerminal() {
        let shell = terminal("shell")
        let coordinator = makeCoordinator([shell], pairs: [])
        coordinator.focusSession(id: shell.id)

        coordinator.setCanvas(.browser, for: shell.id)

        XCTAssertEqual(coordinator.canvas(for: shell.id), .terminal)
        XCTAssertNil(coordinator.activeThreadWithBrowser)
        XCTAssertNil(coordinator.shownBrowserSessionId)
    }

    // MARK: What brings a view back

    func testAnsweringInTheTerminalBringsItBackBesideTheBrowser() {
        let race = terminal("reconnect race"), page = browser("Browser 1")
        let coordinator = makeCoordinator([race, page], pairs: [(race, page)])
        coordinator.focusSession(id: race.id)
        coordinator.setCanvas(.browser, for: race.id)

        coordinator.focusTerminal(id: race.id)
        XCTAssertEqual(coordinator.shownBrowserPresentation, .split)

        coordinator.setCanvas(.terminal, for: race.id)
        coordinator.focusTerminal(id: race.id)
        XCTAssertNil(coordinator.shownBrowserPresentation, "the terminal is already up: nothing to bring back")
    }

    func testClosingTheBrowserGivesTheTerminalTheCanvas() {
        let race = terminal("reconnect race"), page = browser("Browser 1"), next = browser("Browser 2")
        let coordinator = makeCoordinator([race, page, next], pairs: [(race, page)])
        coordinator.focusSession(id: race.id)
        coordinator.setCanvas(.browser, for: race.id)

        coordinator.closeSession(id: page.id)
        XCTAssertEqual(coordinator.activeSessionId, race.id)
        XCTAssertNil(coordinator.shownBrowserPresentation)
        XCTAssertEqual(coordinator.canvas(for: race.id), .terminal)

        coordinator.seedPairedBrowserForTesting(terminal: race.id, browser: next.id)
        XCTAssertEqual(coordinator.canvas(for: race.id), .both, "its next browser starts beside the terminal")
    }

    // MARK: On screen

    @MainActor private final class StubViewModel: TerminalViewModel {
        @Published var surfaceTree: SplitTree<Ghostty.SurfaceView> = .init()
        @Published var commandPaletteIsShowing = false
        var updateOverlayIsVisible: Bool { false }
    }

    private final class KeyView: NSView {
        override var acceptsFirstResponder: Bool { true }
    }

    private func host(
        _ sessions: [AgentSession],
        pairs: [(AgentSession, AgentSession)]
    ) -> (WorkspaceViewContainer, SessionCoordinator, NSWindow) {
        let store = WorkspaceStore(testingProjects: [atlas], testingSessions: sessions)
        let container = WorkspaceViewContainer(ghostty: Ghostty.App(), viewModel: StubViewModel(), store: store)
        let coordinator = container.coordinatorForTesting
        coordinator.agentKindLookupStoreForTesting = store
        coordinator.containerView = container
        seed(coordinator, sessions, pairs: pairs)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = container
        container.layoutSubtreeIfNeeded()
        addTeardownBlock { @MainActor in
            window.contentView = nil
            window.close()
        }
        return (container, coordinator, window)
    }

    private func navigationBar(in view: NSView) -> BrowserNavigationBar? {
        if let bar = view as? BrowserNavigationBar { return bar }
        for sub in view.subviews { if let bar = navigationBar(in: sub) { return bar } }
        return nil
    }

    func testToggleBrowserPutsAThreadsBrowserAwayAndBringsItBackBesideTheTerminal() {
        let race = terminal("reconnect race"), page = browser("Browser 1")
        let (container, coordinator, _) = host([race, page], pairs: [(race, page)])
        coordinator.focusSession(id: race.id)
        XCTAssertEqual(container.browserPresentation, .split)

        container.toggleBrowser()
        XCTAssertNil(container.browserPresentation)
        container.toggleBrowser()
        XCTAssertEqual(container.browserPresentation, .split)

        coordinator.setCanvas(.browser, for: race.id)
        XCTAssertEqual(container.browserPresentation, .fullCanvas)
        container.toggleBrowser()
        XCTAssertNil(container.browserPresentation, "Cmd+B on a browser that has the canvas shows the terminal")
        XCTAssertEqual(coordinator.activeSessionId, race.id, "and stays on the thread")
    }

    func testTheExpandButtonFillsTheCanvasAndPutsItBack() throws {
        let race = terminal("reconnect race"), page = browser("Browser 1")
        let (container, coordinator, _) = host([race, page], pairs: [(race, page)])
        coordinator.focusSession(id: race.id)
        let button = try XCTUnwrap(navigationBar(in: container)).fullCanvasButton
        XCTAssertFalse(button.isHidden)
        XCTAssertEqual(button.toolTip, "Fill Canvas")

        button.performClick(nil)
        XCTAssertEqual(container.browserPresentation, .fullCanvas)
        XCTAssertEqual(button.toolTip, "Show Beside Terminal")

        button.performClick(nil)
        XCTAssertEqual(container.browserPresentation, .split)
        XCTAssertEqual(button.toolTip, "Fill Canvas")
    }

    func testABrowserThatIsItsOwnSessionHasNoExpandButton() throws {
        let race = terminal("reconnect race"), paired = browser("Browser 1")
        let alone = browser("Browser 2", made: .split)
        let (container, coordinator, _) = host([race, paired, alone], pairs: [(race, paired)])
        let button = try XCTUnwrap(navigationBar(in: container)).fullCanvasButton

        coordinator.focusSession(id: race.id)
        XCTAssertFalse(button.isHidden)
        coordinator.focusSession(id: alone.id)
        XCTAssertEqual(container.browserPresentation, .split, "same place on screen as the thread's")
        XCTAssertTrue(button.isHidden, "it has no terminal to sit beside")
    }

    func testTheTerminalTakesTheKeysBackWhenItsBrowserLeaves() {
        let race = terminal("reconnect race"), page = browser("Browser 1")
        let (container, coordinator, window) = host([race, page], pairs: [(race, page)])
        let surface = KeyView(frame: NSRect(x: 0, y: 0, width: 50, height: 50))
        container.terminalCardForTesting.addSubview(surface)
        container.terminalKeyTargetForTesting = surface
        coordinator.focusSession(id: race.id)
        XCTAssertTrue(window.makeFirstResponder(surface))

        coordinator.setCanvas(.browser, for: race.id)
        XCTAssertFalse(window.firstResponder === surface, "no typing into a terminal nobody can see")

        coordinator.setCanvas(.terminal, for: race.id)
        XCTAssertTrue(window.firstResponder === surface)
    }

    func testATerminalUnderItsBrowserNeverKeepsTheKeys() async {
        let race = terminal("reconnect race"), page = browser("Browser 1")
        let (container, coordinator, window) = host([race, page], pairs: [(race, page)])
        let surface = KeyView(frame: NSRect(x: 0, y: 0, width: 50, height: 50))
        container.terminalCardForTesting.addSubview(surface)
        coordinator.focusSession(id: race.id)
        coordinator.setCanvas(.browser, for: race.id)

        // What a split pane that exits does.
        window.makeFirstResponder(surface)
        await _Concurrency.Task.yield()
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }

        XCTAssertFalse(window.firstResponder === surface)
    }

    // MARK: History has the canvas

    func testFillingTheCanvasTakesItFromHistory() {
        let race = terminal("reconnect race"), page = browser("Browser 1")
        let (container, coordinator, _) = host([race, page], pairs: [(race, page)])
        coordinator.focusSession(id: race.id)
        coordinator.presentHistory()

        coordinator.setCanvas(.browser, for: race.id)

        XCTAssertFalse(coordinator.isHistoryPresented)
        XCTAssertEqual(container.browserPresentation, .fullCanvas)
    }

    func testToggleBrowserUnderHistoryBringsTheBrowserUpBesideIt() async {
        let race = terminal("reconnect race"), page = browser("Browser 1")
        let (container, coordinator, _) = host([race, page], pairs: [(race, page)])
        coordinator.focusSession(id: race.id)
        coordinator.setCanvas(.browser, for: race.id)
        coordinator.presentHistory()
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }

        container.toggleBrowser()

        XCTAssertTrue(coordinator.isHistoryPresented)
        XCTAssertEqual(container.browserPresentation, .split, "nobody could see it, so Cmd+B shows it")
    }

    // MARK: Cmd+W

    func testClosingACanvasFillingBrowserLeavesItsAgentRunning() {
        let race = terminal("reconnect race"), page = browser("Browser 1")
        let coordinator = makeCoordinator([race, page], pairs: [(race, page)])
        var asked: [String] = []
        coordinator.confirmCloseOverrideForTesting = { message, _, proceed in
            asked.append(message)
            proceed()
        }
        coordinator.focusSession(id: race.id)
        coordinator.setCanvas(.browser, for: race.id)

        coordinator.closeCurrentSessionWithConfirmation()

        XCTAssertEqual(asked, ["Close browser?"])
        XCTAssertFalse(coordinator.isSessionBrowser(page.id))
        XCTAssertTrue(coordinator.ownsTerminalSession(race.id))
        XCTAssertEqual(coordinator.activeSessionId, race.id)
        XCTAssertNil(coordinator.shownBrowserPresentation, "the terminal has the canvas")
    }

    func testCmdBOnABrowserOfItsOwnShowsATerminal() {
        let race = terminal("reconnect race"), page = browser("Browser 1")
        let alone = browser("Browser 2", made: .fullCanvas)
        let coordinator = makeCoordinator([race, page, alone], pairs: [(race, page)])
        coordinator.focusSession(id: race.id)
        coordinator.setCanvas(.browser, for: race.id)
        coordinator.focusSession(id: alone.id)

        XCTAssertTrue(coordinator.selectTerminalBehindActiveBrowser())

        XCTAssertEqual(coordinator.activeSessionId, race.id)
        XCTAssertEqual(coordinator.shownBrowserPresentation, .split, "not one browser for another")
    }
}
