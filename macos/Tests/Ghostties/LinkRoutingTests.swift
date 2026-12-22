import AppKit
import XCTest
@testable import Ghostty

/// A link clicked in a Ghostties thread opens in the paired browser: a plain
/// click in front, Cmd-click in a background tab. Web links, and files and
/// folders that exist; everything else stays the terminal's click.
final class LinkRoutingTests: XCTestCase {
    private let thread = UUID()
    private var dir: String!

    override func setUpWithError() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("LinkRoutingTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url.appendingPathComponent("docs/foo"), withIntermediateDirectories: true)
        for file in ["docs/foo/index.html", "build_sn.py", "shot.png", "notes.txt", "with space.md"] {
            FileManager.default.createFile(atPath: url.appendingPathComponent(file).path, contents: Data("x".utf8))
        }
        dir = url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: dir)
    }

    private func route(_ link: String, _ modifiers: NSEvent.ModifierFlags = [],
                       sessionId: UUID? = nil, available: Bool = true) -> LinkRouting.Open? {
        LinkRouting.route(link: link, modifiers: modifiers, sessionId: sessionId ?? thread,
                          browserAvailable: available, pwd: dir)
    }

    private func file(_ relative: String) -> AgentBrowserTarget { .path(dir + "/" + relative) }

    // MARK: Placement

    func testPlainClickOpensInFront() {
        XCTAssertEqual(route("https://example.com/a?b=1"), .init(target: .url("https://example.com/a?b=1"), placement: .foreground))
    }

    func testCmdClickOpensBehind() {
        XCTAssertEqual(route("https://example.com", .command), .init(target: .url("https://example.com"), placement: .background))
    }

    func testOtherModifiersStayTheTerminals() {
        XCTAssertNil(route("https://example.com", .shift))
        XCTAssertNil(route("https://example.com", .option))
        XCTAssertNil(route("https://example.com", .control))
        XCTAssertNil(route("https://example.com", [.command, .shift]))
    }

    func testCapsLockAndDeviceBitsDoNotCount() {
        XCTAssertEqual(route("https://example.com", .capsLock)?.placement, .foreground)
        XCTAssertEqual(route("https://example.com", [.command, .capsLock])?.placement, .background)
    }

    // MARK: Web links

    func testWebLinks() {
        XCTAssertEqual(route("http://localhost:3000")?.target, .url("http://localhost:3000"))
        XCTAssertEqual(route("HTTPS://example.com")?.target, .url("HTTPS://example.com"))
    }

    func testMalformedAndUnsafeWebStayTheTerminals() {
        XCTAssertNil(route("https:relative"))
        XCTAssertNil(route("https://exa\u{202E}mple.com"))
        XCTAssertNil(route(""))
    }

    func testNonWebSchemesStayTheTerminals() {
        XCTAssertNil(route("mailto:a@example.com"))
        XCTAssertNil(route("ssh://host"))
        XCTAssertNil(route("ftp://example.com/a"))
    }

    // MARK: Files

    func testRelativePathsResolveAgainstPwd() {
        XCTAssertEqual(route("docs/foo/index.html")?.target, file("docs/foo/index.html"))
        XCTAssertEqual(route("./docs/foo/index.html")?.target, file("docs/foo/index.html"))
        XCTAssertEqual(route("docs/foo/../foo/index.html")?.target, file("docs/foo/index.html"))
    }

    func testLineAndColumnSuffixesComeOff() {
        XCTAssertEqual(route("build_sn.py:561")?.target, file("build_sn.py"))
        XCTAssertEqual(route("build_sn.py:561:12")?.target, file("build_sn.py"))
        XCTAssertEqual(route("docs/foo/index.html:3")?.target, file("docs/foo/index.html"))
    }

    func testImagesHtmlAndTextAllOpen() {
        XCTAssertEqual(route("shot.png")?.target, file("shot.png"))
        XCTAssertEqual(route("notes.txt", .command), .init(target: file("notes.txt"), placement: .background))
        XCTAssertEqual(route("with space.md")?.target, file("with space.md"))
    }

    func testAbsoluteAndFileURLs() {
        XCTAssertEqual(route(dir + "/shot.png")?.target, file("shot.png"))
        XCTAssertEqual(route(URL(fileURLWithPath: dir + "/with space.md").absoluteString)?.target, file("with space.md"))
        XCTAssertNil(route("file://otherhost" + dir + "/shot.png"))
    }

    func testFoldersOpenOnlyAsPaths() {
        XCTAssertEqual(route("docs/foo/")?.target, file("docs/foo"))
        XCTAssertNil(route("docs"), "a bare word naming a folder stays the terminal's")
    }

    func testMissingFilesStayTheTerminals() {
        XCTAssertNil(route("docs/missing.html"))
        XCTAssertNil(route("missing.py:12"))
        XCTAssertNil(route("/definitely/not/here.png"))
    }

    func testRelativePathWithoutPwdStaysTheTerminals() {
        XCTAssertNil(LinkRouting.route(link: "shot.png", modifiers: [], sessionId: thread, browserAvailable: true, pwd: nil))
        XCTAssertNil(LinkRouting.route(link: "shot.png", modifiers: [], sessionId: thread, browserAvailable: true, pwd: "relative/dir"))
    }

    // MARK: Fallbacks

    func testNoSessionStampStaysTheTerminals() {
        XCTAssertNil(LinkRouting.route(link: "https://example.com", modifiers: [], sessionId: nil, browserAvailable: true, pwd: dir))
    }

    func testBrowserUnavailableStaysTheTerminals() {
        XCTAssertNil(route("https://example.com", available: false))
        XCTAssertNil(route("shot.png", .command, available: false))
    }
}
