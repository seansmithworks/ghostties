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
}
