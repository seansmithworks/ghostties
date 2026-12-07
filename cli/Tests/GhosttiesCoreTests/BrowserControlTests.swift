import XCTest
@testable import GhosttiesCore

/// `gt browser open` talks to the app over HTTP; the app side is covered by
/// the macOS suite and the E2E script. These cover everything the CLI decides
/// on its own: what the argument means, whether there is an app to ask, the
/// request it builds, how it reports the app's answer, and the fallback to the
/// default browser.
final class BrowserControlTests: XCTestCase {
    private let debugEnv = [
        "GHOSTTIES_CDP_ENDPOINT": "http://127.0.0.1:5555",
        "GHOSTTIES_BROWSER_TOKEN": "tok",
        "GHOSTTIES_SESSION_ID": "11111111-2222-3333-4444-555555555555",
    ]
    private let releaseEnv = [
        "GHOSTTIES_OPEN_ENDPOINT": "http://127.0.0.1:6666",
        "GHOSTTIES_OPEN_TOKEN": "rtok",
        "GHOSTTIES_SESSION_ID": "11111111-2222-3333-4444-555555555555",
    ]

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("gt-browser-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: scratch)
    }

    private func makeFile(_ name: String, in directory: URL? = nil) throws -> String {
        let url = (directory ?? scratch).appendingPathComponent(name)
        try Data("x".utf8).write(to: url)
        return url.path
    }

    private func makeDirectory(_ name: String) throws -> URL {
        let url = scratch.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: connection

    func testDebugVariablesGiveTheGateway() throws {
        let connection = try XCTUnwrap(BrowserControl.connection(from: debugEnv))
        XCTAssertEqual(connection.flavor, .debugGateway)
        XCTAssertEqual(connection.endpoint, "http://127.0.0.1:5555")
    }

    func testReleaseVariablesGiveTheOpenEndpoint() throws {
        let connection = try XCTUnwrap(BrowserControl.connection(from: releaseEnv))
        XCTAssertEqual(connection.flavor, .release)
        XCTAssertEqual(connection.endpoint, "http://127.0.0.1:6666")
        XCTAssertEqual(connection.token, "rtok")
    }

    func testTheGatewayWinsWhenBothAreSet() throws {
        let connection = try XCTUnwrap(BrowserControl.connection(from: debugEnv.merging(releaseEnv) { a, _ in a }))
        XCTAssertEqual(connection.flavor, .debugGateway)
    }

    func testNoSessionOrHalfAPairMeansNoConnection() {
        for env in [debugEnv, releaseEnv] {
            for missing in env.keys {
                var partial = env
                partial.removeValue(forKey: missing)
                XCTAssertNil(BrowserControl.connection(from: partial), "connected without \(missing)")
            }
        }
        XCTAssertNil(BrowserControl.connection(from: [:]))
    }

    func testEmptyValuesCountAsMissing() {
        var env = releaseEnv
        env["GHOSTTIES_OPEN_TOKEN"] = ""
        XCTAssertNil(BrowserControl.connection(from: env))
    }

    // MARK: resolving the argument

    func testURLsPassThroughUntouched() throws {
        for url in ["http://127.0.0.1:4173/quiz.html", "https://example.com/a?b=1", "about:blank", "HTTP://X.test"] {
            XCTAssertEqual(try BrowserControl.resolve(url, currentDirectory: scratch.path), .url(url))
        }
    }

    func testAnAbsolutePathResolvesToItself() throws {
        let file = try makeFile("quiz.html")
        XCTAssertEqual(try BrowserControl.resolve(file, currentDirectory: "/"), .path(file))
    }

    func testARelativePathResolvesAgainstTheCallersFolder() throws {
        let file = try makeFile("quiz.html")
        XCTAssertEqual(try BrowserControl.resolve("quiz.html", currentDirectory: scratch.path), .path(file))
        _ = try makeDirectory("sub")
        XCTAssertEqual(try BrowserControl.resolve("./sub/../quiz.html", currentDirectory: scratch.path), .path(file))
    }

    func testAFolderResolvesToItsPath() throws {
        let folder = try makeDirectory("site")
        XCTAssertEqual(try BrowserControl.resolve("site", currentDirectory: scratch.path), .path(folder.path))
    }

    func testAMissingPathIsAClearNonZeroError() {
        XCTAssertThrowsError(try BrowserControl.resolve("nope.html", currentDirectory: scratch.path)) { error in
            XCTAssertEqual((error as? CLIError)?.errorDescription, "error: no such file or directory: \(scratch.path)/nope.html")
            XCTAssertEqual((error as? CLIError)?.exitCode, 2)
        }
    }

    func testABareDomainBecomesHTTPS() throws {
        XCTAssertEqual(try BrowserControl.resolve("seansmith.works", currentDirectory: scratch.path), .url("https://seansmith.works"))
    }

    func testABareDomainKeepsItsPathAndQuery() throws {
        XCTAssertEqual(try BrowserControl.resolve("seansmith.works/about", currentDirectory: scratch.path), .url("https://seansmith.works/about"))
        XCTAssertEqual(try BrowserControl.resolve("example.com:8443/a?b=1", currentDirectory: scratch.path), .url("https://example.com:8443/a?b=1"))
    }

    func testLoopbackHostsGetHTTP() throws {
        for (arg, url) in [
            ("localhost:3000", "http://localhost:3000"),
            ("127.0.0.1:4173/quiz.html", "http://127.0.0.1:4173/quiz.html"),
            ("[::1]:8080", "http://[::1]:8080"),
            ("0.0.0.0:80", "http://0.0.0.0:80"),
        ] {
            XCTAssertEqual(try BrowserControl.resolve(arg, currentDirectory: scratch.path), .url(url))
        }
    }

    func testAnIPAddressThatIsNotLoopbackGetsHTTPS() throws {
        XCTAssertEqual(try BrowserControl.resolve("192.168.1.5:8080", currentDirectory: scratch.path), .url("https://192.168.1.5:8080"))
    }

    func testAFileNamedLikeADomainWinsOverTheURL() throws {
        let file = try makeFile("seansmith.works")
        XCTAssertEqual(try BrowserControl.resolve("seansmith.works", currentDirectory: scratch.path), .path(file))
    }

    func testRelativeAndHomePathsStayPaths() throws {
        let docs = try makeDirectory("docs")
        let file = try makeFile("x.png", in: docs)
        XCTAssertEqual(try BrowserControl.resolve("docs/x.png", currentDirectory: scratch.path), .path(file))
        let home = NSHomeDirectory()
        let inHome = FileManager.default.temporaryDirectory.appendingPathComponent("gt-home-\(UUID().uuidString).png")
        try Data("x".utf8).write(to: inHome)
        defer { try? FileManager.default.removeItem(at: inHome) }
        if inHome.path.hasPrefix(home + "/") {
            let tilde = "~" + inHome.path.dropFirst(home.count)
            XCTAssertEqual(try BrowserControl.resolve(tilde, currentDirectory: "/"), .path(inHome.path))
        }
    }

    func testMissingPathsThatLookLikePathsStillError() {
        for arg in ["docs/qa/x.png", "~/gt-nope-x.png", "./a.b.com", "../seansmith.works", "foo", "foo.x", "a b.com", "foo.123", "report.html", "shot.png"] {
            XCTAssertThrowsError(try BrowserControl.resolve(arg, currentDirectory: scratch.path), arg) { error in
                XCTAssertTrue((error as? CLIError)?.errorDescription?.hasPrefix("error: no such file or directory: ") == true, arg)
            }
        }
    }

    func testAFileURLIsNotAPath() {
        XCTAssertThrowsError(try BrowserControl.resolve("file:///etc/passwd", currentDirectory: scratch.path)) { error in
            XCTAssertTrue((error as? CLIError)?.errorDescription?.contains("only http, https and about: URLs") == true)
        }
    }

    // MARK: request

    func testURLRequestShape() throws {
        let connection = try XCTUnwrap(BrowserControl.connection(from: debugEnv))
        let request = try BrowserControl.openRequest(for: connection, target: .url("http://127.0.0.1:9/a?b=1"))

        XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:5555/ghostties/browser/open")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
        XCTAssertEqual(request.timeoutInterval, 20)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: String])
        XCTAssertEqual(json, ["sessionId": "11111111-2222-3333-4444-555555555555", "url": "http://127.0.0.1:9/a?b=1"])
    }

    func testPathRequestCarriesThePathNotAURL() throws {
        let connection = try XCTUnwrap(BrowserControl.connection(from: releaseEnv))
        let request = try BrowserControl.openRequest(for: connection, target: .path("/Users/me/site/quiz.html"))

        XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:6666/ghostties/browser/open")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer rtok")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: String])
        XCTAssertEqual(json, ["sessionId": "11111111-2222-3333-4444-555555555555", "path": "/Users/me/site/quiz.html"])
    }

    // MARK: answers

    func testDebugPrintsTheAppsAnswerVerbatim() throws {
        let answer = #"{"endpoint":"http://127.0.0.1:5555","targetId":"T","wsUrl":"ws://127.0.0.1:6000/devtools/page/T"}"#
        let out = try BrowserControl.open(argument: "about:blank", environment: debugEnv) { _ in (200, Data((answer + "\n").utf8)) }
        XCTAssertEqual(out, BrowserControl.Outcome(stdout: answer, stderr: nil))
    }

    func testReleasePrintsOneHumanLineNamingWhatAndWhere() throws {
        let file = try makeFile("quiz.html")
        let out = try BrowserControl.open(argument: file, environment: releaseEnv) { _ in (200, Data(#"{"browser":"Browser 2"}"#.utf8)) }
        XCTAssertEqual(out.stdout, "Opened quiz.html in Browser 2 beside this terminal")
        XCTAssertNil(out.stderr)

        let folder = try makeDirectory("site")
        let dir = try BrowserControl.open(argument: folder.path, environment: releaseEnv) { _ in (200, Data(#"{"browser":"Browser 2"}"#.utf8)) }
        XCTAssertEqual(dir.stdout, "Opened site/ in Browser 2 beside this terminal")

        let url = try BrowserControl.open(argument: "http://127.0.0.1:4173/quiz.html", environment: releaseEnv) { _ in (200, Data(#"{"browser":"Browser 3"}"#.utf8)) }
        XCTAssertEqual(url.stdout, "Opened http://127.0.0.1:4173/quiz.html in Browser 3 beside this terminal")
    }

    func testReleaseSaysSoWhenTheBrowserIsNotShownYet() throws {
        let hidden = try BrowserControl.open(argument: "http://127.0.0.1:4173/quiz.html", environment: releaseEnv) { _ in (200, Data(#"{"browser":"Browser 2","shown":false}"#.utf8)) }
        XCTAssertEqual(hidden.stdout, "Opened http://127.0.0.1:4173/quiz.html in Browser 2 \u{2014} it shows beside this terminal when you select it")

        let shown = try BrowserControl.open(argument: "http://127.0.0.1:4173/quiz.html", environment: releaseEnv) { _ in (200, Data(#"{"browser":"Browser 2","shown":true}"#.utf8)) }
        XCTAssertEqual(shown.stdout, "Opened http://127.0.0.1:4173/quiz.html in Browser 2 beside this terminal")
    }

    func testReportsTheAppsOwnErrorMessage() {
        XCTAssertThrowsError(
            try BrowserControl.open(argument: "http://x.test", environment: debugEnv) { _ in
                (400, Data(#"{"error":"only http, https and about: URLs can be opened"}"#.utf8))
            }
        ) { error in
            XCTAssertEqual((error as? CLIError)?.errorDescription, "error: only http, https and about: URLs can be opened")
            XCTAssertEqual((error as? CLIError)?.exitCode, 1)
        }
    }

    func testAnUnreadableErrorStillSaysWhatHappened() {
        XCTAssertThrowsError(
            try BrowserControl.open(argument: "about:blank", environment: releaseEnv) { _ in (502, Data("<html>".utf8)) }
        ) { error in
            XCTAssertEqual((error as? CLIError)?.errorDescription, "error: the app answered HTTP 502")
        }
    }

    func testAnUnreachableAppIsNotAFallbackCase() {
        var opened = false
        XCTAssertThrowsError(
            try BrowserControl.open(
                argument: "about:blank", environment: releaseEnv,
                opener: { _ in opened = true },
                transport: { _ in throw CLIError.io("could not reach the app: refused") }
            )
        )
        XCTAssertFalse(opened, "inside Ghostties the default browser must not open behind the user's back")
    }

    func testInsideGhosttiesWithNoEndpointIsAnErrorNotAFallback() {
        var opened = false
        let env = ["GHOSTTIES_SESSION_ID": "11111111-2222-3333-4444-555555555555"]
        XCTAssertThrowsError(
            try BrowserControl.open(
                argument: "https://example.com", environment: env,
                opener: { _ in opened = true },
                transport: { _ in XCTFail("nothing to send to"); return (200, Data()) }
            )
        ) { error in
            let message = (error as? LocalizedError)?.errorDescription ?? ""
            XCTAssertTrue(message.contains("not reachable"), message)
            XCTAssertFalse(message.contains("not in a Ghostties terminal"), message)
        }
        XCTAssertFalse(opened, "inside Ghostties the default browser must not open behind the user's back")
    }

    func testAHalfAPairInsideGhosttiesIsAlsoAnError() {
        var opened = false
        let env = ["GHOSTTIES_SESSION_ID": "abc", "GHOSTTIES_OPEN_ENDPOINT": "http://127.0.0.1:1"]
        XCTAssertThrowsError(try BrowserControl.open(argument: "about:blank", environment: env, opener: { _ in opened = true }))
        XCTAssertFalse(opened)
    }

    // MARK: outside Ghostties

    func testOutsideGhosttiesURLFallsBackToTheDefaultBrowser() throws {
        var opened: [String] = []
        var sent = false
        let out = try BrowserControl.open(
            argument: "http://127.0.0.1:4173/quiz.html", environment: [:],
            opener: { opened.append($0) },
            transport: { _ in sent = true; return (200, Data()) }
        )
        XCTAssertEqual(opened, ["http://127.0.0.1:4173/quiz.html"])
        XCTAssertFalse(sent)
        XCTAssertEqual(out.stderr, "gt: not in a Ghostties terminal, so this used your default browser")
    }

    func testOutsideGhosttiesAFileOpensItself() throws {
        let file = try makeFile("quiz.html")
        var opened: [String] = []
        _ = try BrowserControl.open(argument: file, environment: [:], opener: { opened.append($0) })
        XCTAssertEqual(opened, [file])
    }

    func testOutsideGhosttiesAFolderOpensItsIndex() throws {
        let folder = try makeDirectory("site")
        let index = try makeFile("index.html", in: folder)
        var opened: [String] = []
        _ = try BrowserControl.open(argument: folder.path, environment: [:], opener: { opened.append($0) })
        XCTAssertEqual(opened, [index])
    }

    func testOutsideGhosttiesAFolderWithoutAnIndexFailsClearly() throws {
        let folder = try makeDirectory("bare")
        var opened = false
        XCTAssertThrowsError(try BrowserControl.open(argument: folder.path, environment: [:], opener: { _ in opened = true })) { error in
            XCTAssertEqual((error as? CLIError)?.errorDescription, "error: \(folder.path) has no index.html to open in your default browser")
            XCTAssertNotEqual((error as? CLIError)?.exitCode, 0)
        }
        XCTAssertFalse(opened)
    }

    func testNoFallbackRefusesOutsideGhosttiesWithoutOpeningAnything() {
        var opened = false
        XCTAssertThrowsError(
            try BrowserControl.open(argument: "about:blank", noFallback: true, environment: [:], opener: { _ in opened = true })
        ) { error in
            XCTAssertEqual((error as? CLIError)?.errorDescription, "error: \(BrowserControl.notInTerminalMessage)")
            XCTAssertEqual((error as? CLIError)?.exitCode, 1)
        }
        XCTAssertFalse(opened)
    }

    func testNoFallbackDoesNotChangeBehaviourInsideGhostties() throws {
        let out = try BrowserControl.open(argument: "about:blank", noFallback: true, environment: releaseEnv) { _ in (200, Data(#"{"browser":"Browser 1"}"#.utf8)) }
        XCTAssertEqual(out.stdout, "Opened about:blank in Browser 1 beside this terminal")
    }

    func testAMissingPathFailsBeforeAnythingIsSentOrOpened() {
        var touched = false
        for env in [releaseEnv, [:]] {
            XCTAssertThrowsError(
                try BrowserControl.open(
                    argument: "definitely-missing.html", environment: env, currentDirectory: scratch.path,
                    opener: { _ in touched = true }, transport: { _ in touched = true; return (200, Data()) }
                )
            )
        }
        XCTAssertFalse(touched)
    }
}
