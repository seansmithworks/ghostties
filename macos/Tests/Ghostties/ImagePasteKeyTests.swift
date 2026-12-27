import AppKit
import XCTest
@testable import Ghostty

/// Cmd+V with only an image on the clipboard, pressed as AppKit delivers it,
/// in a real terminal running a stand-in for Claude Code: a program of that
/// name that records what it is sent.
@MainActor
final class ImagePasteKeyTests: XCTestCase {
    /// A surface must never outlive the `ghostty_app_t` it was created from.
    private static var apps: [Ghostty.App] = []

    @MainActor
    private struct Thread {
        let root: URL
        let view: Ghostty.SurfaceView
        let window: NSWindow

        var input: String { (try? String(contentsOf: root.appendingPathComponent("input"), encoding: .utf8)) ?? "" }

        /// To the window's views, then the menu.
        func press(_ character: String, keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: character,
                charactersIgnoringModifiers: character, isARepeat: false, keyCode: keyCode))
            if window.performKeyEquivalent(with: event) || NSApp.mainMenu?.performKeyEquivalent(with: event) == true { return }
            window.firstResponder?.keyDown(with: event)
        }
    }

    private func waitUntil(_ timeout: TimeInterval, _ done: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !done(), Date() < deadline { try? await _Concurrency.Task.sleep(nanoseconds: 50_000_000) }
        return done()
    }

    /// `prints` is what the program writes to the terminal when it starts.
    private func makeThread(program: String = "claude", config settings: String = "", prints: String = "") async throws -> Thread {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ImagePasteKeyTests-\(UUID().uuidString)").standardizedFileURL
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        func write(_ text: String, _ name: String) throws -> String {
            let file = root.appendingPathComponent(name)
            try text.write(to: file, atomically: true, encoding: .utf8)
            return file.path
        }
        // A copy of a system program runs only once it is signed again.
        let binary = root.appendingPathComponent(program).path
        try FileManager.default.copyItem(atPath: "/bin/bash", toPath: binary)
        let sign = try Process.run(URL(fileURLWithPath: "/usr/bin/codesign"), arguments: ["-f", "-s", "-", binary])
        sign.waitUntilExit()
        XCTAssertEqual(sign.terminationStatus, 0)
        let record = try write("stty raw -echo; printf '\(prints)ready'; cat > '\(root.path)/input'\n", "record.sh")
        // Job control gives it a process group of its own, as a shell would.
        let shell = try write("set -m\n'\(binary)' '\(record)' & fg\n", "shell.sh")
        let app = Ghostty.App(configPath: try write("confirm-close-surface = false\n\(settings)\n", "config.ghostty"))
        Self.apps.append(app)
        var config = Ghostty.SurfaceConfiguration()
        config.command = "/bin/sh \(shell)"
        config.workingDirectory = root.path
        let view = Ghostty.SurfaceView(try XCTUnwrap(app.app), baseConfig: config)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.sizeDidChange(CGSize(width: 800, height: 600))
        window.orderFront(nil)
        window.makeFirstResponder(view)
        addTeardownBlock { @MainActor in window.close() }
        let ready = await waitUntil(10) { view.cachedVisibleContents.get().contains("ready") }
        XCTAssertTrue(ready, "setup: the program never started")
        XCTAssertTrue(view.focused, "setup: the terminal has the keys")
        return Thread(root: root, view: view, window: window)
    }

    /// The user's clipboard is never read or written: "the clipboard" is this
    /// test's own pasteboard until it ends.
    private func useOwnClipboard() throws -> NSPasteboard {
        let own = NSPasteboard.withUniqueName()
        let method = try XCTUnwrap(class_getClassMethod(NSPasteboard.self, NSSelectorFromString("generalPasteboard")))
        let block: @convention(block) (AnyObject) -> NSPasteboard = { _ in own }
        let original = method_setImplementation(method, imp_implementationWithBlock(block))
        addTeardownBlock {
            method_setImplementation(method, original)
            own.releaseGlobally()
        }
        XCTAssertTrue(NSPasteboard.general === own, "the user's clipboard must not be touched")
        return own
    }

    private func putImage(on clipboard: NSPasteboard) {
        clipboard.clearContents()
        clipboard.setData(Data([0x89, 0x50, 0x4e, 0x47]), forType: .png)
    }

    private func assertInput(_ thread: Thread, _ expected: String, _ message: String, line: UInt = #line) async {
        _ = await waitUntil(3) { !expected.isEmpty && thread.input == expected }
        // Anything more that is on its way.
        try? await _Concurrency.Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(thread.input, expected, message, line: line)
    }

    func testCommandVSendsClaudeControlV() async throws {
        let clipboard = try useOwnClipboard()
        for (setup, config, prints) in [
            ("the default Cmd+V", "", ""),
            ("with the keyboard protocol Claude Code turns on", "", "\\033[>1u"),
            ("Cmd+V as the user bound it", "keybind = cmd+v=paste_from_clipboard", ""),
        ] {
            let thread = try await makeThread(config: config, prints: prints)
            putImage(on: clipboard)
            try thread.press("v", keyCode: 9, .command)
            let controlV = prints.isEmpty ? "\u{16}" : "\u{1b}[118;5u"
            await assertInput(thread, controlV, setup)
            clipboard.clearContents()
            clipboard.setString("hello", forType: .string)
            try thread.press("v", keyCode: 9, .command)
            await assertInput(thread, controlV + "hello", "\(setup): text is pasted")
        }
    }

    func testTheMenusPasteSendsClaudeControlV() async throws {
        let clipboard = try useOwnClipboard()
        let thread = try await makeThread()
        putImage(on: clipboard)
        thread.view.paste(nil)
        await assertInput(thread, "\u{16}", "one Ctrl+V")
    }

    func testARightClickPasteSendsClaudeControlV() async throws {
        let clipboard = try useOwnClipboard()
        let thread = try await makeThread(config: "right-click-action = paste")
        putImage(on: clipboard)
        for (type, send) in [
            (NSEvent.EventType.mouseMoved, thread.view.mouseMoved),
            (.rightMouseDown, thread.view.rightMouseDown),
            (.rightMouseUp, thread.view.rightMouseUp),
        ] {
            send(try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: CGPoint(x: 300, y: 300), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: thread.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        }
        await assertInput(thread, "\u{16}", "one Ctrl+V")
    }

    func testCommandVInAnotherProgramSendsNothing() async throws {
        let clipboard = try useOwnClipboard()
        let thread = try await makeThread(program: "notclaude")
        putImage(on: clipboard)
        try thread.press("v", keyCode: 9, .command)
        await assertInput(thread, "", "Ctrl+V means something else here")
    }

    /// Bound to paste, a Ctrl+V sent for a paste would be one more paste, for good.
    func testControlVBoundToPasteDoesNotLoop() async throws {
        let clipboard = try useOwnClipboard()
        let thread = try await makeThread(config: "keybind = ctrl+v=paste_from_clipboard")
        putImage(on: clipboard)
        try thread.press("v", keyCode: 9, .command)
        await assertInput(thread, "", "Claude Code can't be sent it")
        clipboard.clearContents()
        clipboard.setString("hello", forType: .string)
        try thread.press("v", keyCode: 9, .command)
        await assertInput(thread, "hello", "one paste")
    }

    /// Only the user pastes: a program can ask for the clipboard too.
    func testAProgramReadingTheClipboardIsNotAPaste() async throws {
        let clipboard = try useOwnClipboard()
        putImage(on: clipboard)
        let thread = try await makeThread(config: "clipboard-read = allow", prints: "\\033]52;c;?\\007")
        _ = await waitUntil(3) { !thread.input.isEmpty }
        XCTAssertFalse(thread.input.contains("\u{16}"), thread.input.debugDescription)
    }
}
