import AppKit
import Foundation
import Testing
@testable import Ghostty

/// Regression: CEF keeps a bare pointer to the view it was asked to put a page
/// in, and adds the page's view inside it when the page arrives. A view let go
/// before then was messaged after it was freed.
///
/// Hosted: needs a live CEF. If CEF cannot initialize, or refuses to create,
/// this FAILS rather than skipping. Never run it under Sean's Dev bundle id.
@Suite(.serialized)
@MainActor
struct BrowserPendingCloseTests {
    /// Suspends, never spins a run loop: a test on the main actor is itself a
    /// main-queue job, and a run loop nested in one runs no other, so the work
    /// that lets a view go would wait for the test to end.
    private func pump(until done: () -> Bool, timeout: TimeInterval) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !done() && Date() < deadline {
            try? await _Concurrency.Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// A tab closed before its page exists must not report that it failed.
    @Test func closingBeforeThePageExistsStopsTheCouldNotStartTimer() async {
        CEFBridgeManager.initializeIfNeeded()
        guard CEFBridgeManager.isInitialized else {
            Issue.record("CEF did not initialize (this must fail, not skip)")
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = CEFBrowserView(frame: NSRect(x: 0, y: 0, width: 640, height: 480), url: "about:blank")
        window.contentView = view
        #expect(view.isAwaitingCreationReport, "no page was asked for")

        view.closeBrowser()

        #expect(!view.isAwaitingCreationReport)
        await pump(until: { CEFBrowserView.pagesAwaitingCreation == 0 }, timeout: 20)
        #expect(CEFBrowserView.pagesAwaitingCreation == 0, "the page never arrived, so nothing was checked")
        #expect(!view.creationFailed)
        window.contentView = nil
        window.close()
    }

    /// Dropped as it is, closed first, and closed twice, over and over.
    @Test func aViewLetGoBeforeItsPageExistsIsKeptUntilThePageArrives() async {
        CEFBridgeManager.initializeIfNeeded()
        guard CEFBridgeManager.isInitialized else {
            Issue.record("CEF did not initialize (this must fail, not skip)")
            return
        }

        for round in 0..<30 {
            weak var dropped: CEFBrowserView?
            var attempts = 0
            autoreleasepool {
                let window = NSWindow(
                    contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
                    styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                let view = CEFBrowserView(frame: NSRect(x: 0, y: 0, width: 640, height: 480), url: "about:blank")
                window.contentView = view
                attempts = view.creationAttemptCount
                for _ in 0..<(round % 3) { view.closeBrowser() }
                dropped = view
                window.contentView = nil
                window.close()
            }
            guard attempts == 1 else {
                Issue.record("round \(round): no page was asked for, so nothing was exercised")
                return
            }
            #expect(dropped != nil, "round \(round): freed while CEF still held it")
            // Gone once the page has arrived and been closed: kept, not leaked.
            await pump(until: { dropped == nil }, timeout: 20)
            #expect(dropped == nil, "round \(round): never let go")
        }
        #expect(CEFBrowserView.pagesAwaitingCreation == 0)
    }
}
