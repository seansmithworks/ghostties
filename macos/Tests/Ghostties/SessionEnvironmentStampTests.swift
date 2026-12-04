// IDE-ONLY: not currently exercised in CI macos job (build-only).
// Run via Xcode Cmd+U or xcodebuild test locally.
import XCTest
import GhosttiesCore
@testable import Ghostty

/// Phase 0 of the session-row-status plan: every spawned session's
/// environment is stamped with `GHOSTTIES_SESSION_ID`, unconditionally,
/// including plain shell templates (`command == nil`) which never go
/// through the launcher-script path.
final class SessionEnvironmentStampTests: XCTestCase {

    func testShellTemplateStampsGhosttiesSessionId() {
        let id = UUID()

        let result = SessionCoordinator.spawnEnvironment(
            template: .shell,
            taskFilePath: nil,
            taskId: nil,
            extra: [:],
            sessionId: id
        )

        XCTAssertEqual(result["GHOSTTIES_SESSION_ID"], id.uuidString)
    }

    /// The `extra` overlay runs last, so an existing caller (e.g. the
    /// review-session `GHOSTTIES_TEMPLATE` override) can still win against
    /// the stamp if it explicitly sets the same key.
    func testExtraEnvironmentCanOverrideSessionIdStamp() {
        let id = UUID()

        let result = SessionCoordinator.spawnEnvironment(
            template: .shell,
            taskFilePath: nil,
            taskId: nil,
            extra: ["GHOSTTIES_SESSION_ID": "override"],
            sessionId: id
        )

        XCTAssertEqual(result["GHOSTTIES_SESSION_ID"], "override")
    }

    /// A terminal learns where the browser gateway is from its own
    /// environment; `gt browser open` reads exactly these two names.
    func testBrowserControlIsStampedWhenGiven() {
        let result = SessionCoordinator.spawnEnvironment(
            template: .shell,
            taskFilePath: nil,
            taskId: nil,
            extra: [:],
            sessionId: UUID(),
            browserControl: (endpoint: "http://127.0.0.1:5555", token: "tok")
        )

        XCTAssertEqual(result["GHOSTTIES_CDP_ENDPOINT"], "http://127.0.0.1:5555")
        XCTAssertEqual(result["GHOSTTIES_BROWSER_TOKEN"], "tok")
    }

    /// The Release app's open endpoint has its own names, distinct from the
    /// Debug gateway's, so a Debug and a Release terminal never confuse them.
    func testOpenControlIsStampedUnderItsOwnNames() {
        let result = SessionCoordinator.spawnEnvironment(
            template: .shell,
            taskFilePath: nil,
            taskId: nil,
            extra: [:],
            sessionId: UUID(),
            openControl: (endpoint: "http://127.0.0.1:6666", token: "otok")
        )

        XCTAssertEqual(result["GHOSTTIES_OPEN_ENDPOINT"], "http://127.0.0.1:6666")
        XCTAssertEqual(result["GHOSTTIES_OPEN_TOKEN"], "otok")
        XCTAssertNil(result["GHOSTTIES_CDP_ENDPOINT"])
        XCTAssertNil(result["GHOSTTIES_BROWSER_TOKEN"])
    }

    func testOpenControlIsAbsentWhenNil() {
        let result = SessionCoordinator.spawnEnvironment(
            template: .shell,
            taskFilePath: nil,
            taskId: nil,
            extra: [:],
            sessionId: UUID()
        )

        XCTAssertNil(result["GHOSTTIES_OPEN_ENDPOINT"])
        XCTAssertNil(result["GHOSTTIES_OPEN_TOKEN"])
    }

    func testBrowserControlIsAbsentWhenNil() {
        let result = SessionCoordinator.spawnEnvironment(
            template: .shell,
            taskFilePath: nil,
            taskId: nil,
            extra: [:],
            sessionId: UUID(),
            browserControl: nil
        )

        XCTAssertNil(result["GHOSTTIES_CDP_ENDPOINT"])
        XCTAssertNil(result["GHOSTTIES_BROWSER_TOKEN"])
    }

    /// Guards against a regression where deleting the `GHOSTTIES_TASK_FILE`
    /// assignment in `spawnEnvironment` still passes the whole suite, because
    /// both existing tests use `.shell` (empty `environmentVariables`) with
    /// nil task overlays. This exercises template vars, task overlays, and
    /// the extra overlay together against the exact resulting dictionary.
    func testSpawnEnvironmentPreservesTemplateVarsTaskOverlaysAndExtra() {
        let id = UUID()
        let template = AgentTemplate(
            name: "Custom",
            kind: .shell,
            environmentVariables: ["FOO": "bar", "KEEP": "1"]
        )

        let result = SessionCoordinator.spawnEnvironment(
            template: template,
            taskFilePath: "/tmp/x.md",
            taskId: "t-1",
            extra: ["FOO": "override", "ONLY_EXTRA": "y"],
            sessionId: id
        )

        XCTAssertEqual(result["FOO"], "override")
        XCTAssertEqual(result["KEEP"], "1")
        XCTAssertEqual(result["GHOSTTIES_TASK_FILE"], "/tmp/x.md")
        XCTAssertEqual(result["GHOSTTIES_TASK_ID"], "t-1")
        XCTAssertEqual(result["ONLY_EXTRA"], "y")
        XCTAssertEqual(result["GHOSTTIES_SESSION_ID"], id.uuidString)
        XCTAssertEqual(result.count, 6)
    }
}
