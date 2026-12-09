import Foundation
import GhosttiesCore

/// Connects `gt browser open` (the Debug gateway's route, or the Release
/// endpoint's) to the window that owns the asking terminal. The server side is
/// process-wide; each window has its own `SessionCoordinator`, registered here
/// (weakly) as it starts.
@MainActor
enum BrowserAgentControl {
    private struct Entry { weak var coordinator: SessionCoordinator? }
    private static var entries: [Entry] = []

    static func register(_ coordinator: SessionCoordinator) {
        entries.removeAll { $0.coordinator == nil }
        if !entries.contains(where: { $0.coordinator === coordinator }) {
            entries.append(Entry(coordinator: coordinator))
        }
        #if DEBUG
        BrowserAgentGateway.shared.openHandler = { sessionId, target in
            await BrowserAgentControl.open(sessionId: sessionId, target: target)
        }
        BrowserAgentGateway.shared.threadHandler = { request in
            await BrowserAgentControl.openThread(request)
        }
        // The main queue keeps the gateway's order (each call is the whole
        // set, so the last one must land last); a Task hop does not promise it.
        BrowserAgentGateway.shared.onDrivenTargetsChange = { targets in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { BrowserAgentControl.drivenTargetsChanged(targets) }
            }
        }
        #else
        BrowserOpenEndpoint.shared.handler = { sessionId, target in
            await BrowserAgentControl.open(sessionId: sessionId, target: target)
        }
        BrowserOpenEndpoint.shared.threadHandler = { request in
            await BrowserAgentControl.openThread(request)
        }
        #endif
    }

    #if DEBUG
    /// Every window hears it: a target id belongs to at most one of them.
    static func drivenTargetsChanged(_ targets: Set<String>) {
        for coordinator in entries.compactMap(\.coordinator) {
            coordinator.agentAttachmentsChanged(targets)
        }
    }
    #endif

    /// Whether a window owns the terminal `sessionId` and so can host its browser.
    static func canOpen(sessionId: UUID) -> Bool {
        coordinator(owning: sessionId) != nil
    }

    /// The window that owns the terminal `sessionId`.
    private static func coordinator(owning sessionId: UUID) -> SessionCoordinator? {
        entries.compactMap(\.coordinator).first { $0.ownsTerminalSession(sessionId) }
    }

    /// A Cmd-clicked link: the same open `gt browser open <url>` does, minus
    /// the HTTP reply. False when it did not open, so the caller can fall back.
    static func openLink(_ url: String, sessionId: UUID) -> Bool {
        guard let coordinator = coordinator(owning: sessionId) else { return false }
        if case .opened = coordinator.openAgentBrowserTarget(sessionId: sessionId, target: .url(url)) { return true }
        return false
    }

    /// `gt thread`: routes to the window whose terminal asked, which opens
    /// the thread's tab beside it (`SessionCoordinator.openThread`).
    static func openThread(_ request: ThreadControl.Request) async -> BrowserAgentHTTP.Response {
        guard let coordinator = coordinator(owning: request.callerSessionId) else {
            return .json(404, ["error": "no such terminal session"])
        }
        return await coordinator.openThread(request)
    }

    /// Routes to the coordinator that owns the terminal `sessionId`.
    static func open(sessionId: UUID, target: AgentBrowserTarget) async -> BrowserAgentHTTP.Response {
        guard let coordinator = coordinator(owning: sessionId) else {
            return .json(404, ["error": "no such terminal session"])
        }
        #if DEBUG
        return await coordinator.openAgentBrowser(sessionId: sessionId, target: target)
        #else
        return await coordinator.openBrowserBesideTerminal(sessionId: sessionId, target: target)
        #endif
    }
}
