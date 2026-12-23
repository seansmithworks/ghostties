import XCTest
@testable import GhosttiesCore

/// The rule for what a session's row says its agent is doing. These run in
/// CI; the app-hosted `SessionCoordinatorIndicatorStateTests` cover the same
/// rule through the coordinator, locally.
final class SessionActivityTests: XCTestCase {
    private let now = ContinuousClock.now

    private func ago(_ seconds: Int) -> ContinuousClock.Instant { now - .seconds(seconds) }

    private func indicator(
        _ activity: SessionActivity,
        status: SessionStatus = .running,
        reported: AgentReportedState? = nil,
        isAgent: Bool = false
    ) -> SessionIndicatorState {
        activity.indicator(status: status, reported: reported, isAgent: isAgent, now: now)
    }

    // MARK: - Status

    func testAStoppedSessionIsInactiveWhateverItWasDoing() {
        let busy = SessionActivity(lastOutputAt: now, processingStartedAt: ago(5), lastTitle: "Continue?")
        for status in [SessionStatus.completed, .exited, .killed] {
            XCTAssertEqual(indicator(busy, status: status, reported: .needsInput), .inactive)
        }
        XCTAssertEqual(indicator(busy, status: .error(exitCode: 1), reported: .busy), .error)
    }

    func testOnlyARunningSessionIsAlive() {
        XCTAssertTrue(SessionStatus.running.isAlive)
        for status in [SessionStatus.exited, .completed, .killed, .error(exitCode: 0)] {
            XCTAssertFalse(status.isAlive)
        }
    }

    // MARK: - Output

    func testRecentOutputIsProcessingUntilTheThreshold() {
        XCTAssertEqual(indicator(SessionActivity(lastOutputAt: ago(0))), .processing)
        XCTAssertEqual(indicator(SessionActivity(lastOutputAt: ago(1))), .processing)
        XCTAssertEqual(indicator(SessionActivity(lastOutputAt: ago(2))), .waiting, "the threshold itself is not recent")
    }

    func testThirtyMinutesOfContinuousOutputIsLongRunning() {
        XCTAssertEqual(indicator(SessionActivity(lastOutputAt: now, processingStartedAt: ago(1800))), .processing)
        XCTAssertEqual(indicator(SessionActivity(lastOutputAt: now, processingStartedAt: ago(1801))), .longRunning)
        XCTAssertEqual(
            indicator(SessionActivity(lastOutputAt: ago(10), processingStartedAt: ago(1801))), .waiting,
            "a long stretch that has gone quiet is not still running")
    }

    // MARK: - Silence

    func testASilentShellWaitsAndASilentAgentIsIdle() {
        XCTAssertEqual(indicator(SessionActivity(), isAgent: false), .waiting)
        XCTAssertEqual(indicator(SessionActivity(), isAgent: true), .idle)
    }

    func testAShellPromptIsIdleEvenUnderAPromptShapedTitle() {
        XCTAssertEqual(indicator(SessionActivity(isAtPrompt: true, lastTitle: "Overwrite file?")), .idle)
    }

    func testAPromptShapedTitleNeedsAttention() {
        let known = [
            "Proceed [Y/n]", "Proceed [y/N]", "Proceed [yes/no]", "Allow this", "Do you want to go on",
            "Press Enter to go on", "Confirm the change", "Waiting for you to approve", "Needs permission",
            "Go on (y)", "Go on (yes)",
        ]
        for title in known + ["yes?", "Overwrite file?", "Password:", "  Continue?  "] {
            XCTAssertEqual(indicator(SessionActivity(lastTitle: title), isAgent: true), .needsAttention, title)
        }
        for title in ["", "   ", "ok?", "a:", "building the app", "press enter to go on", "Allow"] {
            XCTAssertEqual(indicator(SessionActivity(lastTitle: title), isAgent: true), .idle, title)
        }
    }

    // MARK: - What the agent reports

    func testTheAgentsOwnReportWinsOverEverySignal() {
        let quiet = SessionActivity(isAtPrompt: true)
        let loud = SessionActivity(lastOutputAt: now, processingStartedAt: ago(5))
        XCTAssertEqual(indicator(quiet, reported: .busy), .processing)
        XCTAssertEqual(indicator(loud, reported: .idle), .idle)
        XCTAssertEqual(indicator(loud, reported: .needsInput), .needsAttention)
        XCTAssertEqual(indicator(loud, reported: .needsPermission), .needsAttention)
        XCTAssertEqual(indicator(loud, reported: .ended), .processing, "an ended report leaves it to the signals")
    }

    func testABusyReportIsLongRunningAfterThirtyMinutes() {
        XCTAssertEqual(indicator(SessionActivity(processingStartedAt: ago(1801)), reported: .busy), .longRunning)
        XCTAssertEqual(indicator(SessionActivity(processingStartedAt: ago(1800)), reported: .busy), .processing)
    }

    /// Both lookups cost the app something (a store read, a template search),
    /// and `indicator` runs for every row on every tick.
    func testLookupsHappenOnlyWhenTheAnswerDependsOnThem() {
        var reads: [String] = []
        func reported() -> AgentReportedState? { reads.append("reported"); return nil }
        func isAgent() -> Bool { reads.append("isAgent"); return true }

        _ = SessionActivity().indicator(status: .exited, reported: reported(), isAgent: isAgent(), now: now)
        XCTAssertEqual(reads, [])
        _ = SessionActivity(lastOutputAt: now).indicator(status: .running, reported: reported(), isAgent: isAgent(), now: now)
        XCTAssertEqual(reads, ["reported"])
        _ = SessionActivity().indicator(status: .running, reported: reported(), isAgent: isAgent(), now: now)
        XCTAssertEqual(reads, ["reported", "reported", "isAgent"])
    }

    // MARK: - Signals

    func testOutputLeavesThePromptAndStartsOneStretchOfWork() {
        var activity = SessionActivity(isAtPrompt: true)
        activity.noteOutput(title: "one", at: ago(60))
        activity.noteOutput(title: "two", at: now)

        XCTAssertFalse(activity.isAtPrompt)
        XCTAssertEqual(activity.lastOutputAt, now)
        XCTAssertEqual(activity.processingStartedAt, ago(60), "later output does not restart the stretch")
        XCTAssertEqual(activity.lastTitle, "two")
    }

    func testOutputWithoutATitleKeepsTheLastOne() {
        var activity = SessionActivity(lastTitle: "Overwrite file?")
        activity.noteOutput(title: nil, at: now)
        activity.noteOutput(title: "", at: now)
        XCTAssertEqual(activity.lastTitle, "Overwrite file?")
    }

    func testThePromptEndsTheStretchOfWork() {
        var activity = SessionActivity(lastOutputAt: ago(10), processingStartedAt: ago(2000))
        activity.notePromptReady()
        XCTAssertTrue(activity.isAtPrompt)
        XCTAssertNil(activity.processingStartedAt)
        XCTAssertEqual(activity.lastOutputAt, ago(10))
        XCTAssertEqual(indicator(activity), .idle)
    }

    func testATurnEndingClearsOnlyTheStretchOfWork() {
        var activity = SessionActivity(lastOutputAt: now, processingStartedAt: ago(2000), lastTitle: "t")
        activity.noteTurnEnded()
        XCTAssertEqual(activity, SessionActivity(lastOutputAt: now, lastTitle: "t"))
    }

    // MARK: - Aggregation

    func testProjectHeadersShowTheStateThatNeedsTheUserMost() {
        let ascending: [SessionIndicatorState] = [
            .inactive, .idle, .processing, .longRunning, .waiting, .needsAttention, .error,
        ]
        XCTAssertEqual(ascending.shuffled().sorted(), ascending)
    }
}
