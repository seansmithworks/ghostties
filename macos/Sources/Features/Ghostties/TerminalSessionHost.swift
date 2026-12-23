import AppKit
import Combine
import GhosttyKit

/// What the terminal host needs from the sessions it shows, and tells them.
@MainActor
protocol TerminalSessionHostOwner: AnyObject {
    /// Any view in the workspace window, which is how the host finds the
    /// window's terminal controller.
    var containerView: NSView? { get }

    /// The selected session. Its live tree is the controller's, not the
    /// host's stored one.
    var activeSessionId: UUID? { get }

    /// A shell in the session's terminal is at its prompt.
    func terminalPromptDidBecomeReady(sessionId: UUID)

    /// The session's last surface is gone.
    func terminalSurfacesEnded(sessionId: UUID, status: SessionStatus)
}

/// How to start the process a session's terminal runs.
struct TerminalLaunch {
    /// Nil runs the user's default shell.
    var command: String?
    var workingDirectory: String
    var environment: [String: String]
}

/// What a session's view reports about the agent's work, with no terminal
/// type in it: `SessionCoordinator` turns these into activity, the row's
/// name and its project.
struct SessionSignals {
    let output: AnyPublisher<Void, Never>
    let title: AnyPublisher<String, Never>
    let workingDirectory: AnyPublisher<String?, Never>
    let currentTitle: () -> String?
    /// True once the user has named the view themselves ("Set Title").
    let isTitleManual: () -> Bool
}

/// The terminal view of a session: the only thing in the sidebar's session
/// model that knows about Ghostty surfaces.
///
/// A session is the agent's work (`SessionCoordinator`, `SessionActivity`).
/// This owns the surfaces it may be seen through: it opens them, keeps the
/// background ones alive, puts one session's splits on screen at a time, and
/// reports what happens in them back to its owner.
///
/// Trees are kept alive here even when not displayed — this preserves both
/// the surfaces and any user-created splits.
@MainActor
final class TerminalSessionHost {
    typealias Tree = SplitTree<Ghostty.SurfaceView>

    private let ghostty: Ghostty.App?

    weak var owner: (any TerminalSessionHostOwner)?

    /// Session → its full split tree. The active session's tree may be stale
    /// (the controller owns the live version); call `snapshotActiveTree()` to
    /// sync before reading.
    private(set) var trees: [UUID: Tree] = [:]

    /// Exit codes received from `GHOSTTY_ACTION_COMMAND_FINISHED` before the surface closes.
    /// Keyed by surface ID (not session ID) since the notification targets a surface.
    private var pendingExitCodes: [UUID: Int16] = [:]

    init(ghostty: Ghostty.App?) {
        self.ghostty = ghostty
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    /// Discovers the terminal controller through the view hierarchy.
    private var controller: BaseTerminalController? {
        owner?.containerView?.window?.windowController as? BaseTerminalController
    }

    // MARK: - Opening and closing

    /// Whether Ghostty is up and a terminal can be opened.
    var canOpen: Bool { ghostty?.app != nil }

    /// Starts `launch` in a new surface and makes it `sessionId`'s terminal,
    /// without putting it on screen. `replacingActive` is for a terminal that
    /// is about to take the canvas: the outgoing session's splits are saved
    /// first. Nil when Ghostty is not up.
    func open(_ launch: TerminalLaunch, for sessionId: UUID, replacingActive: Bool) -> SessionSignals? {
        guard let app = ghostty?.app else { return nil }

        var config = Ghostty.SurfaceConfiguration()
        config.workingDirectory = launch.workingDirectory
        config.command = launch.command
        config.environmentVariables = launch.environment

        let surface = Ghostty.SurfaceView(app, baseConfig: config)

        // Before the insert below: relaunching the active session would
        // otherwise save its old tree over the new one.
        if replacingActive { snapshotActiveTree() }
        trees[sessionId] = SplitTree(view: surface)
        return Self.signals(from: surface)
    }

    /// Forgets the session's terminal and hands back its tree, so the caller
    /// can finish its own bookkeeping before `closeSurfaces(in:)` ends the
    /// processes. Nil when the session has no terminal.
    @discardableResult
    func remove(_ sessionId: UUID) -> Tree? {
        trees.removeValue(forKey: sessionId)
    }

    /// Tells Ghostty to close each surface in the tree (kills processes).
    func closeSurfaces(in tree: Tree) {
        guard let controller else { return }
        for surface in tree {
            controller.closeSurface(surface, withConfirmation: false)
        }
    }

    /// The surface publishers a session listens to. The closures hold the
    /// surface weakly, so listening never keeps one alive.
    ///
    /// `isTitleManual` reads `isManuallyTitled` when asked — true once the
    /// user has used the "Set Title" dialog on this surface (see
    /// `SurfaceView_AppKit.promptTitle()`), and sticky thereafter (the
    /// terminal is blocked from overwriting `title` once that happens).
    private static func signals(from surface: Ghostty.SurfaceView) -> SessionSignals {
        SessionSignals(
            output: surface.lastOutputSubject.eraseToAnyPublisher(),
            title: surface.$title.eraseToAnyPublisher(),
            workingDirectory: surface.$pwd.eraseToAnyPublisher(),
            currentTitle: { [weak surface] in surface?.title },
            isTitleManual: { [weak surface] in surface?.isManuallyTitled ?? false }
        )
    }

    // MARK: - On screen

    /// Snapshot the active session's current tree from the controller.
    ///
    /// The controller owns the live tree (including any splits the user created
    /// via Ghostty shortcuts). We must capture it before every switch so that
    /// returning to this session restores the user's split layout.
    func snapshotActiveTree() {
        guard let currentId = owner?.activeSessionId,
              let controller,
              trees[currentId] != nil else { return }
        trees[currentId] = controller.surfaceTree
    }

    /// Replace the terminal area with a session's full split tree, focusing
    /// its first surface unless something covers it (`takingKeys: false`).
    ///
    /// Uses `replaceSurfaceTree` (the canonical safe setter) instead of direct
    /// `surfaceTree` assignment to avoid bypassing undo registration.
    /// We pass `undoAction: nil` because session switching is a sidebar navigation
    /// action, not an undoable edit.
    func show(_ tree: Tree, takingKeys: Bool = true) {
        guard let controller else { return }
        let oldFocused = controller.focusedSurface

        controller.replaceSurfaceTree(
            tree,
            moveFocusTo: takingKeys ? tree.first : nil,
            moveFocusFrom: oldFocused
        )
        // Without the keys, still the terminal they go to when the browser
        // over it leaves: not the last session's.
        if !takingKeys { controller.focusedSurfaceDidChange(to: tree.first) }
    }

    /// Shows a session's stored tree. Nothing when it has no terminal.
    func show(sessionId: UUID) {
        guard let tree = trees[sessionId] else { return }
        show(tree)
    }

    /// The session's current tree. `trees` is stale for the ACTIVE session
    /// (the controller owns its live tree and splits made there are copied
    /// back only on a switch), so the active one reads the controller. Every
    /// approvals read goes through here: one source.
    private func liveTree(for sessionId: UUID) -> Tree? {
        guard let stored = trees[sessionId] else { return nil }
        guard sessionId == owner?.activeSessionId else { return stored }
#if DEBUG
        if let liveActiveTreeForTesting { return liveActiveTreeForTesting }
#endif
        return controller?.surfaceTree ?? stored
    }

    // MARK: - Approvals

    /// The surface an inline Approve/Deny names as its target: the session's
    /// only pane. Nil when the session is split (nothing maps Claude's state
    /// to a pane, so the answer would be a guess) or has no surface; the row
    /// then offers "Answer in terminal" instead.
    func approvalSurfaceId(for sessionId: UUID) -> UUID? {
        guard let tree = liveTree(for: sessionId) else { return nil }
        return ApprovalSurfaceResolver.surface(among: tree.map(\.id))
    }

    /// Whether the session has more than one pane, so an inline answer has no
    /// single surface to go to.
    func isSplit(_ sessionId: UUID) -> Bool {
        paneCount(of: sessionId) > 1
    }

    /// Sends an Approve/Deny answer to the one surface with this id. The
    /// responder has already proven it is the answering session's own pane.
    /// Returns whether the keys reached a live surface.
    func sendApproval(_ decision: ApprovalDecision, toSurface surfaceId: UUID) -> Bool {
        let view = trees.keys.lazy.compactMap { self.liveTree(for: $0)?.first(where: { $0.id == surfaceId }) }.first
        return ApprovalKeys.deliver(decision, to: view?.surfaceModel)
    }

    // MARK: - Notes

    func paneCount(of sessionId: UUID) -> Int {
        liveTree(for: sessionId)?.map(\.id).count ?? 0
    }

    /// The session's panes with a Claude at its prompt in the foreground, by
    /// their processes and not by what was last reported.
    private func agentPanes(of sessionId: UUID) -> [Ghostty.SurfaceView] {
        liveTree(for: sessionId)?.filter { pane in
            pane.surfaceModel?.foregroundPID
                .flatMap(SmartPaste.claudeInForeground(ofGroup:))
                .map(SmartPaste.readsKeys(pid:)) ?? false
        } ?? []
    }

    func agentPaneCount(of sessionId: UUID) -> Int { agentPanes(of: sessionId).count }

    /// Types `text` at the prompt of the session's one agent as a paste, then
    /// Return if `submit`. `done` gets whether Return was pressed:
    /// `mayReturn` is asked just before, since Return would answer yes to a
    /// question that came up in between. False when there is no such agent.
    func type(
        _ text: String, atAgentOf sessionId: UUID, submit: Bool,
        mayReturn: @escaping () -> Bool, done: @escaping (Bool) -> Void
    ) -> Bool {
        let panes = agentPanes(of: sessionId)
        guard panes.count == 1, let surface = panes[0].surfaceModel else { return false }
        surface.sendText(text)
        guard submit else {
            done(false)
            return true
        }
        // A Return that arrives with a paste is taken as part of it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            guard mayReturn() else { return done(false) }
            surface.sendKeyEvent(.init(key: .enter, action: .press))
            surface.sendKeyEvent(.init(key: .enter, action: .release))
            done(true)
        }
        return true
    }

    // MARK: - What happens in the surfaces

    /// Starts reporting surface closes, exit codes and prompts to the owner.
    func startObserving() {
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(surfaceDidClose(_:)),
                           name: Ghostty.Notification.ghosttyCloseSurface, object: nil)
        center.addObserver(self, selector: #selector(commandDidFinish(_:)),
                           name: Ghostty.Notification.ghosttyCommandFinished, object: nil)
        center.addObserver(self, selector: #selector(promptDidBecomeReady(_:)),
                           name: Ghostty.Notification.ghosttyPromptReady, object: nil)
    }

    @objc private func surfaceDidClose(_ notification: Notification) {
        // Defer processing by one run-loop tick. BaseTerminalController also observes
        // ghosttyCloseSurface and updates the live surfaceTree synchronously, but
        // NotificationCenter delivery order depends on registration order and is not
        // guaranteed. By dispatching async we ensure the controller has already
        // removed the closed surface before we snapshot its tree.
        DispatchQueue.main.async { [weak self] in
            self?.handleSurfaceClose(notification)
        }
    }

    private func handleSurfaceClose(_ notification: Notification) {
        guard let closedSurface = notification.object as? Ghostty.SurfaceView else { return }

        // Find which session owns this surface by scanning all stored trees.
        guard let sessionId = sessionId(for: closedSurface) else { return }

        let processAlive = notification.userInfo?["process_alive"] as? Bool ?? false

        // Resolve the exit status using cached exit codes from COMMAND_FINISHED.
        let exitStatus: SessionStatus = {
            if processAlive { return .killed }
            let exitCode = pendingExitCodes.removeValue(forKey: closedSurface.id)
            switch exitCode {
            case .none:        return .exited      // No shell integration — fallback
            case .some(-1):    return .exited      // Shell integration present but no exit code reported
            case .some(0):     return .completed
            case .some(let c): return .error(exitCode: c)
            }
        }()

        // For the active session, read the live tree from the controller (which
        // BaseTerminalController has already updated to remove the closed surface).
        // For background sessions, remove the surface from our stored tree.
        if sessionId == owner?.activeSessionId {
            if let controller {
                let liveTree = controller.surfaceTree
                if liveTree.isEmpty {
                    owner?.terminalSurfacesEnded(sessionId: sessionId, status: exitStatus)
                } else {
                    trees[sessionId] = liveTree
                }
            }
        } else {
            // Background session: remove the closed surface's node from our stored tree.
            if let tree = trees[sessionId],
               let node = tree.root?.node(view: closedSurface) {
                let updated = tree.removing(node)
                if updated.isEmpty {
                    owner?.terminalSurfacesEnded(sessionId: sessionId, status: exitStatus)
                } else {
                    trees[sessionId] = updated
                }
            }
        }
    }

    /// Caches the exit code from `GHOSTTY_ACTION_COMMAND_FINISHED`, consumed
    /// in `handleSurfaceClose`.
    @objc private func commandDidFinish(_ notification: Notification) {
        guard let surface = notification.object as? Ghostty.SurfaceView,
              let exitCode = notification.userInfo?["exit_code"] as? Int16,
              sessionId(for: surface) != nil else { return }
        pendingExitCodes[surface.id] = exitCode
    }

    /// `GHOSTTY_ACTION_PROMPT_READY`: the shell is at its prompt.
    @objc private func promptDidBecomeReady(_ notification: Notification) {
        guard let surface = notification.object as? Ghostty.SurfaceView,
              let sessionId = sessionId(for: surface) else { return }
        owner?.terminalPromptDidBecomeReady(sessionId: sessionId)
    }

    /// Find which session owns a given surface by searching all stored trees.
    private func sessionId(for surface: Ghostty.SurfaceView) -> UUID? {
        // Check the active session's live tree first (from the controller).
        let activeId = owner?.activeSessionId
        if let activeId, let controller,
           controller.surfaceTree.contains(where: { $0 === surface }) {
            return activeId
        }
        // Check stored trees for background sessions.
        for (id, tree) in trees where id != activeId {
            if tree.contains(where: { $0 === surface }) {
                return id
            }
        }
        return nil
    }

#if DEBUG
    /// Test-only: stands in for the window controller's live tree, which
    /// needs a window. nil in production.
    var liveActiveTreeForTesting: Tree?

    /// Test-only: a stored (possibly stale) tree for a session.
    func seedTreeForTesting(_ tree: Tree, for sessionId: UUID) {
        trees[sessionId] = tree
    }
#endif
}

// MARK: - Closing the window

/// The workspace window's own close confirmation, named here so
/// `SessionCoordinator` can ask without knowing the window is a terminal's.
@MainActor
protocol WorkspaceWindowClosing: AnyObject {
    var window: NSWindow? { get }
    func confirmClose(
        messageText: String,
        informativeText: String,
        confirmButtonTitle: String,
        completion: @escaping () -> Void
    )
}

extension BaseTerminalController: WorkspaceWindowClosing {}

// MARK: - The coordinator's end

extension SessionCoordinator: TerminalSessionHostOwner {
    convenience init(ghostty: Ghostty.App, notificationCenter: NotificationCenter = .default) {
        self.init(terminals: TerminalSessionHost(ghostty: ghostty), notificationCenter: notificationCenter)
    }
}

#if DEBUG
// MARK: - Test seams

/// The terminal half of `SessionCoordinator`'s test seams, here because they
/// speak in surfaces. None are used in production.
extension SessionCoordinator {
    var sessionTrees: [UUID: TerminalSessionHost.Tree] { terminals.trees }

    var liveActiveTreeForTesting: TerminalSessionHost.Tree? {
        get { terminals.liveActiveTreeForTesting }
        set { terminals.liveActiveTreeForTesting = newValue }
    }

    func seedSessionTreeForTesting(id: UUID, tree: TerminalSessionHost.Tree) {
        terminals.seedTreeForTesting(tree, for: id)
    }
}
#endif
