import AppKit
import XCTest
@testable import Ghostty

/// Selecting the thread already on screen, as a click on its row or leaving
/// History does, keeps what is on screen.
@MainActor
final class FocusSameThreadSplitTests: XCTestCase {
    /// A surface must never outlive the `ghostty_app_t` it was created from.
    private static var apps: [Ghostty.App] = []

    func testASplitSurvivesSelectingItsOwnThreadAgain() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("FocusSameThread-\(UUID().uuidString)")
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
        let surface = Ghostty.SurfaceView(try XCTUnwrap(app.app), baseConfig: config)
        let controller = TerminalController(app, withSurfaceTree: SplitTree(view: surface))
        let window = try XCTUnwrap(controller.window)
        addTeardownBlock { @MainActor in
            window.orderOut(nil)
            window.windowController = nil
        }
        let container = try XCTUnwrap(window.contentView as? WorkspaceViewContainer)
        let coordinator = container.coordinatorForTesting
        coordinator.agentKindLookupStoreForTesting = WorkspaceStore(testingProjects: [], testingSessions: [])
        let thread = UUID(), other = UUID()
        coordinator.seedSessionTreeForTesting(id: thread, tree: controller.surfaceTree)
        coordinator.seedSessionTreeForTesting(id: other, tree: .init())
        coordinator.setActiveSessionIdForTesting(thread)
        let pane = try XCTUnwrap(controller.newSplit(at: surface, direction: .right, baseConfig: config))

        coordinator.focusSession(id: thread)

        XCTAssertTrue(controller.surfaceTree.contains { $0 === surface })
        XCTAssertTrue(controller.surfaceTree.contains { $0 === pane }, "the split made since it was shown stays")

        // Leaving for another thread files the layout under this one only.
        coordinator.focusSession(id: other)

        XCTAssertTrue(coordinator.sessionTrees[thread]?.contains { $0 === pane } ?? false)
        XCTAssertFalse(coordinator.sessionTrees[other]?.contains { $0 === pane } ?? true)
    }
}
