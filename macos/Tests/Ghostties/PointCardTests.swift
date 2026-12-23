import AppKit
import GhosttiesCore
import SwiftUI
import XCTest
@testable import Ghostty

/// The card over a page being pointed at, in a window, with a page that says
/// what `browser-point.js` would.
@MainActor
final class PointCardTests: XCTestCase {
    private final class FakePage: NSView, PageDevTools {
        private var waiting: (@MainActor ([String: Any]?) -> Void)?

        func run(_ method: String, _ params: [String: Any], done: @escaping @MainActor ([String: Any]?) -> Void) {
            switch method {
            case "Page.getFrameTree": done(["frameTree": ["frame": ["id": "main"]]])
            case "Page.createIsolatedWorld": done(["executionContextId": 1])
            default:
                if params["expression"] as? String == "ghosttiesPoint.next()" { waiting = done } else { done([:]) }
            }
        }

        func say(_ message: String) {
            let done = waiting
            waiting = nil
            done?(["result": ["value": message]])
        }

        func pick(_ id: String, _ text: String, dials: String = "") {
            say("""
            {"type":"picked","low":false,"pick":{"id":"\(id)","tag":"button","text":"\(text)","selector":"#\(id)",\
            "page":"http://localhost/","dials":[\(dials)]}}
            """)
        }
    }

    private let page = FakePage(frame: NSRect(x: 0, y: 0, width: 342, height: 560))
    private let pointing = BrowserPointing()
    private var delivered: [PointNote] = []
    private var window: NSWindow!
    private var card: NSView!

    override func setUp() async throws {
        window = NSWindow(contentRect: page.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = page
        card = TransparentHostingView(rootView: PointCard(pointing: pointing))
        card.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(card)
        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: page.centerXAnchor),
            card.bottomAnchor.constraint(equalTo: page.bottomAnchor, constant: -Space.s8),
        ])
    }

    override func tearDown() async throws {
        pointing.end()
        window.close()
    }

    private func start(notice: String? = nil) {
        pointing.start(on: page, copies: false) { [weak self] note, _, done in
            self?.delivered.append(note)
            done(notice)
        }
        page.say(#"{"type":"place","url":"http://localhost/","width":342}"#)
        settle()
    }

    /// Lets SwiftUI draw, and the field take the keys.
    private func settle() {
        for _ in 0..<3 {
            page.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
        }
    }

    private var editor: NSTextView? { window.firstResponder as? NSTextView }

    private let corners = #"{"name":"Corners","property":"border-radius","low":0,"high":26,"step":1,"from":10,"to":10}"#

    func testItFitsTheNarrowestBrowserAndGrowsWithWhatIsPicked() {
        start()
        let hint = card.frame
        XCTAssertEqual(hint.width, PointCard.width, accuracy: 0.5)
        XCTAssertLessThanOrEqual(hint.width + 2 * Space.s8, WorkspaceLayout.browserMinWidth)
        page.pick("a", "A button with far more words on it than the card has room for in one line", dials: corners)
        settle()
        XCTAssertEqual(card.frame.width, PointCard.width, accuracy: 0.5)
        XCTAssertGreaterThan(card.frame.height, hint.height + 60, "a dial, a note and Send")
        XCTAssertEqual(card.frame.minY, Space.s8, accuracy: 0.5, "and it grows upward")
    }

    func testWhatIsTypedGoesInTheNoteAndReturnSendsIt() throws {
        start()
        page.pick("a", "Save")
        settle()
        try XCTUnwrap(editor, "the note has the keys").insertText("Rounder", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(pointing.session?.selected?.note, "Rounder")
        page.pick("b", "Cancel")
        settle()
        XCTAssertEqual(editor?.string, "", "each has its own")
        editor?.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(delivered.map { $0.picks.map(\.note) }, [["Rounder", ""]])
    }

    func testEachPickGivesTheNoteTheKeys() {
        start()
        for id in ["a", "b", "c"] {
            page.pick(id, "Save")
            settle()
            XCTAssertNotNil(editor, id)
            // The next click on the page takes them.
            window.makeFirstResponder(nil)
        }
    }

    func testDrawingTheCardAgainLeavesTheKeysAlone() {
        start()
        page.pick("a", "Save")
        settle()
        XCTAssertNotNil(editor)
        window.makeFirstResponder(nil)
        window.appearance = NSAppearance(named: .darkAqua)
        settle()
        window.appearance = NSAppearance(named: .aqua)
        settle()
        XCTAssertNil(editor)
    }

    /// In the app the note can be made some turns before it is in the window.
    func testTheNoteTakesTheKeysOnceItIsInTheWindow() {
        start()
        window.contentView = NSView()
        page.pick("a", "Save")
        settle()
        XCTAssertNil(editor)
        window.contentView = page
        settle()
        XCTAssertNotNil(editor)
    }

    func testEscapeInTheNotePutsTheCardAway() {
        start()
        page.pick("a", "Save")
        settle()
        editor?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertNil(pointing.session?.selected)
        XCTAssertEqual(pointing.session?.picks.count, 1)
    }

    func testWhereItWentIsReadInFull() {
        start(notice: "Claude may be waiting for your answer in the terminal, so this is on your clipboard.")
        page.pick("a", "Save")
        settle()
        let before = card.frame.height
        pointing.session?.send()
        settle()
        XCTAssertGreaterThanOrEqual(card.frame.height, before + 32, "two lines of it at least")
        XCTAssertTrue(pointing.isOn, "until the user has read it")
        editor?.insertText("Too late", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(editor?.string, "", "it has gone, so nothing more goes in it")
        XCTAssertEqual(pointing.session?.selected?.note, "")
    }

    func testWhileRecordingOnlyStopIsUpAndThePageHasTheKeys() {
        start()
        page.pick("a", "Save")
        settle()
        pointing.session?.record()
        settle()
        XCTAssertEqual(card.frame.width, PointCard.recordingWidth, accuracy: 0.5)
        XCTAssertNil(editor)
        pointing.session?.stop()
        settle()
        XCTAssertEqual(card.frame.width, PointCard.width, accuracy: 0.5)
        XCTAssertNotNil(editor, "to say what about it")
    }

    /// Its minute is up while the user types somewhere else.
    func testAClipThatEndsByItselfLeavesTheKeysAlone() {
        var time = 0.0
        var waits: [(TimeInterval, @MainActor () -> Void)] = []
        let elsewhere = NSTextView(frame: NSRect(x: 0, y: 500, width: 100, height: 20))
        page.addSubview(elsewhere)
        pointing.start(on: page, copies: false, now: { time }, later: { waits.append((time + $0, $1)) }) { _, _, done in done(nil) }
        page.say(#"{"type":"place","url":"http://localhost/","width":342}"#)
        settle()
        pointing.session?.record()
        settle()
        window.makeFirstResponder(elsewhere)
        while time < 70, !waits.isEmpty {
            waits.sort { $0.0 < $1.0 }
            let next = waits.removeFirst()
            time = max(time, next.0)
            next.1()
        }
        settle()
        XCTAssertEqual(pointing.session?.isClipShown, true)
        XCTAssertTrue(window.firstResponder === elsewhere)
    }

    func testAClipIsOnePictureWithEveryFrameInIt() throws {
        let frames = try (0..<6).map { index in
            let picture = try XCTUnwrap(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 96, pixelsHigh: 48, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            ))
            return PointRecorder.Frame(at: Double(index), jpeg: try XCTUnwrap(picture.representation(using: .jpeg, properties: [:])))
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = try XCTUnwrap(PointClipSheet.write(frames, for: .init(seconds: 6), to: folder))
        let sheet = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: URL(fileURLWithPath: path))))
        XCTAssertEqual(sheet.pixelsWide, 4 * 492 + 12)
        XCTAssertEqual(sheet.pixelsHigh, 2 * (240 + 28 + 12) + 12, "six frames, four across")

        PointClipSheet.prune(folder, now: Date(timeIntervalSinceNow: 8 * 24 * 60 * 60))
        XCTAssertFalse(FileManager.default.fileExists(atPath: path), "gone after a week")
        XCTAssertNil(PointClipSheet.write([], for: .init(seconds: 1), to: folder))
    }
}
