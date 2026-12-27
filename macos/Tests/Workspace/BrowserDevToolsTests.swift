import AppKit
import XCTest
@testable import Ghostty

/// A page's developer tools, opened for real: CEF kills the whole process if
/// they are asked for in a way it can't host, so opening them at all is most
/// of the test. If CEF cannot initialize, this FAILS rather than skipping.
@MainActor
final class BrowserDevToolsTests: XCTestCase {
    private final class CreateWaiter: NSObject, CEFBrowserViewDelegate {
        var created = false
        var closeRequests = 0
        func browserViewDidCreate(_ view: CEFBrowserView) { created = true }
        func browserViewDidRequestClose(_ view: CEFBrowserView) { closeRequests += 1 }
    }

    private func pump(_ seconds: TimeInterval, until done: () -> Bool = { false }) {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() && Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
    }

    private var toolsWindows: [NSWindow] { NSApp.windows.filter { $0.isVisible && $0.title.hasPrefix("DevTools") } }

    func testDeveloperToolsOpenCloseReopenAndGoWithTheirPage() {
        CEFBridgeManager.initializeIfNeeded()
        guard CEFBridgeManager.isInitialized else {
            return XCTFail("CEF did not initialize; developer tools cannot be opened (this must fail, not skip)")
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let waiter = CreateWaiter()
        let view = CEFBrowserView(frame: NSRect(x: 0, y: 0, width: 640, height: 480), url: "about:blank")
        view.delegate = waiter
        window.contentView?.addSubview(view)
        window.orderBack(nil)
        defer { window.close() }
        pump(20) { waiter.created }
        XCTAssertTrue(waiter.created, "the page was never created")
        XCTAssertFalse(view.isDevToolsOpen)

        view.showDevTools()
        pump(20) { !toolsWindows.isEmpty }
        XCTAssertTrue(view.isDevToolsOpen)
        XCTAssertEqual(toolsWindows.count, 1, "in a window of their own")

        view.closeDevTools()
        pump(10) { !view.isDevToolsOpen && toolsWindows.isEmpty }
        XCTAssertFalse(view.isDevToolsOpen)
        XCTAssertEqual(waiter.closeRequests, 0, "closing the tools is not closing the page")
        XCTAssertNotNil(view.window, "and the page stays")

        view.showDevTools()
        pump(20) { !toolsWindows.isEmpty }
        // The window's own close button.
        toolsWindows.first?.performClose(nil)
        pump(10) { !view.isDevToolsOpen }
        XCTAssertFalse(view.isDevToolsOpen, "closed from their own window, they are known to be closed")

        view.showDevTools()
        pump(20) { !toolsWindows.isEmpty }
        XCTAssertEqual(toolsWindows.count, 1, "so they open again")

        // As quitting does: they are gone when it returns, or CEF can't shut down.
        XCTAssertTrue(CEFBrowserView.closeAllDevTools())
        XCTAssertFalse(view.isDevToolsOpen)
        XCTAssertTrue(toolsWindows.isEmpty)
        XCTAssertNotNil(view.window, "and the page stays")

        // And with them still opening.
        view.showDevTools()
        XCTAssertTrue(CEFBrowserView.closeAllDevTools())
        pump(3)
        XCTAssertFalse(view.isDevToolsOpen)
        XCTAssertTrue(toolsWindows.isEmpty, "none arrives later")

        view.showDevTools()
        pump(20) { !toolsWindows.isEmpty }
        view.closeBrowser()
        pump(10) { toolsWindows.isEmpty && view.superview == nil }
        XCTAssertTrue(toolsWindows.isEmpty, "the tools go with their page")
    }

    func testTheButtonSaysWhatItIs() {
        XCTAssertEqual(BrowserNavigationBar(frame: .zero).devToolsButton.toolTip, "Developer Tools")
    }
}
