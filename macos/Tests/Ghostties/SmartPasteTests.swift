import XCTest
import GhosttiesCore
@testable import Ghostty

/// Cmd+V on an image-only clipboard becomes a real Ctrl+V; every other
/// clipboard pastes as it always did.
@MainActor
final class SmartPasteTests: XCTestCase {
    private final class FakeSurface: ApprovalKeySink {
        var events: [Ghostty.Input.KeyEvent] = []
        func sendKeyEvent(_ event: Ghostty.Input.KeyEvent) { events.append(event) }
    }

    func testImageOnlySendsCtrlV() {
        XCTAssertEqual(SmartPaste.decision(forPasteboardTypes: ["public.png"]), .sendCtrlV)
        XCTAssertEqual(SmartPaste.decision(forPasteboardTypes: ["public.tiff", "public.png"]), .sendCtrlV)
    }

    func testTextOnlyIsNormal() {
        XCTAssertEqual(SmartPaste.decision(forPasteboardTypes: ["public.utf8-plain-text"]), .normalPaste)
    }

    func testTextAndImageIsNormal() {
        XCTAssertEqual(SmartPaste.decision(forPasteboardTypes: ["public.png", "public.utf8-plain-text"]), .normalPaste)
    }

    func testEmptyIsNormal() {
        XCTAssertEqual(SmartPaste.decision(forPasteboardTypes: []), .normalPaste)
    }

    func testCopiedFileWithPreviewImageIsNormal() {
        XCTAssertEqual(SmartPaste.decision(forPasteboardTypes: ["public.file-url", "public.tiff"]), .normalPaste)
    }

    func testCtrlVIsARealKeyPressThenRelease() {
        let surface = FakeSurface()
        SmartPaste.sendCtrlV(to: surface)
        XCTAssertEqual(surface.events.map(\.key), [.v, .v])
        XCTAssertEqual(surface.events.map(\.action), [.press, .release])
        XCTAssertEqual(surface.events.first?.mods, .ctrl)
        XCTAssertNil(surface.events.first?.text)
    }

    // MARK: Gate

    private func makeStore() -> ClaudeStateStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("smartpaste-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return ClaudeStateStore(directoryURL: dir)
    }

    private func seed(_ store: ClaudeStateStore, id: UUID, kind: ClaudeState.Kind, age: TimeInterval) {
        store.seedStateForTesting(ClaudeState(
            ghosttiesSessionId: id, claudeSessionId: "c", cwd: "/", state: kind,
            structuredPrompt: nil, updatedAt: Date().addingTimeInterval(-age)))
    }

    func testIdleForHoursButAliveSendsCtrlV() {
        let store = makeStore(), id = UUID()
        seed(store, id: id, kind: .idle, age: 3 * 3600)
        XCTAssertNil(store.state(for: id), "control: state(for:) treats this as stale")
        XCTAssertEqual(SmartPaste.decision(sessionId: id, store: store, foregroundIsClaude: false, pasteboardTypes: ["public.png"]), .sendCtrlV)
    }

    func testEndedSessionIsNormal() {
        let store = makeStore(), id = UUID()
        seed(store, id: id, kind: .ended, age: 10)
        XCTAssertEqual(SmartPaste.decision(sessionId: id, store: store, foregroundIsClaude: false, pasteboardTypes: ["public.png"]), .normalPaste)
    }

    func testNoStampOrNoStateIsNormal() {
        let store = makeStore()
        XCTAssertEqual(SmartPaste.decision(sessionId: nil, store: store, foregroundIsClaude: false, pasteboardTypes: ["public.png"]), .normalPaste)
        XCTAssertEqual(SmartPaste.decision(sessionId: UUID(), store: store, foregroundIsClaude: false, pasteboardTypes: ["public.png"]), .normalPaste)
    }

    // MARK: Untracked Claude (no hook state: resumed/restored thread, split pane)

    func testUntrackedSurfaceWithClaudeForegroundSendsCtrlV() {
        let store = makeStore()
        for id in [UUID(), nil] {
            XCTAssertEqual(
                SmartPaste.decision(sessionId: id, store: store, foregroundIsClaude: true, pasteboardTypes: ["public.png"]),
                .sendCtrlV)
        }
    }

    func testUntrackedSurfaceWithShellForegroundStaysNormal() {
        XCTAssertEqual(
            SmartPaste.decision(sessionId: UUID(), store: makeStore(), foregroundIsClaude: false, pasteboardTypes: ["public.png"]),
            .normalPaste)
    }

    func testForegroundClaudeDoesNotHijackTextPaste() {
        XCTAssertEqual(
            SmartPaste.decision(sessionId: nil, store: makeStore(), foregroundIsClaude: true, pasteboardTypes: ["public.utf8-plain-text"]),
            .normalPaste)
    }

    func testClaudeProcessRecognition() {
        XCTAssertTrue(SmartPaste.isClaudeProcess(
            executablePath: "/Users/x/.local/share/claude/versions/2.1.345", arguments: ["2.1.345"]))
        XCTAssertTrue(SmartPaste.isClaudeProcess(
            executablePath: "/opt/homebrew/bin/node",
            arguments: ["node", "/opt/homebrew/lib/node_modules/@anthropic-ai/claude-code/cli.js"]))
        XCTAssertTrue(SmartPaste.isClaudeProcess(
            executablePath: "/opt/homebrew/bin/node", arguments: ["node", "/opt/homebrew/bin/claude"]))
        XCTAssertFalse(SmartPaste.isClaudeProcess(
            executablePath: "/opt/homebrew/bin/node", arguments: ["node", "/x/notclaude.js"]))
        XCTAssertFalse(SmartPaste.isClaudeProcess(executablePath: "/bin/zsh", arguments: ["-zsh"]))
        // Paths that merely mention claude are not Claude.
        XCTAssertFalse(SmartPaste.isClaudeProcess(
            executablePath: "/usr/bin/vim", arguments: ["vim", "/Users/x/claude/notes.md"]))
        XCTAssertFalse(SmartPaste.isClaudeProcess(
            executablePath: "/usr/bin/less", arguments: ["less", "/Users/x/Code/claude/log"]))
        XCTAssertFalse(SmartPaste.isClaudeProcess(
            executablePath: "/usr/bin/git", arguments: ["git", "-C", "/Users/x/claude", "diff"]))
    }

    /// The real pid -> path -> argv chain against a live child that is not Claude.
    func testRealNonClaudeChildIsNotClaude() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        defer { child.terminate(); child.waitUntilExit() }
        XCTAssertFalse(SmartPaste.isClaudeProcess(pid: Int(child.processIdentifier)))
        // Control: the chain does read this process (an xctest host), not claude.
        XCTAssertFalse(SmartPaste.isClaudeProcess(pid: Int(ProcessInfo.processInfo.processIdentifier)))
    }

    // MARK: Screenshot clipboard

    /// A private pasteboard (never the general one) carrying what a screenshot
    /// copy carries: PNG and TIFF, which AppKit reports with its legacy
    /// "Apple PNG" / "NeXT TIFF" aliases alongside. Type set read back from
    /// AppKit itself, not typed in by hand.
    func testScreenshotClipboardTypeSetSendsCtrlV() throws {
        let image = NSImage(size: NSSize(width: 4, height: 4), flipped: false) { rect in
            NSColor.red.set(); rect.fill(); return true
        }
        let tiff = try XCTUnwrap(image.tiffRepresentation)
        let png = try XCTUnwrap(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
        let pb = NSPasteboard(name: NSPasteboard.Name("smartpaste-test-\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        pb.clearContents()
        pb.declareTypes([.png, .tiff], owner: nil)
        pb.setData(png, forType: .png)
        pb.setData(tiff, forType: .tiff)

        let types = (pb.types ?? []).map(\.rawValue)
        XCTAssertTrue(types.contains("Apple PNG pasteboard type"), "control: legacy aliases are part of the real set: \(types)")
        XCTAssertEqual(SmartPaste.decision(forPasteboardTypes: types), .sendCtrlV)
        // Legacy aliases alone (older producers) are still an image.
        XCTAssertEqual(SmartPaste.decision(forPasteboardTypes: ["NeXT TIFF v4.0 pasteboard type"]), .sendCtrlV)
    }

    func testOtherImageFormatsAreImages() {
        XCTAssertEqual(SmartPaste.decision(forPasteboardTypes: ["public.heic"]), .sendCtrlV)
        XCTAssertEqual(SmartPaste.decision(forPasteboardTypes: ["com.compuserve.gif"]), .sendCtrlV)
    }
}
