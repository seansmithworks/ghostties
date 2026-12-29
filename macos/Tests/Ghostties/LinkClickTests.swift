import AppKit
import GhosttyKit
import GhosttiesCore
import XCTest
@testable import Ghostty

/// Cmd-click and plain click on a link, in a real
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

        func mouse(
            _ type: NSEvent.EventType, x: CGFloat, _ send: (NSEvent) -> Void, _ modifiers: NSEvent.ModifierFlags = []
        ) throws {
            send(try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: CGPoint(x: x, y: view.frame.height - 34), modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        }

        /// The mouse to the first row, onto the printed text unless `x` says.
        func move(_ modifiers: NSEvent.ModifierFlags = [], x: CGFloat = 40) throws {
            try mouse(.mouseMoved, x: x, view.mouseMoved, modifiers)
        }

        /// Command (or, with `keyCode` 0x38, Shift) pressed or released.
        func flags(_ modifiers: NSEvent.ModifierFlags, keyCode: UInt16 = 0x37) throws {
            view.flagsChanged(with: try XCTUnwrap(NSEvent.keyEvent(
                with: .flagsChanged, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode)))
        }

        /// Has the running program print `text`.
        func output(_ text: String) throws {
            try text.write(to: root.appendingPathComponent("print"), atomically: true, encoding: .utf8)
        }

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
    private func makeThread(_ printed: String = "./a.zip", mouseReporting: Bool = true, inThread: Bool = true) async throws -> Thread {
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
        _ = try write("hello\n", "note.txt")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("sub"), withIntermediateDirectories: true)
        let modes = mouseReporting ? "\\033[?1000h\\033[?1006h" : ""
        // Clearing first puts the link on the first row, not under login's
        // "Last login" line. OSC 7 gives the terminal the folder a relative
        // path is under.
        let script = try write("""
            stty raw -echo
            printf '\\033[2J\\033[H\\033]7;file://localhost\(root.path)\\007\(modes)\(printed) ready'
            cd '\(root.path)'
            while [ -d "$PWD" ]; do [ -f print ] && cat print && rm print; sleep 0.05; done &
            cat > '\(root.path)/input'

            """, "record.sh")
        let app = Ghostty.App(configPath: try write("confirm-close-surface = false\n", "config.ghostty"))
        Self.apps.append(app)
        var config = Ghostty.SurfaceConfiguration()
        config.command = "/bin/sh \(script)"
        config.workingDirectory = root.path
        if inThread { config.environmentVariables["GHOSTTIES_SESSION_ID"] = UUID().uuidString }
        let view = WatchedView(try XCTUnwrap(app.app), baseConfig: config)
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

    // MARK: - The pointer

    /// Key whenever the test says, wherever it is and whatever has the Mac.
    private final class KeyWindow: NSWindow {
        var key = true {
            didSet {
                NotificationCenter.default.post(
                    name: key ? NSWindow.didBecomeKeyNotification : NSWindow.didResignKeyNotification, object: self)
            }
        }
        var mouse = NSPoint(x: -1, y: -1)
        override var isKeyWindow: Bool { key }
        override var mouseLocationOutsideOfEventStream: NSPoint { mouse }
    }

    /// Counts who asks for its window, as every look for a link does first.
    private final class WatchedView: Ghostty.SurfaceView {
        var windowReads = 0
        override var window: NSWindow? {
            windowReads += 1
            return super.window
        }
    }

    /// A thread as the app shows it: in the scroll view that sets the pointer,
    /// in the key window, focused, with the mouse on the printed text.
    private func makeHoverThread(
        _ printed: String = "./note.txt", mouseReporting: Bool = true, inThread: Bool = true,
        modifiers: NSEvent.ModifierFlags = [], moved: Bool = true
    ) async throws -> Thread {
        let made = try await makeThread(printed, mouseReporting: mouseReporting, inThread: inThread)
        let window = KeyWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = SurfaceScrollView(contentSize: CGSize(width: 800, height: 600), surfaceView: made.view)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        window.orderFront(nil)
        window.makeFirstResponder(made.view)
        addTeardownBlock { @MainActor in window.close() }
        let thread = Thread(root: made.root, view: made.view, window: window)
        if moved { try thread.move(modifiers) }
        return thread
    }

    private func pointer(_ thread: Thread) -> NSCursor? {
        thread.window.contentView?.subviews.compactMap { $0 as? NSScrollView }.first?.documentCursor
    }

    /// The pointer becomes `cursor` and stays it.
    private func assertPointer(
        _ cursor: NSCursor, _ thread: Thread, _ message: String = "", line: UInt = #line
    ) async {
        _ = await waitUntil(3) { pointer(thread) == cursor }
        await settle()
        XCTAssertEqual(pointer(thread), cursor, message, line: line)
    }

    func testTheHandShowsOverWhatACommandClickOpens() async throws {
        for mouseReporting in [true, false] {
            // The I-beam is the shape Claude Code leaves over its text.
            let thread = try await makeHoverThread(
                "\\033]22;text\\007./note.txt", mouseReporting: mouseReporting, modifiers: .command)
            await assertPointer(.pointingHand, thread, "reporting \(mouseReporting)")
            XCTAssertNotEqual(
                mouseReporting ? thread.view.pointerStyle : .default, .link, "our hand is not the engine's")
        }
    }

    func testPlainHoverShowsNoHandAndLooksAtNoFile() async throws {
        for mouseReporting in [true, false] {
            let thread = try await makeHoverThread("./note.txt", mouseReporting: mouseReporting)
            await assertPointer(mouseReporting ? .arrow : .iBeam, thread, "reporting \(mouseReporting)")
            XCTAssertNil(thread.view.linkQuery([]), "nothing to look up without Command")
        }
    }

    func testTheHandFollowsCommandUnderAStillMouse() async throws {
        for mouseReporting in [true, false] {
            for printed in ["./a.zip", "./note.txt"] {
                let thread = try await makeHoverThread(printed, mouseReporting: mouseReporting)
                let idle: NSCursor = mouseReporting ? .arrow : .iBeam
                await assertPointer(idle, thread, "a plain click is the terminal's")
                try thread.flags(.command)
                await assertPointer(.pointingHand, thread, "Command down, reporting \(mouseReporting)")
                try thread.flags([])
                await assertPointer(idle, thread, "Command up, reporting \(mouseReporting)")
            }
        }
    }

    func testTheHandFollowsOutputUnderAStillMouse() async throws {
        let thread = try await makeHoverThread(modifiers: .command)
        await assertPointer(.pointingHand, thread)
        try thread.output("\u{1b}[2J\u{1b}[Hnothing here")
        await assertPointer(.arrow, thread, "the link scrolled away")
        try thread.output("\u{1b}[2J\u{1b}[H./note.txt")
        await assertPointer(.pointingHand, thread, "a link came")
        // The program's own shape waits under the hand and comes back.
        try thread.output("\u{1b}]22;crosshair\u{1b}\\")
        await assertPointer(.pointingHand, thread)
        try thread.move(.command, x: 400)
        await assertPointer(.crosshair, thread, "off the link the program's shape shows")
    }

    func testTheHandGoesWhenAClickNoLongerOpens() async throws {
        let thread = try await makeHoverThread(modifiers: .command)
        let window = try XCTUnwrap(thread.window as? KeyWindow)
        await assertPointer(.pointingHand, thread)

        window.key = false
        await assertPointer(.arrow, thread, "another window is in front")
        window.key = true
        try thread.flags(.command)
        await assertPointer(.pointingHand, thread)

        window.makeFirstResponder(nil)
        await assertPointer(.arrow, thread, "the first click only brings the focus back")
        window.makeFirstResponder(thread.view)
        try thread.flags(.command)
        await assertPointer(.pointingHand, thread)

        for _ in 0..<12 {
            let wheel = try XCTUnwrap(CGEvent(
                scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0))
            thread.view.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel)))
            try? await _Concurrency.Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(pointer(thread), .arrow, "scrolling")
        await assertPointer(.pointingHand, thread, "scrolling stopped")

        thread.view.mouseExited(with: try XCTUnwrap(NSEvent.enterExitEvent(
            with: .mouseExited, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)))
        await assertPointer(.arrow, thread, "the mouse left")
    }

    /// The browser won't serve all of /Users, so Command's click there goes on
    /// to the engine.
    func testNoHandOverAFolderTheBrowserRefuses() async throws {
        // Spelled so that the engine finds a link in it too.
        let thread = try await makeHoverThread("/Users/../Users")
        await assertPointer(.arrow, thread, "a plain click opens nothing")
        try thread.flags(.command)
        await assertPointer(.pointingHand, thread, "Command opens it in Finder")
        try thread.click(.command)
        await settle()
        XCTAssertEqual(opened.map(\.path), ["/Users"])
    }

    func testTheHandFollowsFilesUnderAStillMouse() async throws {
        let thread = try await makeHoverThread("./later.txt", modifiers: .command)
        let file = thread.root.appendingPathComponent("later.txt")
        await assertPointer(.arrow, thread, "no such file yet")
        try "hello\n".write(to: file, atomically: true, encoding: .utf8)
        await assertPointer(.pointingHand, thread, "the file came")
        for _ in 0..<100 {
            try? await _Concurrency.Task.sleep(nanoseconds: 10_000_000)
            XCTAssertEqual(pointer(thread), .pointingHand, "looking again does not flicker")
        }
        try FileManager.default.removeItem(at: file)
        await assertPointer(.arrow, thread, "the file went")
    }

    func testTheHandComesToAMouseThatWasAlreadyThere() async throws {
        let thread = try await makeHoverThread(moved: false)
        await settle()
        XCTAssertNotEqual(pointer(thread), .pointingHand, "the mouse is elsewhere")
        let window = try XCTUnwrap(thread.window as? KeyWindow)
        let host = try XCTUnwrap(window.contentView)
        window.contentView = NSView()
        window.mouse = NSPoint(x: 40, y: thread.view.frame.height - 34)
        window.contentView = host
        window.makeFirstResponder(thread.view)
        let found = await waitUntil(3) { thread.view.mouseLocationInSurface != nil }
        XCTAssertTrue(found, "the mouse was found where it lay")
        try thread.flags(.command)
        await assertPointer(.pointingHand, thread)
        XCTAssertEqual(thread.input, "")
    }

    func testNothingLooksOffScreenOrInTheBackground() async throws {
        let thread = try await makeHoverThread(modifiers: .command)
        await assertPointer(.pointingHand, thread)
        let window = try XCTUnwrap(thread.window as? KeyWindow)
        let view = try XCTUnwrap(thread.view as? WatchedView)
        func reads() async -> Int {
            await settle()
            view.windowReads = 0
            try? await _Concurrency.Task.sleep(nanoseconds: 1_500_000_000)
            return view.windowReads
        }
        let onScreen = await reads()
        XCTAssertGreaterThan(onScreen, 3, "setup: looks are counted")
        window.key = false
        let background = await reads()
        XCTAssertEqual(background, 0, "in the background")
        window.key = true
        try thread.flags(.command)
        await assertPointer(.pointingHand, thread)
        window.contentView = NSView()
        let offScreen = await reads()
        XCTAssertEqual(offScreen, 0, "off screen")
    }

    func testADragDropsTheHand() async throws {
        let thread = try await makeHoverThread(modifiers: .command)
        await assertPointer(.pointingHand, thread)
        try thread.mouse(.leftMouseDown, x: 40, thread.view.mouseDown, .command)
        // No button is really down, so the hand may come back between moves.
        var dropped = false
        for x in 60..<70 {
            try thread.mouse(.leftMouseDragged, x: CGFloat(x), thread.view.mouseDragged, .command)
            try? await _Concurrency.Task.sleep(nanoseconds: 10_000_000)
            dropped = dropped || pointer(thread) == .arrow
        }
        XCTAssertTrue(dropped)
        try thread.mouse(.leftMouseUp, x: 60, thread.view.mouseUp, .command)
    }

    func testOutsideAThreadThePointerIsTheEngines() async throws {
        let thread = try await makeHoverThread(mouseReporting: false, inThread: false)
        await assertPointer(.iBeam, thread)
        try thread.move(x: 400)
        try thread.move(.command)
        await assertPointer(.pointingHand, thread, "the engine's own Command hand")
    }

    /// The hand asks the engine about Shift, so it must neither lie about a
    /// program that keeps Shift-clicks nor let that program see the asking.
    func testTheHandIsHonestAndUnseenByTheProgram() async throws {
        let claims = try await makeHoverThread("\\033[>1s./a.zip", modifiers: .command)
        await assertPointer(.arrow, claims, "the program keeps this click")

        let motion = try await makeHoverThread("\\033[?1003h./a.zip", modifiers: .command)
        await assertPointer(.pointingHand, motion)
        XCTAssertEqual(
            motion.input.components(separatedBy: "\u{1b}[<").count - 1, 1,
            "only the real move: \(motion.input.debugDescription)")

        let pixels = try await makeHoverThread("\\033[?1003h\\033[?1016h./a.zip", modifiers: .command)
        await assertPointer(.pointingHand, pixels)
        XCTAssertEqual(
            pixels.input.components(separatedBy: "\u{1b}[<").count - 1, 1,
            "only the real move: \(pixels.input.debugDescription)")

        let late = try await makeHoverThread("./a.zip")
        try late.output("\u{1b}[?1003h")
        await settle()
        try late.flags(.command)
        await assertPointer(.pointingHand, late)
        XCTAssertEqual(late.input, "", "tracking came on under a still mouse")
    }

    /// The same in the older report formats, X10, UTF-8 and urxvt, which send
    /// every release as button 3: hover, a thread switched in, and a click.
    func testOlderMouseFormatsHearNothingEither() async throws {
        for format in ["", "\\033[?1005h", "\\033[?1015h"] {
            let thread = try await makeHoverThread("\\033[?1006l\(format)./a.zip")
            let window = try XCTUnwrap(thread.window as? KeyWindow)
            await assertPointer(.arrow, thread, format)
            try thread.flags(.command)
            await assertPointer(.pointingHand, thread, format)
            XCTAssertEqual(thread.input, "", "hover \(format)")

            var heard = thread.input
            let host = try XCTUnwrap(window.contentView)
            window.contentView = NSView()
            window.mouse = NSPoint(x: 40, y: thread.view.frame.height - 34)
            window.contentView = host
            window.makeFirstResponder(thread.view)
            await settle()
            XCTAssertNotNil(thread.view.mouseLocationInSurface, "setup: the mouse was found")
            XCTAssertEqual(thread.input, heard, "thread switch \(format)")

            heard = thread.input
            opened = []
            try thread.click(.command)
            await settle()
            XCTAssertEqual(opened.map(\.lastPathComponent), ["a.zip"], format)
            XCTAssertEqual(thread.input, heard, "Command-click \(format)")

            // Real clicks are still heard, release and all.
            heard = thread.input
            try thread.click([])
            await settle()
            XCTAssertEqual(
                thread.input.dropFirst(heard.count).components(separatedBy: "\u{1b}[").count - 1, 2,
                "\(format): \(thread.input.debugDescription)")
        }
    }

    /// Our hand is up, and the engine, asked with Shift, says no: the click
    /// must reach the program as made, with no Shift added.
    func testOurHandDoesNotPassForTheEngines() async throws {
        let thread = try await makeHoverThread("\\033[>1s./note.txt", modifiers: .command)
        await assertPointer(.pointingHand, thread)
        try thread.click(.command)
        await assertProgramGotTheClick(thread)
        XCTAssertTrue(thread.input.hasPrefix("\u{1b}[<0;"), thread.input.debugDescription)
        XCTAssertEqual(opened, [])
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

    func testAPlainClickOnALinkIsTheTerminals() async throws {
        for printed in ["https://example.com/x", "./note.txt", "./sub/"] {
            let thread = try await makeThread(printed)
            try thread.move()
            try thread.mouse(.leftMouseDown, x: 40, thread.view.mouseDown)
            // The press arrives before any release, as over ordinary text.
            let pressed = await waitUntil(3) { thread.input.hasSuffix("M") }
            XCTAssertTrue(pressed, "\(printed): \(thread.input.debugDescription)")
            try thread.mouse(.leftMouseUp, x: 40, thread.view.mouseUp)
            await assertProgramGotTheClick(thread)

            // A plain shell: the press clears the selection.
            let shell = try await makeThread(printed, mouseReporting: false)
            let surface = try XCTUnwrap(shell.view.surface)
            let action = "select_all"
            XCTAssertTrue(ghostty_surface_binding_action(surface, action, UInt(action.utf8.count)))
            XCTAssertTrue(ghostty_surface_has_selection(surface), "setup: text is selected")
            try shell.move()
            try shell.mouse(.leftMouseDown, x: 40, shell.view.mouseDown)
            XCTAssertFalse(ghostty_surface_has_selection(surface), "\(printed): the press reached the terminal")
            try shell.mouse(.leftMouseUp, x: 40, shell.view.mouseUp)
        }
        await settle()
        XCTAssertEqual(opened, [])
    }

    /// Makes a coordinator own `thread`, as a window does.
    private func host(_ thread: Thread) throws -> (SessionCoordinator, WorkspaceStore) {
        let id = try XCTUnwrap(thread.view.ghosttiesSessionId)
        let project = Project(name: "p", rootPath: thread.root.path)
        let record = AgentSession(id: id, name: "Shell 1", templateId: AgentTemplate.shell.id, projectId: project.id)
        let store = WorkspaceStore(testingProjects: [project], testingSessions: [record])
        let coordinator = SessionCoordinator()
        coordinator.agentKindLookupStoreForTesting = store
        coordinator.seedEmptySessionTreeForTesting(id: id)
        coordinator.seedRunningSessionForTesting(id: id)
        coordinator.setActiveSessionIdForTesting(id)
        BrowserAgentControl.register(coordinator)
        return (coordinator, store)
    }

    func testCmdClickOpensInTheThreadsBrowserInFront() async throws {
        CEFBridgeManager.initializeIfNeeded()
        XCTAssertTrue(CEFBridgeManager.isInitialized, "CEF did not initialize (this must fail, not skip)")
        // A page view in a window would otherwise start Chromium.
        swizzle(try XCTUnwrap(NSClassFromString("CEFBrowserView")), "viewDidMoveToWindow",
                { _ in } as @convention(block) (AnyObject) -> Void)

        for printed in ["https://example.com/x", "./note.txt", "./sub/"] {
            for mouseReporting in [true, false] {
                let what = "\(printed), reporting \(mouseReporting)"
                let thread = try await makeThread(printed, mouseReporting: mouseReporting)
                let id = try XCTUnwrap(thread.view.ghosttiesSessionId)
                let (coordinator, _) = try host(thread)
                guard case .opened(let browser) = coordinator.openAgentBrowserTarget(sessionId: id, target: .url("about:blank"))
                else { return XCTFail("setup: no browser, \(what)") }
                let page = try XCTUnwrap(browser.manager.activeBrowserView)
                let window = NSWindow(
                    contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = page
                window.makeFirstResponder(nil)

                try thread.click(.command)
                await settle()

                XCTAssertEqual(browser.manager.tabCount, 1, "in the tab on show, \(what)")
                XCTAssertTrue(window.firstResponder === page, "the page takes the keys, \(what)")
                XCTAssertEqual(thread.input, "", "the program sees nothing, \(what)")
                XCTAssertEqual(opened, [], what)
                window.contentView = NSView()
                window.close()
                withExtendedLifetime(coordinator) {}
            }
        }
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

    // MARK: - Shift+Command-click

    private let web = "https://example.com/x"

    private func label(_ target: String) -> String { "\\033]8;;\(target)\\033\\\\report\\033]8;;\\033\\\\" }

    private func selectAll(_ thread: Thread) throws {
        let surface = try XCTUnwrap(thread.view.surface)
        let action = "select_all"
        XCTAssertTrue(ghostty_surface_binding_action(surface, action, UInt(action.utf8.count)))
        XCTAssertTrue(ghostty_surface_has_selection(surface), "setup: text is selected")
    }

    func testShiftCmdClickOnAWebLinkOpensTheDefaultBrowserOnce() async throws {
        for printed in [web, label(web)] {
            for mouseReporting in [true, false] {
                let what = "\(printed), reporting \(mouseReporting)"
                opened = []
                let thread = try await makeThread(printed, mouseReporting: mouseReporting)
                let (coordinator, store) = try host(thread)
                try thread.click([.command, .shift])
                await settle()
                XCTAssertEqual(opened.map(\.absoluteString), [web], what)
                XCTAssertEqual(store.sessions.count, 1, "nothing in the thread's browser, \(what)")
                XCTAssertEqual(thread.input, "", "the program sees nothing, \(what)")
                XCTAssertEqual(blocked, 0, what)
                withExtendedLifetime(coordinator) {}
            }
        }
    }

    func testShiftCmdClickOnAWebLinkLeavesTheSelection() async throws {
        let thread = try await makeThread(web, mouseReporting: false)
        try selectAll(thread)
        try thread.click([.command, .shift])
        await settle()
        XCTAssertEqual(opened.map(\.absoluteString), [web])
        XCTAssertTrue(ghostty_surface_has_selection(try XCTUnwrap(thread.view.surface)))
    }

    /// A file or folder: nothing in a plain shell; under mouse reporting the
    /// terminal's own open, as before.
    func testShiftCmdClickOnAFileOrFolderIsAsItWas() async throws {
        for (printed, name) in [("./note.txt", "note.txt"), ("/Users/../Users", "Users")] {
            for mouseReporting in [true, false] {
                let what = "\(printed), reporting \(mouseReporting)"
                opened = []
                let thread = try await makeThread(printed, mouseReporting: mouseReporting)
                try thread.click([.command, .shift])
                await settle()
                XCTAssertEqual(opened.map(\.lastPathComponent), mouseReporting ? [name] : [], what)
                XCTAssertEqual(blocked, 0, what)
                XCTAssertEqual(thread.input, "", what)
            }
        }
    }

    func testShiftCmdClickSendsTheProgramNothingInAnyMouseFormat() async throws {
        for format in ["", "\\033[?1005h", "\\033[?1015h", "\\033[?1006h"] {
            opened = []
            let thread = try await makeThread("\\033[?1006l\(format)\\033[?1003h\(web)")
            try thread.click([.command, .shift])
            await settle()
            XCTAssertEqual(opened.map(\.absoluteString), [web], format)
            // The one move to the link is heard, with no button.
            XCTAssertEqual(
                thread.input.components(separatedBy: "\u{1b}[").count - 1, 1,
                "\(format): \(thread.input.debugDescription)")
        }
    }

    func testAProgramThatClaimsShiftClicksKeepsShiftCmdClick() async throws {
        let thread = try await makeThread("\\033[>1s\(web)")
        try thread.click([.command, .shift])
        await assertProgramGotTheClick(thread)
        XCTAssertEqual(opened, [])
    }

    func testTheHandFollowsShiftUnderAStillMouse() async throws {
        for mouseReporting in [true, false] {
            for printed in [web, "./note.txt"] {
                let what = "\(printed), reporting \(mouseReporting)"
                // A click that opens: any on the web, a file's under reporting.
                let shiftOpens = printed == web || mouseReporting
                let thread = try await makeHoverThread(printed, mouseReporting: mouseReporting, modifiers: .command)
                let idle: NSCursor = mouseReporting ? .arrow : .iBeam
                await assertPointer(.pointingHand, thread, "Command, \(what)")
                try thread.flags([.command, .shift], keyCode: 0x38)
                await assertPointer(shiftOpens ? .pointingHand : idle, thread, "Shift down, \(what)")
                try thread.flags(.command, keyCode: 0x38)
                await assertPointer(.pointingHand, thread, "Shift up, \(what)")
                try thread.flags([])
                await assertPointer(idle, thread, "both up, \(what)")
                try thread.flags(.shift, keyCode: 0x38)
                await assertPointer(idle, thread, "Shift alone, \(what)")
            }
        }
        let claims = try await makeHoverThread("\\033[>1s\(web)", modifiers: [.command, .shift])
        await assertPointer(.arrow, claims, "the program keeps this click")
    }

    /// Selecting with Shift, with and without Command, opens nothing.
    func testShiftDragsAndShiftClicksStillSelect() async throws {
        for mouseReporting in [true, false] {
            for modifiers: NSEvent.ModifierFlags in [[.command, .shift], .shift] {
                let what = "\(modifiers.rawValue), reporting \(mouseReporting)"
                let thread = try await makeThread(web, mouseReporting: mouseReporting)
                let surface = try XCTUnwrap(thread.view.surface)
                try thread.click(modifiers, drag: 60)
                await settle()
                XCTAssertTrue(ghostty_surface_has_selection(surface), "drag \(what)")
                XCTAssertEqual(opened, [], what)
                XCTAssertEqual(thread.input, "", what)
            }
        }
        let thread = try await makeThread(web, mouseReporting: false)
        try thread.click([], drag: 60)
        await settle()
        for (type, send) in [(NSEvent.EventType.mouseMoved, thread.view.mouseMoved),
                             (.leftMouseDown, thread.view.mouseDown), (.leftMouseUp, thread.view.mouseUp)] {
            try thread.mouse(type, x: 200, send, .shift)
        }
        await settle()
        XCTAssertTrue(ghostty_surface_has_selection(try XCTUnwrap(thread.view.surface)), "Shift-click")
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
