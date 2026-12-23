import XCTest
@testable import GhosttiesCore

final class SessionCanvasTests: XCTestCase {
    func testAtLeastOneViewIsAlwaysOnTheCanvas() {
        for canvas in SessionCanvas.allCases {
            XCTAssertTrue(canvas.showsTerminal || canvas.showsBrowser)
        }
        XCTAssertTrue(SessionCanvas.both.showsTerminal && SessionCanvas.both.showsBrowser)
    }

    func testTogglingTheBrowserPutsItAwayFromAnySizeAndBringsItBackBeside() {
        XCTAssertEqual(SessionCanvas.both.togglingBrowser, .terminal)
        XCTAssertEqual(SessionCanvas.browser.togglingBrowser, .terminal)
        XCTAssertEqual(SessionCanvas.terminal.togglingBrowser, .both)
    }

    func testTheExpandButtonGoesFullAndBack() {
        XCTAssertEqual(SessionCanvas.both.togglingFullCanvas, .browser)
        XCTAssertEqual(SessionCanvas.browser.togglingFullCanvas, .both)
    }

    func testAnOpenedPageShowsWithoutResizingABrowserThatIsUp() {
        XCTAssertEqual(SessionCanvas.terminal.revealingBrowser, .both)
        XCTAssertEqual(SessionCanvas.both.revealingBrowser, .both)
        XCTAssertEqual(SessionCanvas.browser.revealingBrowser, .browser)
    }

    func testEachThreadKeepsItsOwnCanvasUntilItsBrowserCloses() {
        let (a, b) = (UUID(), UUID())
        var canvases = SessionCanvases()
        XCTAssertEqual(canvases[a], .both, "a new browser starts beside its terminal")

        canvases[a] = .browser
        canvases[b] = .terminal
        XCTAssertEqual(canvases[a], .browser)
        XCTAssertEqual(canvases[b], .terminal)

        canvases.forget(a)
        XCTAssertEqual(canvases[a], .both)
        XCTAssertEqual(canvases[b], .terminal, "another thread's canvas is left alone")
    }
}
