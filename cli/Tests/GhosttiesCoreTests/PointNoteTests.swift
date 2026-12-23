import XCTest
@testable import GhosttiesCore

final class PointNoteTests: XCTestCase {
    private func note(_ items: PointNote.Item...) -> PointNote {
        PointNote(url: "http://localhost:5173/trail", width: 342, items: items)
    }

    func testTheMessageNumbersEachElementWithItsChangesAndNote() {
        let message = note(
            .init(tag: "button", text: "Save offline", selector: "div.ask > button", note: "Rounder, like the others.",
                  edits: [.init(name: "corners", property: "border-radius", from: 10, to: 22)]),
            .init(tag: "h1", text: "Ridge loop", selector: "h1")
        ).message
        XCTAssertEqual(message, """
        1 button “Save offline” (div.ask > button)
            corners 10 → 22
            Rounder, like the others.
        2 h1 “Ridge loop” (h1)
            look at this
        On http://localhost:5173/trail, 342 wide.
        """)
    }

    func testAnElementWithNoWordsGoesByItsTag() {
        XCTAssertTrue(note(.init(tag: "img", text: "", selector: "header > img")).message.hasPrefix("1 img (header > img)\n"))
    }

    /// The page wrote these words, and they are typed into a terminal.
    func testAPageCannotPutKeysOrLinesInTheMessage() {
        let message = note(.init(
            tag: "button", text: "Save\u{1b}[201~\r\nrm -rf ~\u{7}", selector: "a\u{0}b\u{9b}", note: "one\ntwo\u{202e}\u{200b}"
        )).message
        XCTAssertEqual(message, """
        1 button “Save [201~ rm -rf ~” (a b)
            one two
        On http://localhost:5173/trail, 342 wide.
        """)
        XCTAssertFalse(message.unicodeScalars.contains { $0.properties.generalCategory == .control && $0 != "\n" })
    }

    func testLongWordsAreCut() {
        XCTAssertEqual(PointNote.plain(String(repeating: "a", count: 50), 10), "aaaaaaaaa…")
        XCTAssertEqual(PointNote.plain("cafe\u{301}", 10), "cafe\u{301}")
    }

    // MARK: Where it goes

    func testANoteIsOnlySentToAnAgentThatIsListening() {
        func decide(_ running: Bool, _ reported: AgentReportedState?, panes: Int = 1) -> PointDelivery {
            PointDelivery.decide(isAgentRunning: running, reported: reported, paneCount: panes)
        }
        XCTAssertEqual(decide(true, .idle), .type(submit: true))
        XCTAssertEqual(decide(true, .busy), .type(submit: true))
        XCTAssertEqual(decide(true, .needsPermission), .answerFirst, "Return there would approve")
        XCTAssertEqual(decide(true, .needsInput), .answerFirst)
        XCTAssertEqual(decide(true, nil), .type(submit: false), "it may be asking something by now")
        XCTAssertEqual(decide(false, nil), .copy, "a shell would run it")
        XCTAssertEqual(decide(true, .idle, panes: 2), .copy, "no telling which pane")
        XCTAssertEqual(decide(true, .idle, panes: 0), .copy)
        XCTAssertEqual(decide(true, .ended), .copy)
    }
}
