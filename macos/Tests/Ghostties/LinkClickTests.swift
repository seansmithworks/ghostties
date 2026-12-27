import AppKit
import XCTest
@testable import Ghostty

/// Cmd-click and plain click on a file the browser can't show, in a real
/// terminal whose program records what it is sent. Nothing is really opened:
/// every open, the app's or the engine's, is counted here instead.
@MainActor
final class LinkClickTests: XCTestCase {
    /// A surface must never outlive the `ghostty_app_t` it was created from.
    private static var apps: [Ghostty.App] = []
    private var opened: [URL] = []

    override func setUp() async throws {
        opened = []
        let method = try XCTUnwrap(class_getInstanceMethod(NSWorkspace.self, NSSelectorFromString("openURL:")))
        let block: @convention(block) (AnyObject, NSURL) -> Bool = { [weak self] _, url in
            MainActor.assumeIsolated { self?.opened.append(url as URL) }
            return true
        }
        let original = method_setImplementation(method, imp_implementationWithBlock(block))
        addTeardownBlock { method_setImplementation(method, original) }
    }

    @MainActor
    private struct Thread {
        let root: URL
        let view: Ghostty.SurfaceView
        let window: NSWindow

        var input: String { (try? String(contentsOf: root.appendingPathComponent("input"), encoding: .utf8)) ?? "" }

        /// A click on the first row, where the file's path is printed.
        func click(_ modifiers: NSEvent.ModifierFlags) throws {
            let point = CGPoint(x: 30, y: view.frame.height - 10)
            for (type, send) in [
                (NSEvent.EventType.mouseMoved, view.mouseMoved),
                (.leftMouseDown, view.mouseDown),
                (.leftMouseUp, view.mouseUp),
            ] {
                send(try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: modifiers,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
            }
        }
    }

    private func waitUntil(_ timeout: TimeInterval, _ done: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !done(), Date() < deadline { try? await _Concurrency.Task.sleep(nanoseconds: 50_000_000) }
        return done()
    }

    /// A thread whose program prints `./a.zip` and records its input, with
    /// mouse reporting on (as Claude Code has it) or off.
    private func makeThread(mouseReporting: Bool) async throws -> Thread {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LinkClickTests-\(UUID().uuidString)").standardizedFileURL
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        func write(_ text: String, _ name: String) throws -> String {
            let file = root.appendingPathComponent(name)
            try text.write(to: file, atomically: true, encoding: .utf8)
            return file.path
        }
        try Data([0x50, 0x4b, 0x03, 0x04, 0x00]).write(to: root.appendingPathComponent("a.zip"))
        let modes = mouseReporting ? "\\033[?1000h\\033[?1006h" : ""
        // OSC 7 gives the terminal the folder a relative path is under.
        let script = try write("""
            stty raw -echo
            printf '\\033]7;file://localhost\(root.path)\\007\(modes)./a.zip ready'
            cat > '\(root.path)/input'

            """, "record.sh")
        let app = Ghostty.App(configPath: try write("confirm-close-surface = false\n", "config.ghostty"))
        Self.apps.append(app)
        var config = Ghostty.SurfaceConfiguration()
        config.command = "/bin/sh \(script)"
        config.workingDirectory = root.path
        config.environmentVariables["GHOSTTIES_SESSION_ID"] = UUID().uuidString
        let view = Ghostty.SurfaceView(try XCTUnwrap(app.app), baseConfig: config)
        view.canOpenLinks = { _ in true }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.sizeDidChange(CGSize(width: 800, height: 600))
        window.orderFront(nil)
        window.makeFirstResponder(view)
        addTeardownBlock { @MainActor in window.close() }
        let ready = await waitUntil(10) { view.cachedVisibleContents.get().contains("ready") && view.pwd != nil }
        XCTAssertTrue(ready, "setup: the program never started")
        return Thread(root: root, view: view, window: window)
    }

    /// Anything on its way to the program or the opener.
    private func settle() async {
        try? await _Concurrency.Task.sleep(nanoseconds: 700_000_000)
    }

    func testCmdClickOpensOnceAndTheProgramSeesNothing() async throws {
        for mouseReporting in [true, false] {
            opened = []
            let thread = try await makeThread(mouseReporting: mouseReporting)
            try thread.click(.command)
            await settle()
            XCTAssertEqual(opened.map(\.lastPathComponent), ["a.zip"], "mouse reporting \(mouseReporting)")
            XCTAssertEqual(thread.input, "", "mouse reporting \(mouseReporting)")
        }
    }

    func testPlainClickStillGoesToTheProgram() async throws {
        let thread = try await makeThread(mouseReporting: true)
        try thread.click([])
        let sent = await waitUntil(3) { thread.input.contains("\u{1b}[<0;") && thread.input.hasSuffix("m") }
        XCTAssertTrue(sent, "press and release reach the program: \(thread.input.debugDescription)")
        XCTAssertEqual(opened, [])
    }
}
