import Foundation
import Testing
@testable import Ghostty

/// The Release app's only door for `gt`: `POST /ghostties/browser/open` and
/// nothing else. Pure `respond(to:port:)`, plus one real-socket round trip.
struct BrowserOpenEndpointTests {
    private final class Flag: @unchecked Sendable { var value = false }

    private let port = 5151
    private let session = UUID()

    private func endpoint(handler: (@Sendable (UUID, AgentBrowserTarget) async -> BrowserAgentHTTP.Response)? = nil) -> BrowserOpenEndpoint {
        let endpoint = BrowserOpenEndpoint(token: "tok")
        endpoint.handler = handler ?? { _, _ in .json(200, ["browser": "Browser 1"]) }
        return endpoint
    }

    private func request(
        method: String = "POST", path: String = "/ghostties/browser/open",
        headers: [String: String] = [:], body: String? = nil
    ) -> BrowserAgentHTTP.Request {
        var all = ["host": "127.0.0.1:\(port)", "authorization": "Bearer tok"]
        for (key, value) in headers { all[key] = value }
        let payload = body ?? #"{"sessionId":"\#(session.uuidString)","url":"about:blank"}"#
        return BrowserAgentHTTP.Request(method: method, path: path, headers: all, body: Data(payload.utf8))
    }

    @Test func tokenComparisonIsExactAndConstantTimeShaped() {
        #expect(BrowserOpenEndpoint.constantTimeEquals("Bearer tok", "Bearer tok"))
        #expect(!BrowserOpenEndpoint.constantTimeEquals("Bearer tok", "Bearer toK"))
        #expect(!BrowserOpenEndpoint.constantTimeEquals("Bearer tok", "Bearer tok2"))
        #expect(!BrowserOpenEndpoint.constantTimeEquals("Bearer tok", ""))
        #expect(!BrowserOpenEndpoint.constantTimeEquals("", "x"))
        #expect(BrowserOpenEndpoint.constantTimeEquals("", ""))
    }

    @Test func aValidRequestReachesTheHandlerWithItsTarget() async {
        final class Seen: @unchecked Sendable { var value: (UUID, AgentBrowserTarget)? }
        let seen = Seen()
        let endpoint = endpoint { id, target in seen.value = (id, target); return .json(200, ["browser": "Browser 2"]) }

        let url = await endpoint.respond(to: request(), port: port)
        #expect(url.status == 200)
        #expect(seen.value?.0 == session)
        #expect(seen.value?.1 == .url("about:blank"))

        let path = await endpoint.respond(
            to: request(body: #"{"sessionId":"\#(session.uuidString)","path":"/tmp/site/quiz.html"}"#), port: port
        )
        #expect(path.status == 200)
        #expect(seen.value?.1 == .path("/tmp/site/quiz.html"))
    }

    @Test func aForeignHostIsRefusedBeforeAnythingElse() async {
        let called = Flag()
        let endpoint = endpoint { _, _ in called.value = true; return .json(200, [:]) }
        for host in ["evil.example:5151", "127.0.0.1:1", "127.0.0.1"] {
            let response = await endpoint.respond(to: request(headers: ["host": host]), port: port)
            #expect(response.status == 403, "Host \(host)")
        }
        #expect(!called.value)
    }

    @Test func anyOriginIsRefused() async {
        let called = Flag()
        let endpoint = endpoint { _, _ in called.value = true; return .json(200, [:]) }
        for origin in ["http://evil.example", "null", ""] {
            let response = await endpoint.respond(to: request(headers: ["origin": origin]), port: port)
            #expect(response.status == 403, "Origin \(origin)")
        }
        #expect(!called.value)
    }

    @Test func theTokenIsRequired() async {
        let called = Flag()
        let endpoint = endpoint { _, _ in called.value = true; return .json(200, [:]) }
        #expect(await endpoint.respond(to: request(headers: ["authorization": "Bearer nope"]), port: port).status == 401)
        #expect(await endpoint.respond(to: request(headers: ["authorization": "tok"]), port: port).status == 401)
        var bare = request()
        bare.headers.removeValue(forKey: "authorization")
        #expect(await endpoint.respond(to: bare, port: port).status == 401)
        #expect(!called.value)
    }

    @Test func nothingButTheOpenRouteExists() async {
        let endpoint = endpoint()
        for (method, path) in [
            ("GET", "/ghostties/browser/open"), ("POST", "/json/list"), ("GET", "/json/version"),
            ("POST", "/ghostties/browser/open/x"), ("POST", "/"), ("POST", "/devtools/browser/x"),
        ] {
            let response = await endpoint.respond(to: request(method: method, path: path), port: port)
            #expect(response.status == 404, "\(method) \(path)")
        }
    }

    @Test func aMalformedBodyIs400() async {
        let endpoint = endpoint()
        for body in [
            "", "{}", "not json", #"{"sessionId":"nope","url":"about:blank"}"#,
            #"{"sessionId":"\#(session.uuidString)"}"#,
            #"{"sessionId":"\#(session.uuidString)","url":"a","path":"/b"}"#,
        ] {
            #expect(await endpoint.respond(to: request(body: body), port: port).status == 400, "body \(body)")
        }
    }

    @Test func notReadyWithoutAHandler() async {
        let endpoint = BrowserOpenEndpoint(token: "tok")
        #expect(await endpoint.respond(to: request(), port: port).status == 503)
    }

    @Test func tokensAreRandomPerInstance() {
        #expect(BrowserOpenEndpoint().token != BrowserOpenEndpoint().token)
        #expect(BrowserOpenEndpoint().token.count == 64)
    }

    @Test func roundTripOverLoopbackAndForeignRequestsAreRefused() async throws {
        let endpoint = endpoint()
        #expect(endpoint.start())
        defer { endpoint.stop() }
        let base = try #require(endpoint.endpoint)

        func post(origin: String? = nil, token: String = "tok") async throws -> Int {
            var req = URLRequest(url: URL(string: "\(base)/ghostties/browser/open")!)
            req.httpMethod = "POST"
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if let origin { req.setValue(origin, forHTTPHeaderField: "Origin") }
            req.httpBody = Data(#"{"sessionId":"\#(session.uuidString)","url":"about:blank"}"#.utf8)
            let (_, response) = try await URLSession.shared.data(for: req)
            return (response as? HTTPURLResponse)?.statusCode ?? 0
        }
        #expect(try await post() == 200)
        #expect(try await post(token: "wrong") == 401)
        #expect(try await post(origin: "http://evil.example") == 403)
    }
}
