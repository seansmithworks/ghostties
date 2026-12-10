import XCTest
@testable import Ghostty

/// A hovered link is classified into an image, a web page or a local file;
/// a page's `<title>` is read out of the first bytes of its HTML.
final class LinkPreviewTargetTests: XCTestCase {
    private let home = "/Users/fixture"

    private func classify(_ link: String, cwd: String? = "/tmp/project") -> LinkPreviewTarget? {
        LinkPreviewTarget.classify(link, cwd: cwd, home: home)
    }

    // MARK: Classification

    func testWebPage() {
        XCTAssertEqual(classify("https://example.com/docs"), .web(URL(string: "https://example.com/docs")!))
        XCTAssertEqual(classify("http://example.com"), .web(URL(string: "http://example.com")!))
    }

    func testRemoteImageByExtension() {
        for ext in ["png", "jpg", "jpeg", "gif", "webp", "heic", "PNG"] {
            let link = "https://example.com/a/pic.\(ext)?v=2"
            XCTAssertEqual(classify(link), .image(URL(string: link)!), ext)
        }
    }

    func testImageWordInPathIsStillAPage() {
        XCTAssertEqual(classify("https://example.com/png"), .web(URL(string: "https://example.com/png")!))
    }

    func testAbsoluteImagePath() {
        XCTAssertEqual(classify("/tmp/shot.png"), .image(URL(fileURLWithPath: "/tmp/shot.png")))
    }

    func testFileURL() {
        XCTAssertEqual(classify("file:///tmp/shot.jpeg"), .image(URL(fileURLWithPath: "/tmp/shot.jpeg")))
        XCTAssertEqual(classify("file:///tmp/notes.md"), .file(URL(fileURLWithPath: "/tmp/notes.md")))
    }

    func testTildePath() {
        XCTAssertEqual(classify("~/Desktop/a.gif"), .image(URL(fileURLWithPath: "/Users/fixture/Desktop/a.gif")))
    }

    func testRelativePathResolvesAgainstPwd() {
        XCTAssertEqual(classify("src/main.swift"), .file(URL(fileURLWithPath: "/tmp/project/src/main.swift")))
        XCTAssertEqual(classify("./out/a.webp"), .image(URL(fileURLWithPath: "/tmp/project/out/a.webp")))
        XCTAssertEqual(classify("../other/README.md"), .file(URL(fileURLWithPath: "/tmp/other/README.md")))
    }

    func testRelativePathWithoutPwdHasNoPreview() {
        XCTAssertNil(classify("src/main.swift", cwd: nil))
    }

    func testLineAndColumnSuffixDropped() {
        XCTAssertEqual(classify("src/main.swift:12:4"), .file(URL(fileURLWithPath: "/tmp/project/src/main.swift")))
        XCTAssertEqual(classify("notes.md:7"), .file(URL(fileURLWithPath: "/tmp/project/notes.md")))
    }

    func testOtherSchemesHaveNoPreview() {
        XCTAssertNil(classify("mailto:someone@example.com"))
        XCTAssertNil(classify("ssh://example.com"))
        XCTAssertNil(classify("tel:5551234"))
        XCTAssertNil(classify("magnet:?xt=urn:btih:abc"))
    }

    func testEmptyHasNoPreview() {
        XCTAssertNil(classify(""))
        XCTAssertNil(classify("   "))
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
