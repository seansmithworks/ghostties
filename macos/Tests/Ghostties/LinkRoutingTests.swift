import XCTest
@testable import Ghostty

/// A web link clicked in a Ghostties thread goes to the paired browser;
/// everything else keeps the default opener.
final class LinkRoutingTests: XCTestCase {
    private let thread = UUID()

    private func route(_ url: String, kind: Ghostty.Action.OpenURL.Kind = .unknown,
                       available: Bool = true) -> LinkRouting.Route {
        LinkRouting.route(url: url, kind: kind, sessionId: thread, browserAvailable: available)
    }

    func testHttpAndHttpsGoToPairedBrowser() {
        XCTAssertEqual(route("https://example.com/a?b=1"), .paired)
        XCTAssertEqual(route("http://localhost:3000"), .paired)
        XCTAssertEqual(route("HTTPS://example.com"), .paired)
    }

    func testOSC8WebLinkGoesToPairedBrowser() {
        XCTAssertEqual(route("https://example.com", kind: .osc8), .paired)
    }

    func testNoSessionStampKeepsDefault() {
        XCTAssertEqual(LinkRouting.route(url: "https://example.com", kind: .unknown, sessionId: nil, browserAvailable: true), .defaultBrowser)
    }

    func testBrowserUnavailableKeepsDefault() {
        XCTAssertEqual(route("https://example.com", available: false), .defaultBrowser)
    }

    func testNonWebSchemesKeepDefault() {
        XCTAssertEqual(route("mailto:a@example.com"), .defaultBrowser)
        XCTAssertEqual(route("file:///tmp/a.txt"), .defaultBrowser)
        XCTAssertEqual(route("ssh://host"), .defaultBrowser)
        XCTAssertEqual(route("~/notes.txt"), .defaultBrowser)
        XCTAssertEqual(route("/tmp/a.txt"), .defaultBrowser)
    }

    func testMalformedAndUnsafeWebKeepDefault() {
        XCTAssertEqual(route("https:relative"), .defaultBrowser)
        XCTAssertEqual(route("https://exa\u{202E}mple.com"), .defaultBrowser)
        XCTAssertEqual(route(""), .defaultBrowser)
    }

    func testConfigAndHTMLKindsKeepDefault() {
        XCTAssertEqual(route("https://example.com", kind: .text), .defaultBrowser)
        XCTAssertEqual(route("https://example.com", kind: .html), .defaultBrowser)
    }
}
