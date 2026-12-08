import AppKit
import GhosttiesCore
import XCTest
@testable import Ghostty

/// A dispatcher's thread (`gt thread`) opens as a background tab: a real
/// surface running its command, owned by the window, but the selection, the
/// shown tree and the first responder stay on the session the user was in.
@MainActor
final class ThreadBackgroundTabTests: XCTestCase {
    /// A surface must never outlive the `ghostty_app_t` it was created from.
    private static var apps: [Ghostty.App] = []

    private func makeApp() throws -> Ghostty.App {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ThreadBackgroundTabTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let configURL = dir.appendingPathComponent("config.ghostty")
        try "confirm-close-surface = false\n".write(to: configURL, atomically: true, encoding: .utf8)
        let app = Ghostty.App(configPath: configURL.path)
        Self.apps.append(app)
        try XCTSkipIf(app.app == nil, "libghostty app failed to load")
        return app
    }

    /// The views a tree shows, by identity.
    private func ids(_ tree: SplitTree<Ghostty.SurfaceView>) -> [ObjectIdentifier] {
        tree.map { ObjectIdentifier($0) }
    }

    func testABackgroundTabLeavesTheSelectionShownTreeAndFocusAlone() async throws {
        let app = try makeApp()
        // A real window the coordinator shows sessions in, never on screen.
        var placeholderConfig = Ghostty.SurfaceConfiguration()
        placeholderConfig.command = "/bin/cat"
        placeholderConfig.workingDirectory = NSTemporaryDirectory()
        let placeholder = Ghostty.SurfaceView(try XCTUnwrap(app.app), baseConfig: placeholderConfig)
        let controller = TerminalController(app, withSurfaceTree: SplitTree(view: placeholder))
        let window = try XCTUnwrap(controller.window)
        addTeardownBlock { @MainActor in
            window.orderOut(nil)
            window.windowController = nil
        }
        let coordinator = SessionCoordinator(ghostty: app)
        coordinator.containerView = window.contentView

        let project = Project(name: "switchboard", rootPath: NSTemporaryDirectory())
        let dispatcher = AgentSession(name: "dispatch", templateId: AgentTemplate.claudeCode.id, projectId: project.id)
        let thread = AgentSession(name: "thread", templateId: AgentTemplate.claudeCode.id, projectId: project.id,
                                  parentSessionId: dispatcher.id)
        addTeardownBlock {
            SessionCoordinator.removeLauncherScript(for: dispatcher.id)
            SessionCoordinator.removeLauncherScript(for: thread.id)
        }

        let shown = await coordinator.createSession(
            session: dispatcher, template: .claudeCode, project: project, commandOverride: "/bin/cat"
        )
        XCTAssertTrue(shown)
        XCTAssertEqual(coordinator.activeSessionId, dispatcher.id)
        let dispatcherViews = ids(controller.surfaceTree)
        XCTAssertFalse(dispatcherViews.contains(ObjectIdentifier(placeholder)), "the dispatcher was never shown; the check below would be vacuous")
        let focused = controller.focusedSurface.map(ObjectIdentifier.init)
        let firstResponder = window.firstResponder.map(ObjectIdentifier.init)
        let lastActive = coordinator.lastActiveSessionPerProject

        let opened = await coordinator.createSession(
            session: thread, template: .claudeCode, project: project, commandOverride: "/bin/cat", takesFocus: false
        )
        XCTAssertTrue(opened)
        // The thread is a real tab the window owns, so selecting its row shows it.
        XCTAssertTrue(coordinator.ownsTerminalSession(thread.id))
        // Nothing the user sees or types into moved.
        XCTAssertEqual(coordinator.activeSessionId, dispatcher.id)
        XCTAssertEqual(ids(controller.surfaceTree), dispatcherViews)
        XCTAssertEqual(controller.focusedSurface.map(ObjectIdentifier.init), focused)
        XCTAssertEqual(window.firstResponder.map(ObjectIdentifier.init), firstResponder)
        XCTAssertEqual(coordinator.lastActiveSessionPerProject, lastActive)

        // Selecting the thread's row shows it, like any tab.
        coordinator.focusSession(id: thread.id)
        XCTAssertEqual(coordinator.activeSessionId, thread.id)
        XCTAssertNotEqual(ids(controller.surfaceTree), dispatcherViews)
    }
}
