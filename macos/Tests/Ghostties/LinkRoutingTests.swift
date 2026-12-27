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

    // MARK: What the browser can show

    private func write(_ name: String, _ contents: Data = Data("x = 1\n".utf8)) {
        FileManager.default.createFile(atPath: dir + "/" + name, contents: contents)
    }

    func testSourceFilesImagesAndHtmlAreClaimed() {
        for name in ["main.swift", "Makefile", "photo.png", "page.html"] {
            write(name)
            XCTAssertEqual(route(name)?.target, file(name), name)
        }
    }

    func testHiddenFilesStayTheTerminals() throws {
        for name in [".gitignore", ".env"] {
            write(name)
            XCTAssertNil(route("./" + name), name)
            XCTAssertNil(route(dir + "/" + name, .command), name)
        }
        try FileManager.default.createSymbolicLink(atPath: dir + "/env", withDestinationPath: dir + "/.env")
        XCTAssertNil(route("env"), "a link to a hidden file is refused by the server")
    }

    func testBinariesAndArchivesStayTheTerminals() {
        write("tool", Data([0xCF, 0xFA, 0xED, 0xFE, 0x0C, 0x00, 0x00, 0x01]))
        write("a.zip", Data([0x50, 0x4B, 0x03, 0x04, 0x14, 0x00, 0x00, 0x00]))
        write("a.gz", Data([0x1F, 0x8B, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00]))
        write("font.woff2")
        for name in ["./tool", "a.zip", "a.gz", "font.woff2"] {
            XCTAssertNil(route(name), name)
        }
    }

    func testALargeTextFileStaysTheTerminals() {
        write("huge.log", Data(repeating: UInt8(ascii: "a"), count: LocalContentServer.maxClickableTextBytes + 1))
        XCTAssertNil(route("huge.log"))
    }

    private func makeFile(_ relative: String) throws {
        let parent = (dir + "/" + relative as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        write(relative)
    }

    func testHiddenFoldersInAProjectStillOpen() throws {
        for name in [".claude/worktrees/x/README.md", ".github/workflows/ci.yml"] {
            try makeFile(name)
            XCTAssertEqual(route(name)?.target, file(name), name)
        }
    }

    /// `dir` stands in for the home folder.
    func testSecretsInHomesHiddenFoldersStayTheTerminals() throws {
        for name in [".ssh/id_rsa", ".aws/credentials", ".config/gh/hosts.yml"] {
            try makeFile(name)
            let path = dir + "/" + name
            let top = dir + "/" + name.prefix { $0 != "/" }
            XCTAssertFalse(LocalContentServer.canShow(path, pwd: dir, home: dir), name)
            XCTAssertFalse(LocalContentServer.canShow(path, pwd: nil, home: dir), name)
            XCTAssertTrue(LocalContentServer.canShow(path, pwd: top, home: dir), "thread inside: " + name)
        }
        XCTAssertFalse(LocalContentServer.canShow(dir + "/.ssh/id_rsa", pwd: dir + "/.aws", home: dir))
        try FileManager.default.createSymbolicLink(atPath: dir + "/keys", withDestinationPath: dir + "/.ssh")
        XCTAssertFalse(LocalContentServer.canShow(dir + "/keys/id_rsa", pwd: dir, home: dir), "a link into ~/.ssh")
    }

    func testListedTypesInHomesHiddenFoldersStillOpen() throws {
        for name in [".claude/settings.json", ".claude/plans/plan.md", ".claude/plans/plan.html",
                     ".ghostties-evidence/shot.png", ".ghostties-evidence/report.pdf"] {
            try makeFile(name)
            XCTAssertTrue(LocalContentServer.canShow(dir + "/" + name, pwd: dir, home: dir), name)
        }
        XCTAssertTrue(LocalContentServer.canShow(dir + "/.claude", pwd: dir, home: dir), "the folder itself")
        try makeFile(".claude/.env")
        XCTAssertFalse(LocalContentServer.canShow(dir + "/.claude/.env", pwd: dir, home: dir))
    }

    func testAFileThatIsNotHereIsJudgedByNameAlone() {
        let binary = Data([0x00, 0x01])
        write("code.swift", binary)
        write("Notes")
        write("a.zip", binary)
        let unread: (URL) -> Bool = { _ in false }
        XCTAssertTrue(LocalContentServer.canShow(dir + "/code.swift", mayRead: unread))
        XCTAssertFalse(LocalContentServer.canShow(dir + "/Notes", mayRead: unread))
        XCTAssertFalse(LocalContentServer.canShow(dir + "/a.zip", mayRead: unread))
    }

    func testTextInOtherEncodingsIsClaimed() {
        write("wide.log", Data([0xFF, 0xFE, 0x68, 0x00, 0x69, 0x00]))
        write("latin.log", Data([0x63, 0x61, 0x66, 0xE9]))
        XCTAssertEqual(route("wide.log")?.target, file("wide.log"))
        XCTAssertEqual(route("latin.log")?.target, file("latin.log"))
    }

    func testPipesAndLinksOutOfTheFolderStayTheTerminals() throws {
        XCTAssertEqual(mkfifo(dir + "/pipe.log", 0o600), 0)
        XCTAssertNil(route("pipe.log"))
        try FileManager.default.createSymbolicLink(atPath: dir + "/docs/out.txt", withDestinationPath: dir + "/notes.txt")
        XCTAssertNil(route("docs/out.txt"))
    }

    // MARK: Fallbacks

    func testNoSessionStampStaysTheTerminals() {
        XCTAssertNil(LinkRouting.route(link: "https://example.com", modifiers: [], sessionId: nil, browserAvailable: true, pwd: dir))
    }

    func testBrowserUnavailableStaysTheTerminals() {
        XCTAssertNil(route("https://example.com", available: false))
        XCTAssertNil(route("shot.png", .command, available: false))
    }

    // MARK: Cmd-click on a file the browser can't show

    private func terminalOpen(_ link: String, _ modifiers: NSEvent.ModifierFlags = .command) -> String? {
        LinkRouting.terminalOpen(link: link, modifiers: modifiers, sessionId: thread, browserAvailable: true, pwd: dir)
    }

    func testCmdClickOnAFileTheBrowserCannotShowIsTheTerminalsOpen() {
        write("a.zip", Data([0x00, 0x01]))
        write(".env")
        XCTAssertEqual(terminalOpen("a.zip"), dir + "/a.zip")
        XCTAssertEqual(terminalOpen("./a.zip:3"), dir + "/a.zip")
        XCTAssertEqual(terminalOpen(".env"), dir + "/.env")
        let url = URL(fileURLWithPath: dir + "/a.zip").absoluteString
        XCTAssertEqual(terminalOpen(url), url)
    }

    func testEveryOtherClickIsNotTheTerminalsOpen() {
        write("a.zip", Data([0x00, 0x01]))
        for modifiers: NSEvent.ModifierFlags in [[], .shift, .option, .control, [.command, .shift]] {
            XCTAssertNil(terminalOpen("a.zip", modifiers), "\(modifiers.rawValue)")
        }
        for link in ["notes.txt", "docs/foo/", "https://example.com/a.zip", "mailto:a@example.com", "missing.zip"] {
            XCTAssertNil(terminalOpen(link), link)
        }
        XCTAssertNil(LinkRouting.terminalOpen(link: "a.zip", modifiers: .command, sessionId: nil, browserAvailable: true, pwd: dir))
        XCTAssertNil(LinkRouting.terminalOpen(link: "a.zip", modifiers: .command, sessionId: thread, browserAvailable: false, pwd: dir))
    }

    /// The terminal's check allows a `.fileloc`, which can point at an app.
    func testAFilelocIsNotHandedToTheTerminalsOpen() throws {
        write("app.fileloc", Data([0x00, 0x01]))
        try FileManager.default.createSymbolicLink(atPath: dir + "/link", withDestinationPath: dir + "/app.fileloc")
        XCTAssertNil(terminalOpen("./app.fileloc"))
        XCTAssertNil(terminalOpen("./link"))
    }

    /// The hand-off reaches the terminal's safety check, which refuses these.
    @MainActor
    func testTheTerminalsOpenStillRefusesWhatCouldRunCode() throws {
        for (name, executable) in [("run.command", false), ("tool.jar", false), ("x.pkg", false), ("binary", true)] {
            write(name, Data([0x00, 0x01]))
            if executable {
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir + "/" + name)
            }
            let text = try XCTUnwrap(terminalOpen("./" + name), name)
            XCTAssertEqual(UntrustedURL(Ghostty.App.untrustedTarget(text)).decision, .deny(.unsafeFile), name)
        }
    }
}
