import Foundation
import GhosttiesCore
import Testing
@testable import Ghostty

/// The launch door (`gt thread`): `POST /ghostties/session/open` on both
/// builds' loopback servers, behind the same token as `gt browser open`; the
/// thread's session nested under its dispatcher, two levels at most; and the
/// thread's tab environment, which never carries the dispatcher's session id.
@Suite(.serialized)
struct ThreadLaunchTests {
    private final class Flag: @unchecked Sendable { var value = false }

    private let port = 5151
    private let caller = UUID()

    private var body: String {
        #"{"sessionId":"\#(caller.uuidString)","name":"sparkle feed","brief":"fix the feed"}"#
    }

    private func request(headers: [String: String] = [:], body: String? = nil) -> BrowserAgentHTTP.Request {
        var all = ["host": "127.0.0.1:\(port)", "authorization": "Bearer tok"]
        for (key, value) in headers { all[key] = value }
        return BrowserAgentHTTP.Request(method: "POST", path: ThreadControl.route, headers: all, body: Data((body ?? self.body).utf8))
    }

    private func endpoint(_ called: Flag) -> BrowserOpenEndpoint {
        let endpoint = BrowserOpenEndpoint(token: "tok")
        endpoint.handler = { _, _ in .json(500, ["error": "the browser route answered"]) }
        endpoint.threadHandler = { request in
            called.value = true
            return .json(200, ["sessionId": UUID().uuidString, "name": request.name])
        }
        return endpoint
    }

    // MARK: - Release endpoint

    @Test func releaseRefusesWithoutTheToken() async {
        let called = Flag()
        let endpoint = endpoint(called)
        var bare = request()
        bare.headers.removeValue(forKey: "authorization")
        #expect(await endpoint.respond(to: bare, port: port).status == 401)
        #expect(await endpoint.respond(to: request(headers: ["authorization": "Bearer nope"]), port: port).status == 401)
        #expect(!called.value)
    }

    @Test func releaseRefusesForeignHostsAndAnyOrigin() async {
        let called = Flag()
        let endpoint = endpoint(called)
        #expect(await endpoint.respond(to: request(headers: ["host": "evil.example:5151"]), port: port).status == 403)
        #expect(await endpoint.respond(to: request(headers: ["origin": "http://evil.example"]), port: port).status == 403)
        #expect(!called.value)
    }

    @Test func releaseRoutesAValidRequestToTheThreadHandler() async throws {
        let called = Flag()
        let response = await endpoint(called).respond(to: request(), port: port)
        #expect(response.status == 200)
        #expect(called.value)
        let object = try #require(JSONSerialization.jsonObject(with: response.body) as? [String: String])
        #expect(object["name"] == "sparkle feed")
    }

    @Test func releaseAnswers400ForABadBodyAnd503BeforeAWindow() async {
        let called = Flag()
        let endpoint = endpoint(called)
        for bad in ["", "{}", #"{"sessionId":"\#(caller.uuidString)","name":"n"}"#,
                    #"{"sessionId":"\#(caller.uuidString)","name":"n","brief":"b","worktree":"../x"}"#] {
            #expect(await endpoint.respond(to: request(body: bad), port: port).status == 400, "body \(bad)")
        }
        #expect(!called.value)
        #expect(await BrowserOpenEndpoint(token: "tok").respond(to: request(), port: port).status == 503)
    }

    @Test func releaseRefusesANameOver200Characters() async {
        let called = Flag()
        let endpoint = endpoint(called)
        let long = String(repeating: "a", count: 201)
        #expect(await endpoint.respond(to: request(body: #"{"sessionId":"\#(caller.uuidString)","name":"\#(long)","brief":"b"}"#), port: port).status == 400)
        #expect(!called.value)
        let ok = String(repeating: "a", count: 200)
        #expect(await endpoint.respond(to: request(body: #"{"sessionId":"\#(caller.uuidString)","name":"\#(ok)","brief":"b"}"#), port: port).status == 200)
    }

    // MARK: - Debug gateway, over a real loopback socket

    @Test func debugGatewayNeedsTheToken() async throws {
        let gateway = BrowserAgentGateway(upstreamPort: { 0 })
        defer { gateway.stop() }
        #expect(gateway.start(publishingTo: nil))
        let base = try #require(gateway.endpoint)
        let called = Flag()
        gateway.threadHandler = { _ in called.value = true; return .json(200, ["sessionId": UUID().uuidString]) }

        func post(token: String?) async throws -> Int {
            var urlRequest = URLRequest(url: try #require(URL(string: base + ThreadControl.route)))
            urlRequest.httpMethod = "POST"
            if let token { urlRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
            urlRequest.httpBody = Data(body.utf8)
            let (_, response) = try await URLSession.shared.data(for: urlRequest)
            return (response as? HTTPURLResponse)?.statusCode ?? 0
        }
        #expect(try await post(token: nil) == 401)
        #expect(try await post(token: "wrong") == 401)
        #expect(!called.value)
        #expect(try await post(token: gateway.token) == 200)
        #expect(called.value)
    }

    // MARK: - Parent linking

    @MainActor
    @Test func threadsNestUnderTheDispatcherTwoLevelsAtMost() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("thread-launch-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let project = Project(name: "switchboard", rootPath: "/tmp")
        let dispatcher = AgentSession(name: "dispatch", templateId: AgentTemplate.claudeCode.id, projectId: project.id)
        WorkspacePersistence.save(WorkspacePersistence.State(projects: [project], sessions: [dispatcher]), to: dir)
        let store = WorkspaceStore(testingStateDirectory: dir)

        func open(from caller: UUID, _ name: String) throws -> ThreadLaunch.Prepared {
            let request = ThreadControl.Request(callerSessionId: caller, name: name, brief: .text("go"), cwd: NSHomeDirectory())
            guard case .ready(let prepared) = ThreadLaunch.prepare(request, store: store) else {
                Issue.record("refused \(name)")
                throw CancellationError()
            }
            return prepared
        }

        // Level 1: opened by the dispatcher.
        let thread = try open(from: dispatcher.id, "thread")
        #expect(thread.session.parentSessionId == dispatcher.id)
        #expect(thread.project.id == project.id)
        #expect(thread.template.id == AgentTemplate.claudeCode.id)
        #expect(thread.template.workingDirectory == NSHomeDirectory())

        // Level 2: a thread's own thread lands beside it, under the dispatcher.
        let sub = try open(from: thread.session.id, "sub-thread")
        #expect(sub.session.parentSessionId == dispatcher.id)
        #expect(sub.dispatcherId == dispatcher.id)

        let stored = store.sessions.filter { $0.parentSessionId == dispatcher.id }.map(\.name)
        #expect(Set(stored) == ["thread", "sub-thread"])
        let words = ThreadOutline.lines(store.sessions).map { line -> String in
            if case .session(let s, .child) = line { return "› \(s.name)" }
            if case .session(let s, _) = line { return s.name }
            return "+"
        }
        #expect(words.first == "dispatch")
        #expect(Set(words.dropFirst()) == ["› thread", "› sub-thread"])

        // An unknown caller is refused and adds nothing.
        let unknown = ThreadControl.Request(callerSessionId: UUID(), name: "x", brief: .text("go"))
        guard case .refused(let response) = ThreadLaunch.prepare(unknown, store: store) else {
            Issue.record("an unknown caller was accepted")
            return
        }
        #expect(response.status == 404)
        #expect(store.sessions.count == 3)
        await store.flushPersistenceForTesting()
    }

    /// A thread starts only in an existing folder under the user's home
    /// (symlinks resolved): never `/`, `/tmp`, a missing path or a file.
    @MainActor
    @Test func aCwdOutsideHomeOrNotAFolderIsRefused() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("thread-cwd-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let project = Project(name: "switchboard", rootPath: "/tmp")
        let dispatcher = AgentSession(name: "dispatch", templateId: AgentTemplate.claudeCode.id, projectId: project.id)
        WorkspacePersistence.save(WorkspacePersistence.State(projects: [project], sessions: [dispatcher]), to: dir)
        let store = WorkspaceStore(testingStateDirectory: dir)
        let linkOut = dir.appendingPathComponent("to-root")
        try FileManager.default.createSymbolicLink(at: linkOut, withDestinationURL: URL(fileURLWithPath: "/"))
        let home = NSHomeDirectory()

        func prepared(_ cwd: String) throws -> ThreadLaunch.Preparation {
            let json = #"{"sessionId":"\#(dispatcher.id.uuidString)","name":"t","brief":"go","cwd":"\#(cwd)"}"#
            let request = try ThreadControl.Request.parse(body: Data(json.utf8)).get()
            return ThreadLaunch.prepare(request, store: store)
        }
        for cwd in ["/", "/tmp", dir.path, linkOut.path, home + "/no-such-folder-\(UUID().uuidString)", home + "/../.."] {
            guard case .refused(let response) = try prepared(cwd) else {
                Issue.record("\(cwd) was accepted")
                continue
            }
            #expect(response.status == 400, "\(cwd)")
            #expect(String(decoding: response.body, as: UTF8.self).contains("cwd"), "\(cwd)")
        }
        #expect(store.sessions.count == 1, "a refused thread added a session")
        guard case .ready(let thread) = try prepared(home) else {
            Issue.record("home was refused")
            return
        }
        #expect(thread.template.workingDirectory == home)
        await store.flushPersistenceForTesting()
    }

    // MARK: - The tab

    @Test func theTabGetsItsOwnSessionIdNotTheDispatchers() {
        let dispatcher = UUID()
        let thread = UUID()
        let env = SessionCoordinator.spawnEnvironment(
            template: AgentTemplate.claudeCode, taskFilePath: nil, taskId: nil,
            extra: ThreadLaunch.environment(dispatcher: dispatcher, thread: thread, home: "/Users/x"),
            sessionId: thread
        )
        #expect(env["GHOSTTIES_SESSION_ID"] == thread.uuidString)
        #expect(env["GHOSTTIES_PARENT_SESSION_ID"] == dispatcher.uuidString)
        #expect(env["GHOSTTIES_THREAD_REPORT"] == "/Users/x/.ghostties/threads/\(dispatcher.uuidString)/\(thread.uuidString).md")
    }

    @Test func theCommandQuotesEveryValue() {
        #expect(ThreadLaunch.command(claudePath: "/u/claude", name: "it's on", worktree: "w-1", brief: "fix $HOME `x`")
            == #"'/u/claude' --name 'it'\''s on' --worktree 'w-1' -- 'fix $HOME `x`'"#)
        #expect(ThreadLaunch.command(claudePath: "claude", name: "n", worktree: nil, brief: "b") == "'claude' --name 'n' -- 'b'")
    }

    /// A brief that starts with "-" (typed, or the first line of a brief
    /// file) must reach claude as the prompt, never as one of its options.
    @Test func aLeadingDashBriefIsAfterEndOfOptions() {
        let command = ThreadLaunch.command(claudePath: "claude", name: "n", worktree: "w", brief: "--dangerously-skip-permissions do X")
        #expect(command.hasSuffix(" -- '--dangerously-skip-permissions do X'"))
    }

    @Test func aBriefFileIsReadAndBoundedAtTheApp() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("brief-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("brief.md")
        try "do the thing".write(to: file, atomically: true, encoding: .utf8)
        #expect(try ThreadLaunch.briefText(.file(file.path)).get() == "do the thing")
        #expect((try? ThreadLaunch.briefText(.file(dir.path)).get()) == nil, "a folder is not a brief")
        let big = dir.appendingPathComponent("big.md")
        try Data(repeating: 0x61, count: ThreadControl.maxBriefBytes + 1).write(to: big)
        #expect((try? ThreadLaunch.briefText(.file(big.path)).get()) == nil)
    }
}
