import AppKit

/// The browser view of a session: `TerminalSessionHost`'s twin.
///
/// Owns the browsers a window's sessions are seen through, with everything
/// that lives exactly as long as one: its tabs, the bridge that carries CEF's
/// callbacks, and the folders served to it. Which session a browser belongs
/// to, and when it is on screen, is `SessionCoordinator`'s.
@MainActor
final class BrowserSessionHost {
    /// Session → its browser's tabs.
    private(set) var managers: [UUID: BrowserTabManager] = [:]

    /// Bridges CEF callbacks to the browser UI. Keyed by session ID.
    private var bridges: [UUID: BrowserSessionBridge] = [:]

    /// Folders being served to a browser (`gt browser open <path>`, a clicked
    /// file, the composer). Runtime only. Each lives as long as its browser,
    /// since any of its tabs (or their history) may still show it.
    var contentServers: [UUID: [LocalContentServer]] = [:]

    #if DEBUG
    /// Browser session -> its page's DevTools target id, as `gt browser
    /// open` reported it. Runtime only.
    var devToolsTargets: [UUID: String] = [:]
    #endif

    // MARK: - Opening and closing

    /// Starts CEF if it isn't running. False when it cannot.
    func startIfNeeded() -> Bool {
        CEFBridgeManager.initializeIfNeeded()
        return CEFBridgeManager.isInitialized
    }

    /// Makes a browser with one tab at `url`, not yet anyone's. `onCloseTab`
    /// is told when a page asks to close from outside the app. Call
    /// `adopt(_:for:)` to give it to the session.
    func make(url: String, for sessionId: UUID, onCloseTab: @escaping (UUID) -> Void) -> BrowserTabManager {
        let manager = BrowserTabManager()
        let bridge = BrowserSessionBridge(sessionId: sessionId, tabManager: manager)
        bridge.onCloseRequested = onCloseTab
        addPage(url: url, to: manager, bridge: bridge)
        bridges[sessionId] = bridge
        return manager
    }

    /// Makes `manager` the session's browser.
    func adopt(_ manager: BrowserTabManager, for sessionId: UUID) {
        managers[sessionId] = manager
    }

    /// Closes the session's pages and everything that served them.
    func close(_ sessionId: UUID) {
        managers[sessionId]?.closeAllTabs()
        forget(sessionId)
        #if DEBUG
        devToolsTargets.removeValue(forKey: sessionId)
        #endif
    }

    /// Drops the session's browser without closing its pages one by one.
    func forget(_ sessionId: UUID) {
        managers.removeValue(forKey: sessionId)
        bridges.removeValue(forKey: sessionId)
        contentServers.removeValue(forKey: sessionId)?.forEach { $0.stop() }
    }

    func stopContentServers() {
        for server in contentServers.values.joined() { server.stop() }
    }

    // MARK: - Tabs

    /// Opens a new tab in `manager`'s browser and makes it the active one
    /// (unless `select` is false: a Cmd-clicked link's background tab).
    /// Every new-tab entry point (Cmd+T in the browser, the tab bar's +) goes
    /// through here, so a tab always has a page view behind it.
    func addTab(to manager: BrowserTabManager, url: String, select: Bool) -> BrowserTabManager.Tab? {
        guard let bridge = bridge(for: manager) else { return nil }
        let tab = addPage(url: url, to: manager, bridge: bridge)
        if select { manager.switchTab(id: tab.id) }
        return tab
    }

    @discardableResult
    private func addPage(url: String, to manager: BrowserTabManager, bridge: BrowserSessionBridge) -> BrowserTabManager.Tab {
        let tab = manager.createTab(url: url)
        let view = CEFBrowserView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), url: url)
        view.delegate = bridge
        manager.registerBrowserView(view, for: tab.id)
        return tab
    }

    // MARK: - Lookups

    /// The bridge of a given browser, if it has one.
    func bridge(for manager: BrowserTabManager) -> BrowserSessionBridge? {
        bridges.values.first { $0.tabManager === manager }
    }

    /// The session a given browser belongs to.
    func sessionId(of manager: BrowserTabManager) -> UUID? {
        managers.first { $0.value === manager }?.key
    }
}
