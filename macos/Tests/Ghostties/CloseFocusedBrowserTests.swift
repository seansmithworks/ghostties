import AppKit
import GhosttiesCore
import XCTest
@testable import Ghostty

/// Closing a browser that has the keys, beside its thread's terminal: Cmd+W
/// (`closeWhatIsInFront`) and File > Close take its tab, then the browser,
/// never the thread, and the terminal gets the keys. With the browser alone on
/// the canvas, no terminal gets them while it is hidden.
///
/// Hosted, with live CEF pages and terminals. If CEF cannot initialize, these
/// FAIL rather than skip. The confirmation sheet is the coordinator's DEBUG
/// seam.
@MainActor
final class CloseFocusedBrowserTests: XCTestCase {
    /// A surface must never outlive the `ghostty_app_t` it was created from.
    private static var apps: [Ghostty.App] = []

    func testCmdWOnAFocusedBrowsersLastTabLeavesTheThread() async throws {
        let w = try await focusedBrowserBesideATerminal()
        var asked: [String] = []
        w.coordinator.confirmCloseOverrideForTesting = { message, _, proceed in
            asked.append(message)
            proceed()
        }

        w.container.closeWhatIsInFront()
        XCTAssertEqual(w.manager.tabCount, 1, "with another tab, only the tab")
        XCTAssertEqual(asked, [])

        try await w.focusPage()
        w.container.closeWhatIsInFront()

        XCTAssertEqual(asked, ["Close browser?"])
        XCTAssertFalse(w.coordinator.isSessionBrowser(w.browser), "the last tab takes the browser")
        XCTAssertNotNil(w.coordinator.sessionTrees[w.thread], "and never the thread")
        XCTAssertEqual(w.coordinator.activeSessionId, w.thread)
        XCTAssertNil(w.container.browserPresentation, "the terminal has the canvas")
    }

    func testTheCloseMenuInAFocusedBrowserLeavesTheTerminal() async throws {
        let w = try await focusedBrowserBesideATerminal()
        var asked: [String] = []
        w.coordinator.confirmCloseOverrideForTesting = { message, _, _ in asked.append(message) }
        let item = NSMenuItem(title: "Close", action: #selector(TerminalController.close(_:)), keyEquivalent: "")

        w.controller.close(item)
        try await _Concurrency.Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(w.manager.tabCount, 1, "the browser's tab")

        try await w.focusPage()
        w.controller.close(item)
        try await _Concurrency.Task.sleep(nanoseconds: 500_000_000)

        XCTAssertEqual(asked, ["Close browser?"])
        XCTAssertEqual(Array(w.controller.surfaceTree).count, 2, "no pane of the thread closed")
        XCTAssertNotNil(w.coordinator.sessionTrees[w.thread])
    }

    func testCmdWInAFocusedBrowsersAddressFieldLeavesTheThread() async throws {
        let w = try await focusedBrowserBesideATerminal()
        var asked: [String] = []
        w.coordinator.confirmCloseOverrideForTesting = { message, _, proceed in
            asked.append(message)
            proceed()
        }
        w.manager.closeTab(id: try XCTUnwrap(w.manager.activeTabId))
        try await w.focusPage()
        func navigationBar(in view: NSView) -> BrowserNavigationBar? {
            view as? BrowserNavigationBar ?? view.subviews.lazy.compactMap { navigationBar(in: $0) }.first
        }
        let field = try XCTUnwrap(navigationBar(in: w.container)).urlField
        let window = try XCTUnwrap(w.controller.window)
        XCTAssertTrue(window.makeFirstResponder(field))
        XCTAssertNotNil(field.currentEditor(), "the field has the keys")

        w.container.closeWhatIsInFront()

        XCTAssertEqual(asked, ["Close browser?"])
        XCTAssertFalse(w.coordinator.isSessionBrowser(w.browser))
        XCTAssertNotNil(w.coordinator.sessionTrees[w.thread], "never the thread")
        XCTAssertEqual(w.coordinator.activeSessionId, w.thread)
    }

    func testCmdWOnTheSelectedBrowserSelectsItsThread() async throws {
        let w = try await focusedBrowserBesideATerminal()
        w.coordinator.confirmCloseOverrideForTesting = { _, _, proceed in proceed() }
        w.manager.closeTab(id: try XCTUnwrap(w.manager.activeTabId))
        w.coordinator.setActiveSessionIdForTesting(w.browser)
        try await w.focusPage()

        w.container.closeWhatIsInFront()

        XCTAssertFalse(w.coordinator.isSessionBrowser(w.browser))
        XCTAssertNotNil(w.coordinator.sessionTrees[w.thread], "the thread's terminal stays")
        XCTAssertEqual(w.coordinator.activeSessionId, w.thread)
    }

    func testClosingTheFocusedBrowserGivesItsTerminalTheKeys() async throws {
        let w = try await focusedBrowserBesideATerminal()
        let window = try XCTUnwrap(w.controller.window)
        var confirm = false
        w.coordinator.confirmCloseOverrideForTesting = { _, _, proceed in if confirm { proceed() } }
        w.manager.closeTab(id: try XCTUnwrap(w.manager.activeTabId))
        try await w.focusPage()
        let page = window.firstResponder

        w.container.closeWhatIsInFront()
        XCTAssertTrue(window.firstResponder === page, "Cancel moves nothing")

        confirm = true
        w.container.closeWhatIsInFront()
        XCTAssertFalse(w.coordinator.isSessionBrowser(w.browser))
        XCTAssertTrue(window.firstResponder === w.left, "typing works at once: \(String(describing: window.firstResponder))")
    }

    func testTheTabXGivesTheTerminalTheKeysThePageHad() async throws {
        let w = try await focusedBrowserBesideATerminal()
        let window = try XCTUnwrap(w.controller.window)
        w.manager.closeTab(id: try XCTUnwrap(w.manager.activeTabId))
        try await w.focusPage()

        try w.pressTabX()

        XCTAssertEqual(w.manager.tabCount, 0)
        XCTAssertNotNil(w.coordinator.sessionTrees[w.thread], "the thread's terminal stays")
        XCTAssertEqual(w.coordinator.activeSessionId, w.thread)
        XCTAssertTrue(window.firstResponder === w.left, "\(String(describing: window.firstResponder))")
    }

    func testTheTabXMovesNoKeysFromTheTerminal() async throws {
        let w = try await focusedBrowserBesideATerminal()
        let window = try XCTUnwrap(w.controller.window)
        w.manager.closeTab(id: try XCTUnwrap(w.manager.activeTabId))
        // Waits for the page: closing one CEF is still creating is not this.
        try await w.focusPage()
        XCTAssertTrue(window.makeFirstResponder(w.right))

        try w.pressTabX()

        XCTAssertEqual(w.manager.tabCount, 0)
        XCTAssertTrue(window.firstResponder === w.right, "\(String(describing: window.firstResponder))")
    }

    // MARK: - The browser alone on the canvas

    func testTheTabXOfAFullCanvasBrowserKeepsTheKeysFromTheHiddenTerminal() async throws {
        let w = try await focusedBrowserBesideATerminal(fullCanvas: true)
        w.manager.closeTab(id: try XCTUnwrap(w.manager.activeTabId))
        try await w.focusPage()
        let hidden = try w.watchForKeysToAHiddenTerminal()

        try w.pressTabX()
        try await w.returnToTheWindow()

        XCTAssertEqual(w.manager.tabCount, 0)
        XCTAssertEqual(w.container.browserPresentation, .fullCanvas, "the empty browser stays up")
        XCTAssertEqual(hidden.count, 0, "keys reached a terminal nobody can see")
        XCTAssertTrue(w.container.browserHasKeyboardFocus, "the browser on screen keeps them")
    }

    func testAFullCanvasBrowserTakesTheKeysFromTheTerminalForGood() async throws {
        let w = try await focusedBrowserBesideATerminal()
        XCTAssertTrue(try XCTUnwrap(w.controller.window).makeFirstResponder(w.left))
        w.showFullCanvas()
        let hidden = try w.watchForKeysToAHiddenTerminal()

        try await w.returnToTheWindow()

        XCTAssertEqual(hidden.count, 0, "keys reached a terminal nobody can see")
    }

    func testCmdWOnAFullCanvasBrowserShowsTheTerminalBeforeItGetsTheKeys() async throws {
        let w = try await focusedBrowserBesideATerminal(fullCanvas: true)
        w.coordinator.confirmCloseOverrideForTesting = { _, _, proceed in proceed() }
        w.manager.closeTab(id: try XCTUnwrap(w.manager.activeTabId))
        try await w.focusPage()
        let hidden = try w.watchForKeysToAHiddenTerminal()

        w.container.closeWhatIsInFront()
        try await _Concurrency.Task.sleep(nanoseconds: 500_000_000)

        XCTAssertEqual(hidden.count, 0, "keys reached a terminal nobody could see yet")
        XCTAssertNil(w.container.browserPresentation, "the terminal has the canvas")
        XCTAssertEqual(w.coordinator.activeSessionId, w.thread)
        XCTAssertTrue(w.controller.window?.firstResponder === w.left, "and the keys")
    }

    func testTheCloseMenuUnderAFullCanvasBrowserLeavesTheHiddenTerminal() async throws {
        let w = try await focusedBrowserBesideATerminal(fullCanvas: true)
        var asked: [String] = []
        w.coordinator.confirmCloseOverrideForTesting = { message, _, _ in asked.append(message) }
        try XCTUnwrap(w.controller.window).makeFirstResponder(nil)

        w.controller.close(NSMenuItem(title: "Close", action: #selector(TerminalController.close(_:)), keyEquivalent: ""))
        try await _Concurrency.Task.sleep(nanoseconds: 500_000_000)

        XCTAssertEqual(asked, ["Close browser?"])
        XCTAssertEqual(Array(w.controller.surfaceTree).count, 2, "no pane of the thread closed")
    }

    func testAFullCanvasBrowserWithNoThreadLeftGivesTheKeysToNoTerminal() async throws {
        let w = try await focusedBrowserBesideATerminal(fullCanvas: true)
        let window = try XCTUnwrap(w.controller.window)
        w.coordinator.confirmCloseOverrideForTesting = { _, _, proceed in proceed() }
        w.coordinator.closeSession(id: w.thread)
        try await _Concurrency.Task.sleep(nanoseconds: 500_000_000)
        XCTAssertTrue(w.controller.surfaceTree.isEmpty)
        w.manager.closeTab(id: try XCTUnwrap(w.manager.activeTabId))
        try await w.focusPage()

        try w.pressTabX()
        try await w.returnToTheWindow()
        XCTAssertFalse(window.firstResponder is Ghostty.SurfaceView, "\(String(describing: window.firstResponder))")

        w.container.closeWhatIsInFront()
        try await w.returnToTheWindow()
        XCTAssertFalse(w.coordinator.isSessionBrowser(w.browser))
        XCTAssertNil(w.coordinator.activeSessionId)
        XCTAssertFalse(window.firstResponder is Ghostty.SurfaceView, "\(String(describing: window.firstResponder))")
        XCTAssertFalse(w.container.browserHasKeyboardFocus)
    }

    private final class HiddenTerminalWatch {
        var count = 0
        var observation: NSKeyValueObservation?
    }

    private struct FocusedBrowser {
        let controller: TerminalController
        let container: WorkspaceViewContainer
        let coordinator: SessionCoordinator
        let manager: BrowserTabManager
        let thread: UUID
        let browser: UUID
        /// Puts the keys in the shown page, once CEF has made it.
        let focusPage: @MainActor () async throws -> Void
        /// The thread's panes; `left` is the one the controller has focused.
        let left: Ghostty.SurfaceView
        let right: Ghostty.SurfaceView

        /// What the only tab's close button does.
        @MainActor func pressTabX() throws {
            func tabBar(in view: NSView) -> BrowserTabBar? {
                view as? BrowserTabBar ?? view.subviews.lazy.compactMap { tabBar(in: $0) }.first
            }
            let close = try XCTUnwrap(tabBar(in: container)?.tabViewsForTesting.first?.onClose)
            close()
        }

        /// Selects the browser, made to fill the canvas.
        @MainActor func showFullCanvas() {
            coordinator.agentKindLookupStoreForTesting = WorkspaceStore(testingProjects: [], testingSessions: [
                AgentSession(id: browser, name: "Browser", templateId: AgentTemplate.browser.id, projectId: UUID(),
                             browserPresentation: .fullCanvas),
            ])
            coordinator.setActiveSessionIdForTesting(browser)
            coordinator.syncBrowserPanelToActiveSession()
            XCTAssertEqual(container.browserPresentation, .fullCanvas)
            XCTAssertEqual(container.terminalCardForTesting.alphaValue, 0, "the terminal is hidden")
        }

        /// Counts every time a terminal gets the keys while its card is hidden.
        @MainActor func watchForKeysToAHiddenTerminal() throws -> HiddenTerminalWatch {
            let watch = HiddenTerminalWatch()
            let card = container.terminalCardForTesting
            watch.observation = try XCTUnwrap(controller.window).observe(\.firstResponder, options: [.new]) { window, _ in
                MainActor.assumeIsolated {
                    if window.firstResponder is Ghostty.SurfaceView, card.alphaValue == 0 { watch.count += 1 }
                }
            }
            return watch
        }

        /// What the window does when it becomes key again.
        @MainActor func returnToTheWindow() async throws {
            controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: controller.window))
            try await _Concurrency.Task.sleep(nanoseconds: 500_000_000)
        }
    }

    /// A thread with two terminal panes and, beside it, its two-tab browser
    /// holding the keys. `fullCanvas` puts the browser over it instead.
    private func focusedBrowserBesideATerminal(fullCanvas: Bool = false) async throws -> FocusedBrowser {
        CEFBridgeManager.initializeIfNeeded()
        XCTAssertTrue(CEFBridgeManager.isInitialized, "CEF did not initialize (this must fail, not skip)")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("FocusedBrowser-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let configURL = dir.appendingPathComponent("config.ghostty")
        try "confirm-close-surface = false\n".write(to: configURL, atomically: true, encoding: .utf8)
        let app = Ghostty.App(configPath: configURL.path)
        Self.apps.append(app)
        try XCTSkipIf(app.app == nil, "libghostty app failed to load")

        var config = Ghostty.SurfaceConfiguration()
        config.command = "/bin/cat"
        config.workingDirectory = NSTemporaryDirectory()
        let left = Ghostty.SurfaceView(try XCTUnwrap(app.app), baseConfig: config)
        let right = Ghostty.SurfaceView(try XCTUnwrap(app.app), baseConfig: config)
        let tree = try SplitTree(view: left).inserting(view: right, at: left, direction: .right)
        let controller = TerminalController(app, withSurfaceTree: tree)
        let window = try XCTUnwrap(controller.window)
        addTeardownBlock { @MainActor in
            window.orderOut(nil)
            window.windowController = nil
        }
        let container = try XCTUnwrap(window.contentView as? WorkspaceViewContainer)
        let coordinator = container.coordinatorForTesting
        coordinator.agentKindLookupStoreForTesting = WorkspaceStore(testingProjects: [], testingSessions: [])
        window.orderBack(nil)
        container.layoutSubtreeIfNeeded()

        let thread = UUID(), browser = UUID()
        coordinator.seedEmptySessionTreeForTesting(id: thread)
        coordinator.seedRunningSessionForTesting(id: thread)
        coordinator.seedBrowserSessionForTesting(id: browser)
        let manager = try XCTUnwrap(coordinator.browserManagers[browser])
        manager.createTab(url: "about:blank")
        let watcher = PageWatcher()
        for tab in manager.tabs {
            let view = CEFBrowserView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), url: "about:blank")
            view.delegate = watcher
            manager.registerBrowserView(view, for: tab.id)
        }
        // A browser of its own, or it would close with the thread.
        if !fullCanvas { coordinator.seedPairedBrowserForTesting(terminal: thread, browser: browser) }
        coordinator.setActiveSessionIdForTesting(thread)
        controller.focusedSurface = left
        // Shown the app's way, so the coordinator knows to take it down.
        coordinator.syncBrowserPanelToActiveSession()
        if !fullCanvas {
            XCTAssertEqual(coordinator.shownBrowserSessionId, browser)
            XCTAssertEqual(container.browserPresentation, .split)
        }

        let focusPage: @MainActor () async throws -> Void = {
            let tab = try XCTUnwrap(manager.activeTabId)
            let view = try XCTUnwrap(manager.browserViews[tab] as? CEFBrowserView)
            for _ in 0..<400 where !watcher.created.contains(ObjectIdentifier(view)) {
                try await _Concurrency.Task.sleep(nanoseconds: 50_000_000)
            }
            XCTAssertTrue(window.makeFirstResponder(view))
        }
        for _ in 0..<100 where left.window !== window || right.window !== window {
            try await _Concurrency.Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(left.window === window && right.window === window, "the panes are in the window")
        let focused = FocusedBrowser(
            controller: controller, container: container, coordinator: coordinator,
            manager: manager, thread: thread, browser: browser, focusPage: focusPage, left: left, right: right)
        if fullCanvas { focused.showFullCanvas() }
        try await focusPage()
        return focused
    }

    private final class PageWatcher: NSObject, CEFBrowserViewDelegate {
        var created: Set<ObjectIdentifier> = []
        func browserViewDidCreate(_ view: CEFBrowserView) { created.insert(ObjectIdentifier(view)) }
    }
}
