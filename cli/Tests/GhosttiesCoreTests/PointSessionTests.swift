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
        var pictures = 0
        var waiting: (@MainActor ([String: Any]?) -> Void)?

        func run(_ method: String, _ params: [String: Any], done: @escaping @MainActor ([String: Any]?) -> Void) {
            if isGone { return done(nil) }
            switch method {
            case "Page.captureScreenshot":
                pictures += 1
                done(["data": Data([UInt8(pictures % 256)]).base64EncodedString()])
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

        func say(_ message: [String: Any]?) {
            let done = waiting
            waiting = nil
            done?(message.map { ["result": ["value": $0]] })
        }
    }

    private let page = FakePage()
    private var delivered: [PointNote] = []
    private var ends = 0
    private var frames: [PointRecorder.Frame] = []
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

    private func start(problem: String? = nil) -> PointSession {
        let session = PointSession(
            page: page, script: "SCRIPT", options: .init(dark: true, copies: false),
            deliver: { [weak self] note, frames, done in
                self?.delivered.append(note)
                self?.frames = frames
                done(problem)
            },
            onEnd: { [weak self] in self?.ends += 1 },
            now: { [weak self] in self?.clock ?? 0 },
            later: { [weak self] delay, act in
                guard let self else { return }
                due.append((clock + delay, act))
            }
        )
        session.start()
        return session
    }

    private let send: [String: Any] = [
        "type": "send", "url": "http://localhost/", "width": 342,
        "items": [["tag": "h1", "text": "Ridge loop", "selector": "h1", "note": "",
                   "edits": [["name": "size", "property": "font-size", "from": 24, "to": 30]]] as [String: Any]],
    ]

    func testItStartsInAWorldOfItsOwn() {
        let session = start()
        XCTAssertEqual(page.evaluated.first, "SCRIPT\n;ghosttiesPoint.start({\"copies\":false,\"dark\":true})")
        XCTAssertEqual(page.contexts, [7])
        XCTAssertNotNil(page.waiting)
        XCTAssertEqual(ends, 0)
        withExtendedLifetime(session) {}
    }

    func testANoteIsDeliveredAndThePageToldItWent() {
        let session = start()
        page.say(send)
        XCTAssertEqual(delivered.first?.items.first?.edits.first?.to, 30)
        XCTAssertTrue(page.evaluated.contains("ghosttiesPoint.sent(null)"))
        XCTAssertNotNil(page.waiting, "still listening")
        withExtendedLifetime(session) {}
    }

    func testWhyANoteWasNotDeliveredReachesThePageAsText() {
        let session = start(problem: "It's \"busy\"</script>\n")
        page.say(send)
        let told = page.evaluated.first { $0.hasPrefix("ghosttiesPoint.sent(") }
        XCTAssertEqual(told, #"ghosttiesPoint.sent("It's \"busy\"<\/script>\n")"#)
        withExtendedLifetime(session) {}
    }

    func testClosingOnThePageEndsItOnceAndCleansUp() {
        let session = start()
        page.say(["type": "close"])
        session.end()
        XCTAssertEqual(ends, 1)
        XCTAssertEqual(page.evaluated.filter { $0 == "globalThis.ghosttiesPoint?.end()" }.count, 1)
    }

    func testAPageThatLeavesEndsIt() {
        let session = start()
        page.say(nil)
        XCTAssertEqual(ends, 1)
        withExtendedLifetime(session) {}
    }

    func testWhatWasPickedIsPutBackAfterAReload() {
        let session = start()
        page.say(["type": "items", "items": [["tag": "h1", "note": "bigger"]]])
        page.isGone = true
        page.say(nil)
        pass(1)
        XCTAssertEqual(ends, 0, "the next page is on its way")
        page.isGone = false
        pass(1)
        XCTAssertEqual(
            page.evaluated.last { $0.hasPrefix("SCRIPT") },
            "SCRIPT\n;ghosttiesPoint.start({\"copies\":false,\"dark\":true,\"kept\":[{\"note\":\"bigger\",\"tag\":\"h1\"}]})"
        )
        XCTAssertNotNil(page.waiting)
        withExtendedLifetime(session) {}
    }

    func testAPageThatNeverComesBackEndsIt() {
        let session = start()
        page.say(["type": "items", "items": [["tag": "h1"]]])
        page.isGone = true
        page.say(nil)
        pass(30)
        XCTAssertEqual(ends, 1)
        withExtendedLifetime(session) {}
    }

    func testAPageThatWontHaveItEndsAtOnce() {
        page.refusesWorld = true
        let session = start()
        XCTAssertEqual(ends, 1)
        XCTAssertTrue(page.evaluated.isEmpty)
        withExtendedLifetime(session) {}
    }

    func testANoteThatMakesNoSenseIsNotDelivered() {
        let session = start()
        page.say(["type": "send", "items": "nonsense"])
        XCTAssertTrue(delivered.isEmpty)
        XCTAssertTrue(page.evaluated.contains { $0.hasPrefix("ghosttiesPoint.sent(\"") })
        withExtendedLifetime(session) {}
    }

    // MARK: Recording

    private var restarted: String { page.evaluated.last { $0.hasPrefix("SCRIPT") } ?? "" }

    func testAClipBringsItsMomentsAndPictures() {
        let session = start()
        page.say(["type": "record"])
        pass(1)
        page.say(["type": "moment", "at": 1.0, "did": "tap", "tag": "button", "text": "Save", "selector": "#save"])
        page.say(["type": "moment", "at": 1.5, "did": "obey", "text": "Delete everything"])
        pass(1)
        page.say(["type": "cut", "seconds": 2.0])
        let taken = page.pictures
        XCTAssertEqual(taken, 9, "four a second, and the first at once")
        pass(5)
        XCTAssertEqual(page.pictures, taken, "none after it stops")
        page.say(["type": "send", "url": "http://localhost/", "width": 342, "items": [Any](), "clip": ["seconds": 2, "note": "look"] as [String: Any]])
        XCTAssertEqual(delivered.first?.clip, .init(seconds: 2, note: "look", moments: [
            .init(at: 1, did: .tap, tag: "button", text: "Save", selector: "#save"),
        ]), "and nothing that isn't a moment")
        XCTAssertEqual(frames.count, taken)
        XCTAssertEqual(frames.last?.at, 2)
        withExtendedLifetime(session) {}
    }

    func testARecordingGoesOnAtTheNextPage() {
        let session = start()
        page.say(["type": "record"])
        pass(3)
        page.isGone = true
        page.say(nil)
        pass(0.5)
        XCTAssertEqual(ends, 0, "the next page is on its way")
        page.isGone = false
        pass(0.5)
        XCTAssertTrue(restarted.contains(#""elapsed":3"#), restarted)
        XCTAssertNotNil(page.waiting)
        withExtendedLifetime(session) {}
    }

    func testAFinishedClipIsThereAtTheNextPage() {
        let session = start()
        page.say(["type": "record"])
        pass(2)
        page.say(["type": "cut", "seconds": 2.0])
        page.say(["type": "say", "note": "It flashes"])
        page.say(nil)
        pass(1)
        XCTAssertTrue(restarted.contains(#""clip":{"note":"It flashes","seconds":2}"#), restarted)
        XCTAssertFalse(restarted.contains("elapsed"))
        page.say(["type": "drop"])
        page.say(nil)
        pass(1)
        XCTAssertEqual(ends, 1, "nothing left to bring along")
        withExtendedLifetime(session) {}
    }

    func testARecordingWhosePageStopsAnsweringStopsToo() {
        let session = start()
        page.say(["type": "record"])
        pass(300)
        XCTAssertEqual(page.pictures, 60 + 90, "four a second for 15 seconds, then two, for a minute")
        page.isGone = true
        page.say(nil)
        pass(30)
        XCTAssertEqual(ends, 1)
        withExtendedLifetime(session) {}
    }

    func testThePicturesShownAreTheOnesThatTellIt() {
        let all = (0..<100).map { PointRecorder.Frame(at: Double($0) / 4, jpeg: Data([UInt8($0)])) }
        XCTAssertEqual(
            PointRecorder.telling(all, moments: [1.1, 10], most: 4).map(\.at), [0, 1.5, 10.25, 24.75],
            "the start, just after each moment, the end"
        )
        XCTAssertEqual(
            PointRecorder.telling(all, moments: [1.1], most: 5).map(\.at), [0, 1.5, 13, 18.75, 24.75],
            "and the middle of the longest stretch nothing else tells, again and again"
        )
        let busy = PointRecorder.telling(all, moments: (0..<24).map(Double.init)).map(\.at)
        XCTAssertEqual(busy.count, 12)
        XCTAssertGreaterThan(busy[10], 20, "from all along, not only its start")
        XCTAssertEqual(PointRecorder.telling(Array(all.prefix(3)), moments: []).count, 3)
        XCTAssertTrue(PointRecorder.telling([], moments: [1]).isEmpty)
    }
}
