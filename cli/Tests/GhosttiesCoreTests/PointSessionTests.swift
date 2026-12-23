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

        func say(_ message: [String: Any]?) {
            let done = waiting
            waiting = nil
            done?(message.map { ["result": ["value": $0]] })
        }
    }

    private let page = FakePage()
    private var delivered: [PointNote] = []
    private var ends = 0
    private var due: [@MainActor () -> Void] = []

    private func pass(_ turns: Int) {
        for _ in 0..<turns {
            let now = due
            due = []
            now.forEach { $0() }
        }
    }

    private func start(problem: String? = nil) -> PointSession {
        let session = PointSession(
            page: page, script: "SCRIPT", options: .init(dark: true, copies: false),
            deliver: { [weak self] note, done in self?.delivered.append(note); done(problem) },
            onEnd: { [weak self] in self?.ends += 1 },
            later: { [weak self] _, act in self?.due.append(act) }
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
        pass(3)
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
        pass(100)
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
}
