import XCTest
@testable import GhosttiesCore

@MainActor
final class PointSessionTests: XCTestCase {
    /// A page that answers from a script of its own. `Runtime.evaluate` calls
    /// for the next message are held until `say`.
    private final class FakePage: PageDevTools {
        var evaluated: [String] = []
        var contexts: Set<Int> = []
        var refusesWorld = false
        var isGone = false
        var waiting: (@MainActor ([String: Any]?) -> Void)?

        func run(_ method: String, _ params: [String: Any], done: @escaping @MainActor ([String: Any]?) -> Void) {
            if isGone { return done(nil) }
            switch method {
            case "Page.getFrameTree": done(["frameTree": ["frame": ["id": "main"]]])
            case "Page.createIsolatedWorld":
                XCTAssertEqual(params["frameId"] as? String, "main")
                done(refusesWorld ? nil : ["executionContextId": 7])
            case "Runtime.evaluate":
                let expression = params["expression"] as? String ?? ""
                evaluated.append(expression)
                contexts.insert(params["contextId"] as? Int ?? -1)
                if expression == "ghosttiesPoint.next()" { waiting = done } else { done(["result": ["type": "undefined"]]) }
            default: XCTFail("unexpected \(method)")
            }
        }

        /// Nil when the page has left.
        func say(_ message: String?) {
            let done = waiting
            waiting = nil
            done?(message.map { ["result": ["type": "string", "value": $0]] })
        }

        /// What the page was last told to draw.
        var shown: String? {
            evaluated.last { $0.hasPrefix("ghosttiesPoint.show(") }.map { String($0.dropFirst(20).dropLast()) }
        }
    }

    private let page = FakePage()
    private var delivered: [PointNote] = []
    private var ends = 0
    private var changes = 0
    private var clock: TimeInterval = 100
    private var due: [(at: TimeInterval, act: @MainActor () -> Void)] = []

    private func pass(_ seconds: TimeInterval) {
        let end = clock + seconds
        while let next = due.indices.min(by: { due[$0].at < due[$1].at }), due[next].at <= end {
            let (at, act) = due.remove(at: next)
            clock = at
            act()
        }
        clock = end
    }

    private func start(notice: String? = nil) -> PointSession {
        let session = PointSession(
            page: page, script: "SCRIPT",
            deliver: { [weak self] note, done in
                self?.delivered.append(note)
                done(notice)
            },
            onChange: { [weak self] in self?.changes += 1 },
            onEnd: { [weak self] in self?.ends += 1 },
            later: { [weak self] delay, act in
                guard let self else { return }
                due.append((clock + delay, act))
            }
        )
        session.start()
        page.say(#"{"type":"place","url":"http://localhost/","width":342}"#)
        return session
    }

    private func pick(_ id: String, low: Bool = false) {
        page.say("""
        {"type":"picked","low":\(low),"pick":{"id":"\(id)","tag":"button","text":"Save","selector":"#\(id)","page":"http://localhost/",\
        "dials":[{"name":"Corners","property":"border-radius","low":0,"high":26,"step":2,"from":10,"to":10}]}}
        """)
    }

    // MARK: Picking

    func testWhatIsClickedIsPickedAndShown() {
        let session = start()
        XCTAssertFalse(session.canSend)
        pick("a", low: true)
        XCTAssertEqual(session.selected?.title, "button “Save”")
        XCTAssertTrue(session.isLow)
        XCTAssertTrue(session.wantsKeys, "the note gets the keys")
        session.tookKeys()
        XCTAssertFalse(session.wantsKeys, "once")
        pick("b")
        XCTAssertEqual(session.picks.map(\.id), ["a", "b"])
        XCTAssertEqual(session.selectedID, "b")
        XCTAssertFalse(session.isLow)
        XCTAssertTrue(page.shown?.contains(#""selected":"b""#) ?? false)
        page.say(#"{"type":"pressed","id":"a","low":true}"#)
        XCTAssertEqual(session.selectedID, "a")
        XCTAssertTrue(session.canSend)
        XCTAssertEqual(page.contexts, [7], "never the page's own world")
    }

    func testADialTurnsInStepsAndStopsAtItsEnds() {
        let session = start()
        pick("a")
        session.turn(0, to: 20.7)
        XCTAssertEqual(session.selected?.dials[0].to, 20)
        XCTAssertTrue(page.shown?.contains(#""to":20"#) ?? false)
        session.turn(0, to: 99)
        XCTAssertEqual(session.selected?.dials[0].to, 26)
        session.reset(0)
        XCTAssertEqual(session.selected?.dials[0].to, 10)
        session.turn(5, to: 1)
        session.reset(-1)
    }

    func testTheNoteIsNoneOfThePagesBusiness() {
        let session = start()
        pick("a")
        let told = page.evaluated.count
        session.write("my own words")
        XCTAssertEqual(session.selected?.note, "my own words")
        XCTAssertEqual(page.evaluated.count, told)
        pick("b")
        XCTAssertFalse(page.evaluated.contains { $0.contains("my own words") })
    }

    func testTakingOneOffGoesBackToPointing() {
        let session = start()
        pick("a")
        pick("b")
        session.remove()
        XCTAssertEqual(session.picks.map(\.id), ["a"])
        XCTAssertNil(session.selected)
        XCTAssertTrue(session.canSend)
        session.select("a")
        session.remove()
        XCTAssertFalse(session.canSend)
        XCTAssertEqual(ends, 0, "still pointing")
    }

    func testEscapePutsTheCardAwayThenStops() {
        let session = start()
        pick("a")
        page.say(#"{"type":"escape"}"#)
        XCTAssertNil(session.selected)
        XCTAssertEqual(session.picks.count, 1, "the pin stays")
        page.say(#"{"type":"escape"}"#)
        XCTAssertEqual(ends, 1)
        XCTAssertEqual(page.evaluated.last, "globalThis.ghosttiesPoint?.end()")
        XCTAssertNil(page.waiting)
        withExtendedLifetime(session) {}
    }

    // MARK: Sending

    func testSendingDeliversOnceSaysSoAndEnds() {
        let session = start()
        pick("a")
        session.write("rounder")
        session.send()
        session.send()
        XCTAssertEqual(delivered.count, 1)
        XCTAssertEqual(delivered.first?.url, "http://localhost/")
        XCTAssertEqual(delivered.first?.picks.first?.note, "rounder")
        XCTAssertEqual(session.phase, .sent)
        pick("b")
        XCTAssertEqual(session.picks.count, 1, "too late")
        XCTAssertEqual(ends, 0)
        pass(1)
        XCTAssertEqual(ends, 1)
    }

    func testWhereItWentInsteadStaysUpAndItIsNotSentAgain() {
        let session = start(notice: "It's on your clipboard.")
        pick("a")
        session.send()
        XCTAssertEqual(session.notice, "It's on your clipboard.")
        pass(5)
        XCTAssertEqual(ends, 0, "until it has been read")
        session.send()
        XCTAssertEqual(delivered.count, 1)
        XCTAssertEqual(ends, 1)
    }

    func testEscapeAlsoPutsAwayWhereItWent() {
        let session = start(notice: "It's on your clipboard.")
        pick("a")
        session.send()
        session.escape()
        XCTAssertEqual(ends, 1)
    }

    func testThePageCannotSend() {
        let session = start()
        pick("a")
        page.say(#"{"type":"send"}"#)
        XCTAssertTrue(delivered.isEmpty)
        XCTAssertEqual(ends, 1, "it says something it never says: stop")
        withExtendedLifetime(session) {}
    }

    // MARK: Pages that leave

    func testWhatWasPickedIsPutBackAfterAReload() {
        let session = start()
        pick("a")
        session.turn(0, to: 22)
        page.say(nil)
        XCTAssertTrue(page.evaluated.last?.contains("end()") ?? false, "it may only have failed to answer")
        page.isGone = true
        session.write("bigger")
        pass(1)
        XCTAssertEqual(ends, 0, "the next page is on its way")
        page.isGone = false
        pass(1)
        XCTAssertEqual(page.evaluated.suffix(3).first, "SCRIPT\n;ghosttiesPoint.start()")
        XCTAssertTrue(page.shown?.contains(#""to":22"#) ?? false)
        XCTAssertEqual(session.selected?.note, "bigger", "typed while it was away")
        XCTAssertNotNil(page.waiting)
    }

    func testAPageThatNeverComesBackEndsIt() {
        let session = start()
        pick("a")
        page.isGone = true
        page.say(nil)
        pass(30)
        XCTAssertEqual(ends, 1)
        withExtendedLifetime(session) {}
    }

    func testAPageThatLeavesWithNothingPickedEndsIt() {
        let session = start()
        page.say(nil)
        XCTAssertEqual(ends, 1)
        withExtendedLifetime(session) {}
    }

    func testAPageThatLeavesOnceItIsSentEndsIt() {
        let session = start()
        pick("a")
        session.send()
        page.say(nil)
        XCTAssertEqual(ends, 1)
        pass(5)
        XCTAssertEqual(ends, 1)
        withExtendedLifetime(session) {}
    }

    func testAPageThatWontHaveItEndsIt() {
        page.refusesWorld = true
        let session = start()
        XCTAssertEqual(ends, 1)
        XCTAssertTrue(page.evaluated.isEmpty)
        withExtendedLifetime(session) {}
    }

    func testEndingStopsListening() {
        let session = start()
        session.end()
        session.end()
        XCTAssertEqual(ends, 1)
        page.say(#"{"type":"picked"}"#)
        XCTAssertTrue(session.picks.isEmpty)
    }
}
