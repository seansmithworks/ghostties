import AppKit
import GhosttyKit
import XCTest
@testable import Ghostty

/// The Edit menu's keys, which a page and the address field have no other
/// source of, and the terminal's say over the same keys.
@MainActor
final class EditMenuKeysTests: XCTestCase {
    private func menu(_ title: String) throws -> NSMenu {
        try XCTUnwrap(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == title })
    }

    private func press(_ key: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = .command) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 1, windowNumber: 0,
            context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
    }

    func testTheEditMenuHasTheMacsOwnShortcuts() throws {
        let edit = try menu("Edit")
        let expected: [(Selector, String, NSEvent.ModifierFlags)] = [
            (Selector(("undo:")), "z", .command), (Selector(("redo:")), "z", [.command, .shift]),
            (#selector(NSText.cut(_:)), "x", .command), (#selector(NSText.copy(_:)), "c", .command),
            (#selector(NSText.paste(_:)), "v", .command), (#selector(NSText.selectAll(_:)), "a", .command),
        ]
        for (action, key, modifiers) in expected {
            let item = try XCTUnwrap(edit.items.first { $0.action == action }, "no \(action) item")
            XCTAssertEqual(item.keyEquivalent, key, "\(action)")
            XCTAssertEqual(item.keyEquivalentModifierMask, modifiers, "\(action)")
            XCTAssertNil(item.target, "\(action) goes to whatever has the keys")
        }
    }

    /// Loading a config sets every other shortcut from it.
    func testAConfigLeavesTheEditMenusShortcutsAlone() throws {
        let delegate = try XCTUnwrap(NSApp.delegate as? AppDelegate)
        delegate.syncMenuShortcuts(try TemporaryConfig("keybind = super+shift+j=new_tab\nkeybind = super+b=paste_from_clipboard"))
        XCTAssertEqual(try menu("File").items.first { $0.title == "New Tab" }?.keyEquivalent, "j", "the config was loaded")
        try testTheEditMenuHasTheMacsOwnShortcuts()
    }

    /// The menu would swallow these, greyed out, before an unbound one
    /// reached the terminal's program.
    func testTheTerminalKeepsTheMenusChords() throws {
        for (key, code) in [("a", 0), ("c", 8), ("v", 9), ("x", 7), ("z", 6)] as [(String, UInt16)] {
            XCTAssertTrue(Ghostty.SurfaceView.isMenuChordForOthers(try press(key, code)), key)
        }
        XCTAssertTrue(Ghostty.SurfaceView.isMenuChordForOthers(try press("Z", 6, [.command, .shift])))
        XCTAssertFalse(Ghostty.SurfaceView.isMenuChordForOthers(try press("V", 9, [.command, .shift])))
        XCTAssertFalse(Ghostty.SurfaceView.isMenuChordForOthers(try press("h", 4)), "Hide is the app's")
        XCTAssertFalse(Ghostty.SurfaceView.isMenuChordForOthers(try press("c", 8, .control)))
    }

    /// A surface must never outlive the `ghostty_app_t` it was created from.
    private static var apps: [Ghostty.App] = []

    /// A focused terminal running `cat`, with these lines in its config.
    private func terminal(_ lines: String) throws -> Ghostty.SurfaceView {
        let app = Ghostty.App(configPath: try TemporaryConfig.file(lines, for: self))
        Self.apps.append(app)
        var config = Ghostty.SurfaceConfiguration()
        config.command = "/bin/cat"
        config.workingDirectory = NSTemporaryDirectory()
        let view = Ghostty.SurfaceView(try XCTUnwrap(app.app), baseConfig: config)
        view.focusDidChange(true)
        return view
    }

    func testAnUnboundChordIsTheTerminalsNotTheMenus() throws {
        let view = try terminal("")
        XCTAssertTrue(view.performKeyEquivalent(with: try press("x", 7)), "handled, so the menu is never asked")
        XCTAssertFalse(view.performKeyEquivalent(with: try press("u", 32)), "any other key is still offered to the menu")
    }

    func testTheUsersOwnBindingWinsOverTheEditMenu() async throws {
        let view = try terminal("keybind = super+v=text:mine")
        var shown = ""
        for _ in 0..<100 where !shown.contains("mine") {
            if shown.isEmpty { XCTAssertTrue(view.performKeyEquivalent(with: try press("v", 9))) }
            try await Task.sleep(nanoseconds: 100_000_000)
            shown = view.cachedScreenContents.get() + " "
        }
        XCTAssertTrue(shown.contains("mine"), shown)
    }

    // MARK: Undo

    /// The windows share one undo manager, which holds closed terminals.
    func testUndoInATextFieldNeverReopensATerminal() throws {
        let view = try terminal("")
        let controller = BaseTerminalController(try XCTUnwrap(Self.apps.last), surfaceTree: .init(view: view))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.delegate = controller
        defer { window.delegate = nil; window.close() }
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        window.contentView?.addSubview(field)
        window.contentView?.addSubview(view)

        final class Closed { var reopened = 0, closed = 0 }
        let closed = Closed()
        let shared = try XCTUnwrap((NSApp.delegate as? AppDelegate)?.undoManager)
        func register() {
            shared.registerUndo(withTarget: closed) {
                $0.reopened += 1
                shared.registerUndo(withTarget: $0) { $0.closed += 1; register() }
            }
        }
        register()
        defer { shared.removeAllActions(withTarget: closed) }
        /// What Edit > Undo sends.
        func undo() { _ = window.firstResponder?.tryToPerform(Selector(("undo:")), with: nil) }

        XCTAssertTrue(window.makeFirstResponder(field))
        undo()
        XCTAssertEqual(closed.reopened, 0, "nothing typed: nothing happens")
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.insertText("typed", replacementRange: NSRange(location: 0, length: 0))
        undo()
        XCTAssertEqual(editor.string, "", "typing is still undone")
        undo()
        XCTAssertEqual(closed.reopened, 0)

        // The Command Palette's Undo runs while its search field has the keys.
        let surface = try XCTUnwrap(view.surfaceModel)
        XCTAssertTrue(surface.perform(action: "undo"))
        XCTAssertEqual(closed.reopened, 1, "the palette's Undo")
        XCTAssertTrue(shared.canRedo)
        XCTAssertTrue(surface.perform(action: "redo"))
        XCTAssertEqual(closed.closed, 1, "the palette's Redo")

        window.makeFirstResponder(nil)
        undo()
        XCTAssertEqual(closed.reopened, 2, "outside a text field it comes back as before")
    }
}
