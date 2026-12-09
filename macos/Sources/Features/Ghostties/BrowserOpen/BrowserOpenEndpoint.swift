import Foundation
import GhosttiesCore
import Security

/// What `gt browser open` asked for: a URL, or an absolute path to a local
/// file or folder (which the app serves over loopback).
enum AgentBrowserTarget: Equatable, Sendable {
    case url(String)
    case path(String)

    /// Parses the request body `{"sessionId": <uuid>, "url": <string>}` or
    /// `{"sessionId": <uuid>, "path": <string>}`.
    static func parse(body: Data) -> (sessionId: UUID, target: AgentBrowserTarget)? {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let sessionId = (object["sessionId"] as? String).flatMap(UUID.init(uuidString:))
        else { return nil }
        switch (object["url"] as? String, object["path"] as? String) {
        case (let url?, nil): return (sessionId, .url(url))
        case (nil, let path?): return (sessionId, .path(path))
        default: return nil
        }
    }
}

/// The one door `gt browser open` and `gt thread` use in a Release build: a
/// loopback HTTP endpoint that serves exactly `POST /ghostties/browser/open`
/// and `POST /ghostties/session/open` (`ThreadControl.route`) and nothing
/// else. It opens (or navigates) a browser beside a terminal, or opens a
/// thread's tab; it gives no control of the page or the tab.
///
/// Who may call it: only a process that was handed the per-launch token
/// (terminals Ghostties spawned get it in `GHOSTTIES_OPEN_TOKEN`). A request
/// with a foreign Host header (DNS rebinding) or any `Origin` (a web page)
/// is refused before the token is even looked at.
final class BrowserOpenEndpoint: @unchecked Sendable {
    static let shared = BrowserOpenEndpoint()

    /// Bearer token the route requires. Per launch, never written to disk.
    let token: String

    private let lock = NSLock()
    private var server: BrowserAgentHTTP.Server?
    private var _handler: (@Sendable (UUID, AgentBrowserTarget) async -> BrowserAgentHTTP.Response)?
    private var _threadHandler: ThreadLaunch.Handler?

    init(token: String = BrowserOpenEndpoint.randomToken()) {
        self.token = token
    }

    /// Answers a validated open request. Set by the app once a window exists.
    var handler: (@Sendable (UUID, AgentBrowserTarget) async -> BrowserAgentHTTP.Response)? {
        get { lock.lock(); defer { lock.unlock() }; return _handler }
        set { lock.lock(); _handler = newValue; lock.unlock() }
    }

    /// Answers a validated `gt thread` request. Set by the app once a window exists.
    var threadHandler: ThreadLaunch.Handler? {
        get { lock.lock(); defer { lock.unlock() }; return _threadHandler }
        set { lock.lock(); _threadHandler = newValue; lock.unlock() }
    }

    /// Port of the endpoint, or 0 before `start`.
    var port: Int {
        lock.lock(); defer { lock.unlock() }
        return server?.port ?? 0
    }

    /// `http://127.0.0.1:<port>`, or nil before `start`.
    var endpoint: String? {
        let port = port
        return port > 0 ? "http://127.0.0.1:\(port)" : nil
    }

    /// Binds a random loopback port (once). Returns whether it is running.
    @discardableResult
    func start() -> Bool {
        lock.lock()
        if server != nil { lock.unlock(); return true }
        lock.unlock()

        let candidate = BrowserAgentHTTP.Server { [weak self] request, respond in
            guard let self else { respond(.json(503, ["error": "stopped"])); return }
            _Concurrency.Task { respond(await self.respond(to: request, port: self.port)) }
        }
        guard candidate.start() != nil else { return false }
        lock.lock()
        server = candidate
        lock.unlock()
        return true
    }

    func stop() {
        lock.lock()
        let running = server
        server = nil
        lock.unlock()
        running?.stop()
    }

    /// The answer to `request` for an endpoint listening on `port`.
    func respond(to request: BrowserAgentHTTP.Request, port: Int) async -> BrowserAgentHTTP.Response {
        guard let host = request.headers["host"], host == "127.0.0.1:\(port)" || host == "localhost:\(port)" else {
            return .json(403, ["error": "unexpected Host header"])
        }
        // Browsers put Origin on cross-site requests; `gt` never does.
        guard request.headers["origin"] == nil else {
            return .json(403, ["error": "requests from web pages are not allowed"])
        }
        guard request.method == "POST", request.path == "/ghostties/browser/open" || request.path == ThreadControl.route else {
            return .json(404, ["error": "not found"])
        }
        guard Self.constantTimeEquals(request.headers["authorization"] ?? "", "Bearer \(token)") else {
            return .json(401, ["error": "missing or wrong token"])
        }
        if request.path == ThreadControl.route {
            return await ThreadLaunch.respond(body: request.body, handler: threadHandler)
        }
        guard let (sessionId, target) = AgentBrowserTarget.parse(body: request.body) else {
            return .json(400, ["error": "body must be {\"sessionId\": <uuid>, \"url\" or \"path\": <string>}"])
        }
        guard let handler else {
            return .json(503, ["error": "browser control is not ready"])
        }
        return await handler(sessionId, target)
    }

    /// Whether the app should start the process-wide endpoint by itself. Not
    /// under XCTest: a hosted test run launches the real app.
    static func shouldAutoStart(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        xctestLoaded: Bool = NSClassFromString("XCTestCase") != nil
    ) -> Bool {
        environment["XCTestConfigurationFilePath"] == nil && !xctestLoaded
    }

    /// Compares without stopping at the first differing byte, so response time
    /// does not leak how much of a guessed token was right.
    static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        var diff = x.count ^ y.count
        for i in 0..<max(x.count, y.count) {
            diff |= Int(i < x.count ? x[i] : 0) ^ Int(i < y.count ? y[i] : 0)
        }
        return diff == 0
    }

    static func randomToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            bytes = (0..<32).map { _ in UInt8.random(in: 0...255) }
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}
