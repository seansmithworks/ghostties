import AppKit
import GhosttyKit
import XCTest
@testable import Ghostty

/// Cmd-click and plain click on a file the browser can't show, in a real
/// terminal whose program records what it is sent. Nothing is really opened:
/// every open, the app's or the engine's, is counted here instead, and so is
/// every "blocked" alert. No window owns these threads, so the browser turns
/// every file down, as it does one in a folder too broad to serve.
@MainActor
final class LinkClickTests: XCTestCase {
    /// A surface must never outlive the `ghostty_app_t` it was created from.
    private static var apps: [Ghostty.App] = []
    private var opened: [URL] = []
    private var blocked = 0

    override func setUp() async throws {
        opened = []
        blocked = 0
        swizzle(NSAlert.self, "runModal", { [weak self] (_: AnyObject) -> Int in
            MainActor.assumeIsolated { self?.blocked += 1 }
            return NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        } as @convention(block) (AnyObject) -> Int)
        swizzle(NSAlert.self, "beginSheetModalForWindow:completionHandler:", { [weak self] (_: AnyObject, _: AnyObject, _: AnyObject?) in
            MainActor.assumeIsolated { self?.blocked += 1 }
        } as @convention(block) (AnyObject, AnyObject, AnyObject?) -> Void)
        let method = try XCTUnwrap(class_getInstanceMethod(NSWorkspace.self, NSSelectorFromString("openURL:")))
        let block: @convention(block) (AnyObject, NSURL) -> Bool = { [weak self] _, url in
            MainActor.assumeIsolated { self?.opened.append(url as URL) }
            return true
        }
        let original = method_setImplementation(method, imp_implementationWithBlock(block))
        addTeardownBlock { method_setImplementation(method, original) }
    }

    private func swizzle(_ type: AnyClass, _ selector: String, _ block: Any) {
        guard let method = class_getInstanceMethod(type, NSSelectorFromString(selector)) else {
            return XCTFail("no \(selector)")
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

        /// A click on the first row, where the link is printed, dragged
        /// `drag` points along it before release.
        func click(_ modifiers: NSEvent.ModifierFlags, count: Int = 1, drag: CGFloat = 0) throws {
            // Inside the text: Ghostties pads it 24 points on each side.
            let x: CGFloat = 40, y = view.frame.height - 34
            var steps: [(NSEvent.EventType, CGFloat, (NSEvent) -> Void)] = [
                (.mouseMoved, x, view.mouseMoved), (.leftMouseDown, x, view.mouseDown),
            ]
            if drag > 0 { steps.append((.leftMouseDragged, x + drag, view.mouseDragged)) }
            steps.append((.leftMouseUp, x + drag, view.mouseUp))
            for (type, x, send) in steps {
                send(try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: CGPoint(x: x, y: y), modifierFlags: modifiers,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: count, pressure: 1)))
            }
        }
    }

    private func waitUntil(_ timeout: TimeInterval, _ done: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !done(), Date() < deadline { try? await _Concurrency.Task.sleep(nanoseconds: 50_000_000) }
        return done()
    }

    /// A thread whose program prints `printed` (printf format) and records
    /// its input, with mouse reporting on (as Claude Code has it) or off.
    private func makeThread(_ printed: String = "./a.zip", mouseReporting: Bool = true) async throws -> Thread {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LinkClickTests-\(UUID().uuidString)").standardizedFileURL
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        func write(_ text: String, _ name: String) throws -> String {
            let file = root.appendingPathComponent(name)
            try text.write(to: file, atomically: true, encoding: .utf8)
            return file.path
        }
        for name in ["a.zip", "run.command", "shot.png", "run.py"] {
            try Data([0x50, 0x4b, 0x03, 0x04, 0x00]).write(to: root.appendingPathComponent(name))
        }
        let modes = mouseReporting ? "\\033[?1000h\\033[?1006h" : ""
        // Clearing first puts the link on the first row, not under login's
        // "Last login" line. OSC 7 gives the terminal the folder a relative
        // path is under.
        let script = try write("""
            stty raw -echo
            printf '\\033[2J\\033[H\\033]7;file://localhost\(root.path)\\007\(modes)\(printed) ready'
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
        let ready = await waitUntil(10) {
            view.cachedVisibleContents.get().prefix { $0 != "\n" }.hasSuffix(" ready") && view.pwd != nil
        }
        XCTAssertTrue(ready, "setup: the link never showed on the first row")
        return Thread(root: root, view: view, window: window)
    }

    /// Anything on its way to the program or the opener.
    private func settle() async {
        try? await _Concurrency.Task.sleep(nanoseconds: 700_000_000)
    }

    private func assertProgramGotTheClick(_ thread: Thread, line: UInt = #line) async {
        let sent = await waitUntil(3) { thread.input.contains("\u{1b}[<") && thread.input.hasSuffix("m") }
        XCTAssertTrue(sent, "press and release reach the program: \(thread.input.debugDescription)", line: line)
    }

    /// `opens` and `refusals` after one Cmd-click, which the program never sees.
    private func assertCmdClick(
        _ printed: String, mouseReporting: Bool = true, opens: [String], refusals: Int = 0, line: UInt = #line
    ) async throws {
        opened = []
        blocked = 0
        let thread = try await makeThread(printed, mouseReporting: mouseReporting)
        try thread.click(.command)
        await settle()
        XCTAssertEqual(opened.map(\.lastPathComponent), opens, printed, line: line)
        XCTAssertEqual(blocked, refusals, printed, line: line)
        XCTAssertEqual(thread.input, "", printed, line: line)
    }

    func testCmdClickOpensOnceAndTheProgramSeesNothing() async throws {
        try await assertCmdClick("./a.zip", opens: ["a.zip"])
        try await assertCmdClick("./a.zip", mouseReporting: false, opens: ["a.zip"])
    }

    func testTheSameLinkOpensAgain() async throws {
        let thread = try await makeThread()
        try thread.click(.command)
        await settle()
        try thread.click(.command)
        await settle()
        XCTAssertEqual(opened.map(\.lastPathComponent), ["a.zip", "a.zip"])
        XCTAssertEqual(thread.input, "")
    }

    /// The second click of a Cmd-double-click is the program's.
    func testCmdDoubleClickOpensOnce() async throws {
        let thread = try await makeThread()
        try thread.click(.command)
        try thread.click(.command, count: 2)
        await settle()
        XCTAssertEqual(opened.map(\.lastPathComponent), ["a.zip"])
        XCTAssertEqual(
            thread.input.components(separatedBy: "\u{1b}[<").count - 1, 2,
            "one press and release: \(thread.input.debugDescription)")
    }

    func testAFileTheBrowserTurnsDownOpensAsInAPlainShell() async throws {
        try await assertCmdClick("./shot.png", opens: ["shot.png"])
        try await assertCmdClick("./run.py", opens: [], refusals: 1)
    }

    func testWithTextSelectedTheClickIsTheProgramsAndClearsIt() async throws {
        let thread = try await makeThread()
        let surface = try XCTUnwrap(thread.view.surface)
        let action = "select_all"
        XCTAssertTrue(ghostty_surface_binding_action(surface, action, UInt(action.utf8.count)))
        XCTAssertTrue(ghostty_surface_has_selection(surface), "setup: text is selected")
        try thread.click(.command)
        await assertProgramGotTheClick(thread)
        XCTAssertEqual(opened, [])
        XCTAssertFalse(ghostty_surface_has_selection(surface))
    }

    func testWhatCouldRunCodeIsRefused() async throws {
        try await assertCmdClick("./run.command", opens: [], refusals: 1)
    }

    func testAnOSC8LinkIsTreatedAsInAPlainShell() async throws {
        let label = { (target: String) in "\\033]8;;\(target)\\033\\\\report\\033]8;;\\033\\\\" }
        for mouseReporting in [true, false] {
            try await assertCmdClick(label("./a.zip"), mouseReporting: mouseReporting, opens: [], refusals: 1)
        }
    }

    func testABareNameIsTheProgramsClick() async throws {
        let thread = try await makeThread("a.zip")
        try thread.click(.command)
        await assertProgramGotTheClick(thread)
        XCTAssertEqual(opened, [])
    }

    func testAProgramThatClaimsShiftClicksKeepsTheClick() async throws {
        let thread = try await makeThread("\\033[>1s./a.zip")
        try thread.click(.command)
        await assertProgramGotTheClick(thread)
        XCTAssertEqual(opened, [])
    }

    func testPlainClickAndDragStillGoToTheProgram() async throws {
        for (modifiers, drag): (NSEvent.ModifierFlags, CGFloat) in [([], 0), (.command, 60)] {
            let thread = try await makeThread()
            try thread.click(modifiers, drag: drag)
            await assertProgramGotTheClick(thread)
            XCTAssertEqual(opened, [])
        }
    }
}
