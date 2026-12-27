import AppKit
import Combine
import XCTest
@testable import Ghostty

/// Cmd+W with the keys in a browser that has more than one tab closes the
/// selected tab, as its close button does; the browser session stays. Its
/// last tab closes the browser (`CloseFocusedBrowserTests` has a thread beside
/// it), and Cmd+W with the keys in the terminal closes the session.
///
/// Cmd+W arrives as `.workspaceCloseSession` on the window (AppDelegate's
/// key monitor), so these post that notification. Synthetic keystrokes are
/// never sent.
///
/// Hosted, with live CEF pages, so closing a real tab runs CEF's close path.
/// If CEF cannot initialize, every test FAILS rather than skipping. Run
/// through `scripts/build-capture.sh test`, never under Sean's Dev bundle id.
/// The confirmation sheet and window close are the coordinator's DEBUG seams.
@MainActor
final class BrowserCmdWTests: XCTestCase {
    @MainActor private final class StubViewModel: TerminalViewModel {
        @Published var surfaceTree: SplitTree<Ghostty.SurfaceView> = .init()
        @Published var commandPaletteIsShowing = false
        var updateOverlayIsVisible: Bool { false }
    }

    private final class KeyableWindow: NSWindow {
        override var canBecomeKey: Bool { true }
    }

    private final class FocusableView: NSView {
        override var acceptsFirstResponder: Bool { true }
    }

    private final class PageWatcher: NSObject, CEFBrowserViewDelegate {
        var created: Set<ObjectIdentifier> = []
        func browserViewDidCreate(_ view: CEFBrowserView) { created.insert(ObjectIdentifier(view)) }
    }

    private struct NoCEF: Error {}

    private let watcher = PageWatcher()
    private var seeded: [UUID] = []
    private var asked = 0
    private var windowCloses = 0

    private func requireCEF() throws {
        CEFBridgeManager.initializeIfNeeded()
        guard CEFBridgeManager.isInitialized else {
            XCTFail("CEF did not initialize; Cmd+W on a browser tab cannot be exercised (this must fail, not skip)")
            throw NoCEF()
        }
    }

    override func tearDown() {
        for id in seeded {
            WorkspaceStore.shared.removeSessionStatus(id: id)
            WorkspaceStore.shared.removeIndicatorState(id: id)
        }
        super.tearDown()
    }

    private func host() -> (WorkspaceViewContainer, NSWindow) {
        let store = WorkspaceStore(testingProjects: [], testingSessions: [])
        let container = WorkspaceViewContainer(ghostty: Ghostty.App(), viewModel: StubViewModel(), store: store)
        let coordinator = container.coordinatorForTesting
        coordinator.agentKindLookupStoreForTesting = store
        coordinator.confirmCloseOverrideForTesting = { [weak self] _, _, proceed in
            self?.asked += 1
            proceed()
        }
        coordinator.closeWindowOverrideForTesting = { [weak self] in self?.windowCloses += 1 }
        let window = KeyableWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = container
        window.orderBack(nil)
        window.makeKey()
        container.layoutSubtreeIfNeeded()
        addTeardownBlock { @MainActor in
            window.contentView = nil
            window.orderOut(nil)
            window.close()
        }
        return (container, window)
    }

    /// A browser session with `tabs` live pages, registered with the
    /// coordinator and shown in the container.
    private func browser(
        tabs: Int,
        in container: WorkspaceViewContainer,
        presentation: BrowserPresentation
    ) throws -> (UUID, BrowserTabManager) {
        let coordinator = container.coordinatorForTesting
        let id = UUID()
        coordinator.seedBrowserSessionForTesting(id: id)
        seeded.append(id)
        let manager = try XCTUnwrap(coordinator.browserManagers[id])
        while manager.tabCount < tabs { manager.createTab(url: "about:blank") }
        for tab in manager.tabs {
            let view = CEFBrowserView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), url: "about:blank")
            view.delegate = watcher
            manager.registerBrowserView(view, for: tab.id)
        }
        container.showBrowserContent(manager, bridge: nil, presentation: presentation)
        return (id, manager)
    }

    private func terminal(in container: WorkspaceViewContainer) -> UUID {
        let id = UUID()
        container.coordinatorForTesting.seedEmptySessionTreeForTesting(id: id)
        seeded.append(id)
        return id
    }

    private func pump(_ seconds: TimeInterval, until done: () -> Bool = { false }) {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() && Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
    }

    /// Waits for the shown page to exist. Closing a page CEF is still
    /// creating is not what these tests are about.
    @discardableResult
    private func settle(_ manager: BrowserTabManager) throws -> CEFBrowserView {
        let id = try XCTUnwrap(manager.activeTabId)
        let view = try XCTUnwrap(manager.browserViews[id] as? CEFBrowserView)
        pump(20) { watcher.created.contains(ObjectIdentifier(view)) }
        XCTAssertTrue(watcher.created.contains(ObjectIdentifier(view)), "the page was never created")
        return view
    }

    /// Waits for the shown page to exist, then puts the keys in it.
    private func focusPage(of manager: BrowserTabManager, _ window: NSWindow) throws {
        XCTAssertTrue(window.makeFirstResponder(try settle(manager)))
    }

    private func pressCmdW(_ window: NSWindow) {
        NotificationCenter.default.post(name: .workspaceCloseSession, object: window)
    }

    // MARK: - Full-canvas browser

    func testCmdWInABrowserWithTwoTabsClosesOnlyTheSelectedTab() throws {
        try requireCEF()
        let (container, window) = host()
        let (id, manager) = try browser(tabs: 2, in: container, presentation: .fullCanvas)
        container.coordinatorForTesting.setActiveSessionIdForTesting(id)
        manager.switchTab(id: manager.tabs[1].id)
        let kept = manager.tabs[0].id
        try focusPage(of: manager, window)

        pressCmdW(window)
        pump(1)

        XCTAssertEqual(manager.tabs.map(\.id), [kept], "Cmd+W closes the selected tab only")
        XCTAssertEqual(manager.activeTabId, kept, "the remaining tab is selected, as after its close button")
        XCTAssertTrue(container.coordinatorForTesting.isSessionBrowser(id), "the browser session stays open")
        XCTAssertEqual(asked, 0, "closing a tab never asks")
        XCTAssertEqual(windowCloses, 0)
        XCTAssertTrue(window.isVisible, "closing a tab never closes the window")
    }

    func testCmdWOnTheLastBrowserTabClosesTheBrowserSession() throws {
        try requireCEF()
        let (container, window) = host()
        let (id, manager) = try browser(tabs: 1, in: container, presentation: .fullCanvas)
        container.coordinatorForTesting.setActiveSessionIdForTesting(id)
        try focusPage(of: manager, window)

        pressCmdW(window)

        XCTAssertEqual(asked, 1, "the last tab closes the browser through its existing confirmation")
        XCTAssertFalse(container.coordinatorForTesting.isSessionBrowser(id), "the browser session closes")
    }

    // MARK: - Browser beside a terminal

    func testCmdWInAPairedBrowserWithTwoTabsClosesOnlyTheTab() throws {
        try requireCEF()
        let (container, window) = host()
        let coordinator = container.coordinatorForTesting
        let t = terminal(in: container)
        let (b, manager) = try browser(tabs: 2, in: container, presentation: .split)
        coordinator.seedPairedBrowserForTesting(terminal: t, browser: b)
        coordinator.setActiveSessionIdForTesting(t)
        try focusPage(of: manager, window)

        pressCmdW(window)
        pump(1)

        XCTAssertEqual(manager.tabCount, 1, "Cmd+W closes one tab of the paired browser")
        XCTAssertNotNil(coordinator.sessionTrees[t], "the terminal session stays")
        XCTAssertTrue(coordinator.isSessionBrowser(b), "the paired browser stays")
        XCTAssertEqual(asked, 0)
        XCTAssertEqual(windowCloses, 0)
    }

    func testCmdWInTheTerminalBesideABrowserClosesTheTerminalSession() throws {
        try requireCEF()
        let (container, window) = host()
        let coordinator = container.coordinatorForTesting
        let t = terminal(in: container)
        let (b, manager) = try browser(tabs: 2, in: container, presentation: .split)
        coordinator.seedPairedBrowserForTesting(terminal: t, browser: b)
        coordinator.setActiveSessionIdForTesting(t)
        try settle(manager)
        let surface = FocusableView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        container.terminalCardForTesting.addSubview(surface)
        XCTAssertTrue(window.makeFirstResponder(surface))

        pressCmdW(window)

        XCTAssertNil(coordinator.sessionTrees[t], "Cmd+W in the terminal closes its session, as before")
    }
}
