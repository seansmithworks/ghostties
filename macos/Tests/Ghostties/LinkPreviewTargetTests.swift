import XCTest
@testable import Ghostty

/// A link under the pointer becomes an image, a web page or a local file,
/// resolved the way a click resolves it; a page's `<title>` is read out of
/// the first bytes of its HTML.
final class LinkPreviewTargetTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LinkPreviewTargetTests-\(UUID().uuidString)")
            .standardizedFileURL
        for name in ["shots/graph-1440-light.png", "shots/pic.JPG", "notes.md"] {
            let url = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
        }
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    private func resolve(_ link: String, allowWeb: Bool = false, pwd: String? = nil) -> LinkPreviewTarget? {
        LinkPreviewTarget.resolve(link, pwd: pwd ?? root.path, allowWeb: allowWeb)
    }

    private func file(_ name: String) -> URL {
        URL(fileURLWithPath: root.appendingPathComponent(name).path)
    }

    // MARK: Resolution

    func testRelativeImagePathResolvesAgainstPwd() {
        XCTAssertEqual(resolve("shots/graph-1440-light.png"), .image(file("shots/graph-1440-light.png")))
        XCTAssertEqual(resolve("./shots/pic.JPG"), .image(file("shots/pic.JPG")))
    }

    func testAbsolutePathAndFileURI() {
        let image = file("shots/graph-1440-light.png")
        XCTAssertEqual(resolve(image.path), .image(image))
        XCTAssertEqual(resolve(image.absoluteString, pwd: "/"), .image(image))
    }

    func testLineSuffixDropped() {
        XCTAssertEqual(resolve("notes.md:12:4"), .file(file("notes.md")))
    }

    func testNonexistentPathHasNoPreview() {
        XCTAssertNil(resolve("shots/missing.png"))
        XCTAssertNil(resolve("file:///nonexistent/shot.png"))
    }

    func testWebLinkNeedsCommand() {
        for link in ["https://example.com/docs", "https://example.com/a/pic.png?v=2"] {
            XCTAssertNil(resolve(link), link)
        }
        XCTAssertEqual(
            resolve("https://example.com/docs", allowWeb: true),
            .web(URL(string: "https://example.com/docs")!))
        XCTAssertEqual(
            resolve("https://example.com/a/pic.png?v=2", allowWeb: true),
            .image(URL(string: "https://example.com/a/pic.png?v=2")!))
    }

    func testOtherSchemesHaveNoPreview() {
        for link in ["mailto:someone@example.com", "ssh://example.com", "tel:5551234", "", "   "] {
            XCTAssertNil(resolve(link, allowWeb: true), link)
        }
    }

    // MARK: Open

    func testOpenInAThreadGoesToItsBrowser() throws {
        let thread = UUID()
        let numbered = try XCTUnwrap(resolve("shots/pic.JPG:12"))
        func destination(_ target: LinkPreviewTarget, _ modifiers: NSEvent.ModifierFlags = []) -> LinkPreviewTarget.Destination {
            target.destination(modifiers: modifiers, sessionId: thread, canOpen: { $0 == thread })
        }
        let path = file("shots/pic.JPG").path
        XCTAssertEqual(destination(numbered), .browser(.init(target: .path(path), placement: .foreground), sessionId: thread))
        XCTAssertEqual(
            destination(numbered, .command),
            .browser(.init(target: .path(path), placement: .background), sessionId: thread))
        // The click on the link itself lands in the same place.
        for modifiers: NSEvent.ModifierFlags in [[], .command] {
            let click = try XCTUnwrap(LinkRouting.route(
                link: "shots/pic.JPG:12", modifiers: modifiers, sessionId: thread,
                browserAvailable: true, pwd: root.path))
            XCTAssertEqual(destination(numbered, modifiers), .browser(click, sessionId: thread))
        }
        XCTAssertEqual(
            destination(.web(URL(string: "https://example.com/docs")!)),
            .browser(.init(target: .url("https://example.com/docs"), placement: .foreground), sessionId: thread))
    }

    func testOpenOutsideAThreadIsTheTerminalsAndOpensTheRealFile() throws {
        let numbered = try XCTUnwrap(resolve("shots/pic.JPG:12:4"))
        let expected = LinkPreviewTarget.Destination.terminal(url: file("shots/pic.JPG").absoluteString)
        XCTAssertEqual(numbered.destination(modifiers: [], sessionId: nil, canOpen: { _ in true }), expected)
        XCTAssertEqual(numbered.destination(modifiers: [], sessionId: UUID(), canOpen: { _ in false }), expected)
    }

    // MARK: Title extraction

    func testTitle() {
        XCTAssertEqual(HTMLTitle.extract(from: "<html><head><title>Example Domain</title></head>"), "Example Domain")
    }

    func testTitleIsCaseInsensitiveAndAllowsAttributes() {
        XCTAssertEqual(HTMLTitle.extract(from: #"<TITLE data-rh="true">Docs</TITLE>"#), "Docs")
    }

    func testTitleWhitespaceCollapses() {
        XCTAssertEqual(HTMLTitle.extract(from: "<title>\n   Two\n\t  Lines  \n</title>"), "Two Lines")
    }

    func testTitleEntitiesDecode() {
        XCTAssertEqual(
            HTMLTitle.extract(from: "<title>Tom &amp; Jerry &#8212; &#x27;Ep 1&#39; &lt;HD&gt;</title>"),
            "Tom & Jerry \u{2014} 'Ep 1' <HD>"
        )
    }

    func testUnknownEntityIsKept() {
        XCTAssertEqual(HTMLTitle.extract(from: "<title>A &bogus; B</title>"), "A &bogus; B")
    }

    func testMissingOrBlankTitleIsNil() {
        XCTAssertNil(HTMLTitle.extract(from: "<html><body>no title</body></html>"))
        XCTAssertNil(HTMLTitle.extract(from: "<title>   </title>"))
        // Cut off at the byte cap before the closing tag.
        XCTAssertNil(HTMLTitle.extract(from: "<title>Half a ti"))
    }

    func testFirstTitleWins() {
        XCTAssertEqual(HTMLTitle.extract(from: "<title>Page</title><svg><title>Icon</title></svg>"), "Page")
    }
}
