import XCTest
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
        XCTAssertEqual(SmartPaste.decision(sessionId: id, store: store, pasteboardTypes: ["public.png"]), .sendCtrlV)
    }

    func testEndedSessionIsNormal() {
        let store = makeStore(), id = UUID()
        seed(store, id: id, kind: .ended, age: 10)
        XCTAssertEqual(SmartPaste.decision(sessionId: id, store: store, pasteboardTypes: ["public.png"]), .normalPaste)
    }

    func testNoStampOrNoStateIsNormal() {
        let store = makeStore()
        XCTAssertEqual(SmartPaste.decision(sessionId: nil, store: store, pasteboardTypes: ["public.png"]), .normalPaste)
        XCTAssertEqual(SmartPaste.decision(sessionId: UUID(), store: store, pasteboardTypes: ["public.png"]), .normalPaste)
    }
}
