import Testing
@testable import Ghostty

struct BrowserFocusSwapTests {
    @Test func splitInThatDirectionWinsOverTheBrowser() {
        #expect(BrowserFocusSwap.route(direction: .right, hasSplitInDirection: true, browserSide: .right, focus: .terminal) == nil)
    }

    @Test func terminalGoesToBrowserWhenNoSplitThatWay() {
        #expect(BrowserFocusSwap.route(direction: .right, hasSplitInDirection: false, browserSide: .right, focus: .terminal) == .browser)
    }

    @Test func terminalDoesNotGoTheOtherWayFromTheBrowser() {
        #expect(BrowserFocusSwap.route(direction: .left, hasSplitInDirection: false, browserSide: .right, focus: .terminal) == nil)
    }

    @Test func browserGoesBackToTerminalTowardTheTerminal() {
        #expect(BrowserFocusSwap.route(direction: .left, hasSplitInDirection: false, browserSide: .right, focus: .browser) == .terminal)
    }

    @Test func browserIgnoresTheDirectionAwayFromTheTerminal() {
        #expect(BrowserFocusSwap.route(direction: .right, hasSplitInDirection: false, browserSide: .right, focus: .browser) == nil)
    }

    @Test func noBrowserLeavesUpstreamBehaviorUnchanged() {
        for direction in [BrowserFocusSwap.Direction.left, .right] {
            for focus in [BrowserFocusSwap.Focus.terminal, .browser] {
                for split in [true, false] {
                    #expect(BrowserFocusSwap.route(direction: direction, hasSplitInDirection: split, browserSide: nil, focus: focus) == nil)
                }
            }
        }
    }
}
