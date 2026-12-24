import Foundation
import Testing
@testable import Ghostty

/// The local-file server behind `gt browser open <path>`: what it serves, and
/// above all what it refuses. Request handling is pure (`response(for:port:)`),
/// so most of this needs no socket; one test goes over a real loopback socket.
struct LocalContentServerTests {
    private let port = 4321

    /// A scratch tree: `site/{index.html,quiz.html,app.mjs,sub/page.html,empty/}`,
    /// a secret next to `site`, and a symlink inside `site` pointing at it.
    private struct Fixture {
        let top: URL
        let site: URL
        let server: LocalContentServer

        init(prefix: String = "abc123") throws {
            top = FileManager.default.temporaryDirectory.appendingPathComponent("lcs-\(UUID().uuidString)", isDirectory: true)
            site = top.appendingPathComponent("site", isDirectory: true)
            let fm = FileManager.default
            try fm.createDirectory(at: site.appendingPathComponent("sub"), withIntermediateDirectories: true)
            try fm.createDirectory(at: site.appendingPathComponent("empty"), withIntermediateDirectories: true)
            try Data("<h1>index</h1>".utf8).write(to: site.appendingPathComponent("index.html"))
            try Data("<h1>quiz</h1>".utf8).write(to: site.appendingPathComponent("quiz.html"))
            try Data("export const a = 1".utf8).write(to: site.appendingPathComponent("app.mjs"))
            try Data("<h1>sub</h1>".utf8).write(to: site.appendingPathComponent("sub/page.html"))
            try Data("SECRET".utf8).write(to: top.appendingPathComponent("secret.txt"))
            try fm.createSymbolicLink(at: site.appendingPathComponent("leak.txt"), withDestinationURL: top.appendingPathComponent("secret.txt"))
            try fm.createSymbolicLink(at: site.appendingPathComponent("leakdir"), withDestinationURL: top)
            try fm.createSymbolicLink(at: site.appendingPathComponent("inside.html"), withDestinationURL: site.appendingPathComponent("quiz.html"))
            server = LocalContentServer(root: site, prefix: prefix)
        }

        func cleanup() { try? FileManager.default.removeItem(at: top) }
    }

    private func get(_ server: LocalContentServer, _ path: String, host: String? = nil, method: String = "GET") -> BrowserAgentHTTP.Response {
        let request = BrowserAgentHTTP.Request(
            method: method, path: path, headers: ["host": host ?? "127.0.0.1:\(port)"], body: Data()
        )
        return server.response(for: request, port: port)
    }

    private func text(_ response: BrowserAgentHTTP.Response) -> String {
        String(decoding: response.body, as: UTF8.self)
    }

    // MARK: serves

    @Test func servesAFileUnderThePrefixWithItsType() throws {
        let f = try Fixture(); defer { f.cleanup() }
        let page = get(f.server, "/abc123/quiz.html")
        #expect(page.status == 200)
        #expect(text(page) == "<h1>quiz</h1>")
        #expect(page.contentType == "text/html; charset=utf-8")
    }

    @Test func modulesAreJavaScript() throws {
        let f = try Fixture(); defer { f.cleanup() }
        #expect(get(f.server, "/abc123/app.mjs").contentType == "text/javascript; charset=utf-8")
        #expect(LocalContentServer.mimeType(forExtension: "JS") == "text/javascript; charset=utf-8")
        #expect(LocalContentServer.mimeType(forExtension: "css") == "text/css; charset=utf-8")
        #expect(LocalContentServer.mimeType(forExtension: "wasm") == "application/wasm")
        #expect(LocalContentServer.mimeType(forExtension: "zzz") == "application/octet-stream")
    }

    @Test func readableFilesAreServedAsPlainText() throws {
        let f = try Fixture(); defer { f.cleanup() }
        // Long enough that the 64 KB sniff cuts a two-byte character in half.
        let long = "a" + String(repeating: "\u{E9}", count: 40_000)
        for (name, body) in [("main.swift", "let a = 1"), ("Makefile", "all:\n\ttrue"), ("long.log", long)] {
            try Data(body.utf8).write(to: f.site.appendingPathComponent(name))
            let response = get(f.server, "/abc123/" + name)
            #expect(response.contentType == "text/plain; charset=utf-8", "\(name)")
            #expect(response.headers["X-Content-Type-Options"] == "nosniff")
        }
    }

    @Test func textSaysWhichEncodingItIs() throws {
        let f = try Fixture(); defer { f.cleanup() }
        let cases: [(String, Data, String)] = [
            ("le.log", Data([0xFF, 0xFE, 0x68, 0x00]), "text/plain; charset=utf-16le"),
            ("be.txt", Data([0xFE, 0xFF, 0x00, 0x68]), "text/plain; charset=utf-16be"),
            ("latin.log", Data([0x63, 0x61, 0x66, 0xE9]), "text/plain"),
            ("latin.txt", Data([0x63, 0x61, 0x66, 0xE9]), "text/plain"),
            ("latin.md", Data([0x93, 0x68, 0x69, 0x94]), "text/plain"),
            ("plain.md", Data("# hi".utf8), "text/plain; charset=utf-8"),
        ]
        for (name, body, type) in cases {
            try body.write(to: f.site.appendingPathComponent(name))
            #expect(get(f.server, "/abc123/" + name).contentType == type, "\(name)")
        }
    }

    /// 64 KB falls one byte into a euro sign, and three into an emoji.
    @Test func aCharacterCutByTheSniffIsStillUTF8() throws {
        let f = try Fixture(); defer { f.cleanup() }
        let three = String(repeating: "\u{20AC}", count: 30_000)
        let four = "a" + String(repeating: "\u{1F600}", count: 20_000)
        for (name, body) in [("three.log", three), ("four.log", four)] {
            try Data(body.utf8).write(to: f.site.appendingPathComponent(name))
            #expect(get(f.server, "/abc123/" + name).contentType == "text/plain; charset=utf-8", "\(name)")
        }
    }

    /// The served folder is the file's own, so hidden folders above it do
    /// not count against it.
    @Test func aFileUnderAHiddenFolderInAProjectIsServed() throws {
        let f = try Fixture(); defer { f.cleanup() }
        for name in [".claude/worktrees/x/README.md", ".github/workflows/ci.yml"] {
            let file = f.site.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("hi".utf8).write(to: file)
            let plan = try LocalContentServer.plan(for: file.path).get()
            let server = LocalContentServer(root: plan.root, prefix: "abc123")
            let response = get(server, "/abc123/" + plan.entry)
            #expect(response.status == 200, "\(name)")
            #expect(response.contentType == "text/plain; charset=utf-8", "\(name)")
        }
    }

    @Test func binariesImagesHtmlAndHiddenFilesKeepTheirAnswers() throws {
        let f = try Fixture(); defer { f.cleanup() }
        let binary = Data([0xCF, 0xFA, 0xED, 0xFE, 0x0C, 0x00, 0x00, 0x01])
        for name in ["tool", "photo.png", ".gitignore", ".env"] {
            try binary.write(to: f.site.appendingPathComponent(name))
        }
        #expect(get(f.server, "/abc123/tool").contentType == "application/octet-stream")
        #expect(get(f.server, "/abc123/photo.png").contentType == "image/png")
        #expect(get(f.server, "/abc123/quiz.html").contentType == "text/html; charset=utf-8")
        #expect(get(f.server, "/abc123/.gitignore").status == 404)
        #expect(get(f.server, "/abc123/.env").status == 404)
    }

    @Test func aFolderServesItsIndexOrAListing() throws {
        let f = try Fixture(); defer { f.cleanup() }
        #expect(text(get(f.server, "/abc123/")) == "<h1>index</h1>")
        #expect(text(get(f.server, "/abc123")) == "<h1>index</h1>")

        let listing = text(get(f.server, "/abc123/empty/"))
        #expect(listing.contains("<h1>/empty/</h1>"))

        let sub = text(get(f.server, "/abc123/sub/"))
        #expect(sub.contains("page.html"))
    }

    @Test func aFolderWithoutATrailingSlashRedirectsSoRelativeLinksWork() throws {
        let f = try Fixture(); defer { f.cleanup() }
        let redirect = get(f.server, "/abc123/sub")
        #expect(redirect.status == 301)
        #expect(redirect.headers["Location"] == "/abc123/sub/")
    }

    @Test func theListingNeverAdvertisesWhatEscapesTheRoot() throws {
        let f = try Fixture(); defer { f.cleanup() }
        let listing = text(get(f.server, "/abc123/sub/../empty/"))
        #expect(!listing.contains("leak"))
        // The root listing is served by a folder without an index; use a copy.
        try FileManager.default.removeItem(at: f.site.appendingPathComponent("index.html"))
        let root = text(get(f.server, "/abc123/"))
        #expect(!root.contains("leak.txt"))
        #expect(!root.contains("leakdir"))
        #expect(root.contains("quiz.html"))
        #expect(root.contains("inside.html"))
    }

    @Test func aSymlinkThatStaysInsideTheRootIsFine() throws {
        let f = try Fixture(); defer { f.cleanup() }
        #expect(text(get(f.server, "/abc123/inside.html")) == "<h1>quiz</h1>")
    }

    @Test func percentEncodedNamesAreDecoded() throws {
        let f = try Fixture(); defer { f.cleanup() }
        try Data("spaced".utf8).write(to: f.site.appendingPathComponent("my page.html"))
        #expect(text(get(f.server, "/abc123/my%20page.html")) == "spaced")
    }

    // MARK: refuses

    @Test func dotDotIsRefused() throws {
        let f = try Fixture(); defer { f.cleanup() }
        for path in [
            "/abc123/../secret.txt", "/abc123/sub/../../secret.txt", "/abc123/%2e%2e/secret.txt",
            "/abc123/sub/%2E%2E/%2E%2E/secret.txt", "/abc123/..%2Fsecret.txt", "/abc123/%2e%2e%2fsecret.txt",
        ] {
            let response = get(f.server, path)
            #expect(response.status == 404, "\(path) answered \(response.status)")
            #expect(!text(response).contains("SECRET"))
        }
    }

    @Test func dotfilesAndDotFoldersAreRefused() throws {
        let f = try Fixture(); defer { f.cleanup() }
        let fm = FileManager.default
        try Data("TOKEN=1".utf8).write(to: f.site.appendingPathComponent(".env"))
        try fm.createDirectory(at: f.site.appendingPathComponent(".ssh"), withIntermediateDirectories: true)
        try Data("KEY".utf8).write(to: f.site.appendingPathComponent(".ssh/id_rsa"))
        try Data("ok".utf8).write(to: f.site.appendingPathComponent("sub/.hidden.txt"))
        for path in ["/abc123/.env", "/abc123/.ssh/", "/abc123/.ssh", "/abc123/.ssh/id_rsa", "/abc123/sub/.hidden.txt", "/abc123/%2eenv"] {
            let response = get(f.server, path)
            #expect(response.status == 404, "\(path) answered \(response.status)")
            #expect(!text(response).contains("TOKEN") && !text(response).contains("KEY"))
        }
    }

    /// A name with no dot can still be a link to one: `x -> .env` stays
    /// inside the root, so the dot check has to run on the resolved path too.
    @Test func aSymlinkToADotfileInsideTheRootIsRefused() throws {
        let f = try Fixture(); defer { f.cleanup() }
        let fm = FileManager.default
        try Data("TOKEN=1".utf8).write(to: f.site.appendingPathComponent(".env"))
        try fm.createDirectory(at: f.site.appendingPathComponent(".ssh"), withIntermediateDirectories: true)
        try Data("KEY".utf8).write(to: f.site.appendingPathComponent(".ssh/id_rsa"))
        try fm.createSymbolicLink(at: f.site.appendingPathComponent("x"), withDestinationURL: f.site.appendingPathComponent(".env"))
        try fm.createSymbolicLink(at: f.site.appendingPathComponent("keys"), withDestinationURL: f.site.appendingPathComponent(".ssh"))
        for path in ["/abc123/x", "/abc123/keys/", "/abc123/keys/id_rsa"] {
            let response = get(f.server, path)
            #expect(response.status == 404, "\(path) answered \(response.status)")
            #expect(!text(response).contains("TOKEN") && !text(response).contains("KEY"))
        }
        try fm.removeItem(at: f.site.appendingPathComponent("index.html"))
        let listing = text(get(f.server, "/abc123/"))
        #expect(!listing.contains(">x<") && !listing.contains("keys"), "the listing advertises a link to a dotfile")
    }

    @Test func listingsHideDotfiles() throws {
        let f = try Fixture(); defer { f.cleanup() }
        try Data("x".utf8).write(to: f.site.appendingPathComponent(".env"))
        try FileManager.default.createDirectory(at: f.site.appendingPathComponent(".ssh"), withIntermediateDirectories: true)
        try FileManager.default.removeItem(at: f.site.appendingPathComponent("index.html"))
        let root = text(get(f.server, "/abc123/"))
        #expect(!root.contains(".env"))
        #expect(!root.contains(".ssh"))
        #expect(root.contains("quiz.html"))
    }

    @Test func onlyRegularFilesAreServed() throws {
        let f = try Fixture(); defer { f.cleanup() }
        let fifo = f.site.appendingPathComponent("pipe.txt").path
        #expect(mkfifo(fifo, 0o600) == 0)
        // A FIFO read would block forever; it must answer at once.
        #expect(get(f.server, "/abc123/pipe.txt").status == 404)
        try FileManager.default.removeItem(atPath: fifo)
    }

    @Test func everyFileAnswerForbidsContentSniffing() throws {
        let f = try Fixture(); defer { f.cleanup() }
        #expect(get(f.server, "/abc123/quiz.html").headers["X-Content-Type-Options"] == "nosniff")
        #expect(get(f.server, "/abc123/empty/").headers["X-Content-Type-Options"] == "nosniff")
    }

    @Test func stoppingTheServerStopsListening() throws {
        let f = try Fixture(); defer { f.cleanup() }
        #expect(f.server.start() != nil)
        #expect(f.server.isRunning)
        f.server.stop()
        #expect(!f.server.isRunning)
    }

    @Test func aSymlinkOutOfTheRootIsRefused() throws {
        let f = try Fixture(); defer { f.cleanup() }
        for path in ["/abc123/leak.txt", "/abc123/leakdir/secret.txt", "/abc123/leakdir/", "/abc123/leakdir"] {
            let response = get(f.server, path)
            #expect(response.status == 404, "\(path) answered \(response.status)")
            #expect(!text(response).contains("SECRET"))
        }
    }

    @Test func aWrongOrMissingPrefixIsRefused() throws {
        let f = try Fixture(); defer { f.cleanup() }
        for path in ["/quiz.html", "/", "/wrong/quiz.html", "/abc12/quiz.html", "/abc1234/quiz.html", "/ABC123/quiz.html", "//quiz.html"] {
            let response = get(f.server, path)
            #expect(response.status == 404, "\(path) answered \(response.status)")
            #expect(response.body.isEmpty)
        }
    }

    @Test func aForeignOrMissingHostIsRefused() throws {
        let f = try Fixture(); defer { f.cleanup() }
        for host in ["evil.example:4321", "127.0.0.1:9999", "127.0.0.1", "evil.example", "localhost.evil.example:4321"] {
            #expect(get(f.server, "/abc123/quiz.html", host: host).status == 403, "Host \(host)")
        }
        let none = BrowserAgentHTTP.Request(method: "GET", path: "/abc123/quiz.html", headers: [:], body: Data())
        #expect(f.server.response(for: none, port: port).status == 403)
        // Our own spellings pass.
        #expect(get(f.server, "/abc123/quiz.html", host: "localhost:4321").status == 200)
    }

    @Test func nothingButGetIsServed() throws {
        let f = try Fixture(); defer { f.cleanup() }
        for method in ["POST", "PUT", "DELETE", "HEAD"] {
            #expect(get(f.server, "/abc123/quiz.html", method: method).status == 405)
        }
    }

    @Test func aMissingFileIs404() throws {
        let f = try Fixture(); defer { f.cleanup() }
        #expect(get(f.server, "/abc123/nope.html").status == 404)
    }

    @Test func aNulByteIsRefused() throws {
        let f = try Fixture(); defer { f.cleanup() }
        #expect(get(f.server, "/abc123/quiz.html%00.png").status == 404)
    }

    // MARK: containment helper and planning

    @Test func containmentIsByPathComponentNotByStringPrefix() {
        let root = URL(fileURLWithPath: "/tmp/site")
        #expect(LocalContentServer.isContained(URL(fileURLWithPath: "/tmp/site"), in: root))
        #expect(LocalContentServer.isContained(URL(fileURLWithPath: "/tmp/site/a/b.html"), in: root))
        #expect(!LocalContentServer.isContained(URL(fileURLWithPath: "/tmp/site-evil/a.html"), in: root))
        #expect(!LocalContentServer.isContained(URL(fileURLWithPath: "/tmp"), in: root))
    }

    @Test func aFilePlanServesItsParentAndAFolderPlanServesItself() throws {
        let f = try Fixture(); defer { f.cleanup() }
        let file = LocalContentServer.plan(for: f.site.appendingPathComponent("quiz.html").path)
        #expect(file == .success(.init(root: f.site, entry: "quiz.html")))

        let withIndex = LocalContentServer.plan(for: f.site.path)
        #expect(withIndex == .success(.init(root: f.site, entry: "index.html")))

        let bare = f.site.appendingPathComponent("empty")
        #expect(LocalContentServer.plan(for: bare.path) == .success(.init(root: bare, entry: "")))

        #expect(LocalContentServer.plan(for: f.site.appendingPathComponent("missing").path) == .failure(.missing))
    }

    /// Against a scratch "home": the home folder and its Desktop are refused
    /// as served roots, also through a symlink or a different case; a project
    /// folder inside Desktop is fine.
    @Test func aPlanWhoseRootIsTooBroadIsRefused() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("lcs-home-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: home) }
        let project = home.appendingPathComponent("Desktop/site", isDirectory: true)
        try fm.createDirectory(at: project, withIntermediateDirectories: true)
        for file in ["a.html", "Desktop/a.html", "Desktop/site/a.html"] {
            try Data("x".utf8).write(to: home.appendingPathComponent(file))
        }
        let link = fm.temporaryDirectory.appendingPathComponent("lcs-link-\(UUID().uuidString)")
        try fm.createSymbolicLink(at: link, withDestinationURL: home)
        defer { try? fm.removeItem(at: link) }

        func refused(_ path: String) -> Bool {
            if case .failure(.tooBroad) = LocalContentServer.plan(for: path, home: home.path) { return true }
            return false
        }
        #expect(refused(home.appendingPathComponent("a.html").path))
        #expect(refused(home.path))
        #expect(refused(home.appendingPathComponent("Desktop/a.html").path))
        #expect(refused(link.appendingPathComponent("a.html").path))
        #expect(refused(home.appendingPathComponent("desktop/a.html").path), "a case-insensitive volume names the same folder")
        #expect(!refused(project.appendingPathComponent("a.html").path))
        #expect(!refused(project.path))
    }

    @Test func prefixesAreRandomAndLongEnoughToNotGuess() {
        let a = LocalContentServer.randomPrefix(), b = LocalContentServer.randomPrefix()
        #expect(a != b)
        #expect(a.count == 32)
        #expect(a.allSatisfy { $0.isHexDigit })
    }

    // MARK: over a real socket

    @Test func servesOverLoopbackAndTheURLCarriesThePrefix() async throws {
        let f = try Fixture(prefix: LocalContentServer.randomPrefix()); defer { f.cleanup() }
        let port = try #require(f.server.start())
        defer { f.server.stop() }

        let url = try #require(URL(string: f.server.url(for: "quiz.html")))
        #expect(url.host == "127.0.0.1")
        #expect(url.port == port)
        #expect(url.path == "/\(f.server.prefix)/quiz.html")

        let (data, response) = try await URLSession.shared.data(from: url)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: data, as: UTF8.self) == "<h1>quiz</h1>")

        // The same port without the prefix learns nothing.
        let bare = try #require(URL(string: "http://127.0.0.1:\(port)/quiz.html"))
        let (_, refused) = try await URLSession.shared.data(from: bare)
        #expect((refused as? HTTPURLResponse)?.statusCode == 404)
    }

    @Test func aStoppedServerStopsAnswering() async throws {
        let f = try Fixture(prefix: LocalContentServer.randomPrefix()); defer { f.cleanup() }
        _ = try #require(f.server.start())
        let url = try #require(URL(string: f.server.url(for: "quiz.html")))
        f.server.stop()
        try await Task.sleep(for: .milliseconds(200))
        var failed = false
        do { _ = try await URLSession.shared.data(from: url) } catch { failed = true }
        #expect(failed)
    }
}

/// `gt browser open` serves a file's whole folder, so a file or folder whose
/// served root would be `/`, `/Users`, home, or home's Desktop, Documents,
/// Downloads or Library is refused before anything starts listening.
@MainActor
struct LocalContentServerBroadRootTests {
    private func status(_ path: String) -> (Int, String) {
        guard case .failed(let response) = SessionCoordinator().openAgentBrowserTarget(sessionId: UUID(), target: .path(path)) else {
            return (200, "")
        }
        return (response.status, String(decoding: response.body, as: UTF8.self))
    }

    @Test func aTooBroadRootIsRefused() {
        let home = NSHomeDirectory()
        for path in ["/", "/Users", home, home + "/Desktop", home + "/Documents", home + "/Downloads", home + "/Library"] {
            let (code, body) = status(path)
            #expect(code == 403, "\(path) answered \(code)")
            #expect(body.contains("too broad"), "\(path): \(body)")
        }
    }

    @Test func aFileInItsOwnFolderIsNotRefusedAsTooBroad() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lcs-own-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("a.html")
        try Data("<h1>a</h1>".utf8).write(to: file)
        // Planned and served, then refused only because no terminal owns this session.
        let (code, body) = status(file.path)
        #expect(code == 404 && body.contains("no such terminal session"), "\(code) \(body)")
    }
}

/// A served folder lives as long as the browser it was opened for. Every way a
/// browser session goes away must stop its server, or the folder stays on the
/// loopback after the page is gone.
@MainActor
struct LocalContentServerLifetimeTests {
    private func runningServer() -> LocalContentServer {
        let server = LocalContentServer(root: FileManager.default.temporaryDirectory)
        _ = server.start()
        return server
    }

    @Test func clearRuntimeStopsTheSessionsServer() {
        let coordinator = SessionCoordinator()
        let id = UUID()
        let server = runningServer()
        coordinator.localContentServers[id] = [server]
        #expect(server.isRunning)
        coordinator.clearRuntime(id: id)
        #expect(!server.isRunning)
        #expect(coordinator.localContentServers[id] == nil)
    }

    @Test func aDeallocatedCoordinatorStopsItsServers() {
        let server = runningServer()
        var coordinator: SessionCoordinator? = SessionCoordinator()
        coordinator?.localContentServers[UUID()] = [server]
        coordinator = nil
        #expect(!server.isRunning)
    }

    @Test func aDroppedServerStopsItself() {
        var server: LocalContentServer? = runningServer()
        weak var weakServer = server
        server = nil
        #expect(weakServer == nil)
    }
}
