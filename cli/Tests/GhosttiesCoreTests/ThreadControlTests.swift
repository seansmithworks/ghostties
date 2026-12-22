import XCTest
@testable import GhosttiesCore

/// `gt thread` / `gt t` (`ThreadControl`): its arguments, the request it
/// sends through the same door as `gt browser open`, the app's answer, and
/// the request model the app parses.
final class ThreadControlTests: XCTestCase {
    private var tmpDir: URL!
    private let caller = UUID()

    override func setUpWithError() throws {
        tmpDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("gt-thread-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    private var releaseEnvironment: [String: String] {
        ["GHOSTTIES_SESSION_ID": caller.uuidString, "GHOSTTIES_OPEN_ENDPOINT": "http://127.0.0.1:4321", "GHOSTTIES_OPEN_TOKEN": "tok"]
    }

    private func bodyObject(_ request: URLRequest) throws -> [String: String] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: String])
    }

    // MARK: - Request

    func testTrailingTextBriefPostsToTheSessionRouteWithTheToken() throws {
        var sent: URLRequest?
        let id = UUID().uuidString
        let printed = try ThreadControl.open(
            name: "sparkle feed fix", briefWords: ["fix", "the", "feed"], briefFile: nil, worktree: "sparkle-feed", cwd: nil,
            environment: releaseEnvironment, currentDirectory: tmpDir.path
        ) { request in
            sent = request
            return (200, Data(#"{"sessionId":"\#(id)"}"#.utf8))
        }
        XCTAssertEqual(printed, id)
        let request = try XCTUnwrap(sent)
        XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:4321/ghostties/session/open")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
        let tmpPath = (tmpDir.path as NSString).standardizingPath
        XCTAssertEqual(try bodyObject(request), [
            "sessionId": caller.uuidString, "name": "sparkle feed fix", "brief": "fix the feed",
            "worktree": "sparkle-feed", "cwd": tmpPath,
        ])
    }

    func testDebugGatewayIsUsedWhenPresent() throws {
        var sent: URLRequest?
        let env = ["GHOSTTIES_SESSION_ID": caller.uuidString, "GHOSTTIES_CDP_ENDPOINT": "http://127.0.0.1:9000", "GHOSTTIES_BROWSER_TOKEN": "dbg"]
        _ = try ThreadControl.open(name: "n", briefWords: ["b"], briefFile: nil, worktree: nil, cwd: nil,
                                   environment: env, currentDirectory: tmpDir.path) { request in
            sent = request
            return (200, Data(#"{"sessionId":"\#(UUID().uuidString)"}"#.utf8))
        }
        XCTAssertEqual(sent?.url?.absoluteString, "http://127.0.0.1:9000/ghostties/session/open")
        XCTAssertEqual(sent?.value(forHTTPHeaderField: "Authorization"), "Bearer dbg")
    }

    func testBriefFileResolvesRelativeToTheCurrentFolder() throws {
        try "do the thing".write(to: tmpDir.appendingPathComponent("brief.md"), atomically: true, encoding: .utf8)
        let request = try ThreadControl.request(
            callerSessionId: caller, name: "n", briefWords: [], briefFile: "brief.md", worktree: nil, cwd: nil,
            currentDirectory: tmpDir.path
        )
        XCTAssertEqual(request.brief, "do the thing")
    }

    /// `gt` reads `--brief-file` itself, in the caller's own process and
    /// permissions, and sends the text: the app never opens a path for it.
    func testBriefFileIsReadByTheCLIAndSentAsText() throws {
        try "do the thing".write(to: tmpDir.appendingPathComponent("brief.md"), atomically: true, encoding: .utf8)
        var sent: URLRequest?
        _ = try ThreadControl.open(name: "n", briefWords: [], briefFile: "brief.md", worktree: nil, cwd: nil,
                                   environment: releaseEnvironment, currentDirectory: tmpDir.path) { request in
            sent = request
            return (200, Data(#"{"sessionId":"\#(UUID().uuidString)"}"#.utf8))
        }
        let body = try bodyObject(try XCTUnwrap(sent))
        XCTAssertEqual(body["brief"], "do the thing")
        XCTAssertNil(body["briefFile"])
    }

    func testBriefFileMustBeASmallTextFile() throws {
        func request(_ file: String) throws -> ThreadControl.Request {
            try ThreadControl.request(callerSessionId: caller, name: "n", briefWords: [], briefFile: file,
                                      worktree: nil, cwd: nil, currentDirectory: tmpDir.path)
        }
        try Data(repeating: 0x61, count: ThreadControl.maxBriefBytes + 1).write(to: tmpDir.appendingPathComponent("big.md"))
        try Data("  \n".utf8).write(to: tmpDir.appendingPathComponent("blank.md"))
        try FileManager.default.createDirectory(at: tmpDir.appendingPathComponent("folder"), withIntermediateDirectories: true)
        XCTAssertThrowsError(try request("big.md")) // over the limit
        XCTAssertThrowsError(try request("blank.md")) // nothing in it
        XCTAssertThrowsError(try request("folder")) // not a file
    }

    func testTheAppRefusesABriefFileAndALongName() {
        func fails(_ json: String) -> Bool {
            if case .failure = ThreadControl.Request.parse(body: Data(json.utf8)) { return true }
            return false
        }
        let id = caller.uuidString
        XCTAssertTrue(fails(#"{"sessionId":"\#(id)","name":"n","briefFile":"/tmp/b.md"}"#))
        XCTAssertTrue(fails(#"{"sessionId":"\#(id)","name":"\#(String(repeating: "a", count: 201))","brief":"b"}"#))
        XCTAssertFalse(fails(#"{"sessionId":"\#(id)","name":"\#(String(repeating: "a", count: 200))","brief":"b"}"#))
    }

    func testArgumentErrors() {
        func request(briefWords: [String] = ["b"], briefFile: String? = nil, name: String = "n", worktree: String? = nil, cwd: String? = nil) throws -> ThreadControl.Request {
            try ThreadControl.request(callerSessionId: caller, name: name, briefWords: briefWords, briefFile: briefFile,
                                      worktree: worktree, cwd: cwd, currentDirectory: tmpDir.path)
        }
        XCTAssertThrowsError(try request(briefWords: [])) // no brief
        XCTAssertThrowsError(try request(briefFile: "missing.md")) // text and file
        XCTAssertThrowsError(try request(briefWords: [], briefFile: "missing.md")) // file missing
        XCTAssertThrowsError(try request(name: "  ")) // no name
        XCTAssertThrowsError(try request(worktree: "../escape")) // not a slug
        XCTAssertThrowsError(try request(worktree: "-rf")) // not a slug
        XCTAssertThrowsError(try request(cwd: "/no/such/folder")) // missing folder
    }

    func testOutsideAGhosttiesTerminalItRefuses() {
        XCTAssertThrowsError(try ThreadControl.open(
            name: "n", briefWords: ["b"], briefFile: nil, worktree: nil, cwd: nil,
            environment: [:], currentDirectory: tmpDir.path
        ) { _ in XCTFail("must not send"); return (200, Data()) }) { error in
            XCTAssertEqual((error as? CLIError)?.errorDescription, "error: " + ThreadControl.notInTerminalMessage)
        }
    }

    func testTheAppsErrorIsShown() {
        XCTAssertThrowsError(try ThreadControl.interpret(status: 401, body: Data(#"{"error":"missing or wrong token"}"#.utf8))) { error in
            XCTAssertEqual((error as? CLIError)?.errorDescription, "error: missing or wrong token")
        }
        XCTAssertThrowsError(try ThreadControl.interpret(status: 200, body: Data("{}".utf8)))
    }

    // MARK: - App-side parse

    func testRequestRoundTripsThroughTheBody() throws {
        let request = ThreadControl.Request(callerSessionId: caller, name: "n", brief: "b", worktree: "w", cwd: "/tmp")
        XCTAssertEqual(try ThreadControl.Request.parse(body: request.body()).get(), request)
    }

    func testParseRejectsBadBodies() {
        func fails(_ json: String) -> Bool {
            if case .failure = ThreadControl.Request.parse(body: Data(json.utf8)) { return true }
            return false
        }
        let id = caller.uuidString
        XCTAssertTrue(fails(#"{"name":"n","brief":"b"}"#)) // no caller
        XCTAssertTrue(fails(#"{"sessionId":"\#(id)","name":"n"}"#)) // no brief
        XCTAssertTrue(fails(#"{"sessionId":"\#(id)","name":"n","brief":"b","briefFile":"/b"}"#)) // both
        XCTAssertTrue(fails(#"{"sessionId":"\#(id)","name":"n","briefFile":"rel.md"}"#)) // relative file
        XCTAssertTrue(fails(#"{"sessionId":"\#(id)","name":"n","brief":"b","worktree":"a/b"}"#)) // slug
        XCTAssertTrue(fails(#"{"sessionId":"\#(id)","name":"a\nb","brief":"b"}"#)) // two-line name
        XCTAssertFalse(fails(#"{"sessionId":"\#(id)","name":"n","brief":"b"}"#))
    }

    // MARK: - The binary: `gt t` is `gt thread`

    private func runGT(_ arguments: [String], environment: [String: String]) throws -> (status: Int32, output: String) {
        let binary = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("gt")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: binary.path), "gt is not built beside the tests")
        let process = Process()
        process.executableURL = binary
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = tmpDir
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
    }

    func testShortAliasParsesLikeThread() throws {
        let help = try runGT(["t", "--help"], environment: [:])
        XCTAssertEqual(help.status, 0)
        XCTAssertTrue(help.output.contains("--brief-file"))
        // Parsed, then refused for want of a Ghostties terminal.
        let outside = try runGT(["t", "--name", "x", "--worktree", "w", "hello", "world"], environment: [:])
        XCTAssertEqual(outside.status, 1)
        XCTAssertTrue(outside.output.contains("needs a Ghostties terminal"))
        // Parsed and sent: nothing listens on port 9, so it can't reach the app.
        var env = releaseEnvironment
        env["GHOSTTIES_OPEN_ENDPOINT"] = "http://127.0.0.1:9"
        let unreachable = try runGT(["t", "--name", "x", "hello"], environment: env)
        XCTAssertEqual(unreachable.status, 1)
        XCTAssertTrue(unreachable.output.contains("could not reach the app"), unreachable.output)
        // A missing --name is an argument error.
        XCTAssertNotEqual(try runGT(["t", "hello"], environment: [:]).status, 0)
    }
}
