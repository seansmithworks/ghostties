import XCTest
@testable import Ghostty

/// Behavior tests for `TaskFileWatcher`. These exercise `DispatchSource`
/// vnode events and are inherently timing-sensitive — timeouts are set
/// generously for CI runners that may be loaded.
final class TaskFileWatcherTests: XCTestCase {
    var tmp: URL!

    override func setUpWithError() throws {
        tmp = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("ghostties-watcher-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    // MARK: - Helpers

    private func writeFile(_ name: String, contents: String = "x") throws {
        try contents.write(to: tmp.appendingPathComponent(name),
                           atomically: true, encoding: .utf8)
    }

    /// Await the next `onChange` fire. TaskFileWatcher always fires once on
    /// attach, so most tests skip that initial fire before the real assertion.
    private func makeWatcher(
        debounce: DispatchTimeInterval = .milliseconds(100),
        maxWait: DispatchTimeInterval = .seconds(1)
    ) -> (TaskFileWatcher, () -> Int) {
        var count = 0
        let lock = NSLock()
        let watcher = TaskFileWatcher(url: tmp, debounceInterval: debounce, maxWait: maxWait) {
            lock.lock()
            count += 1
            lock.unlock()
        }
        return (watcher, { lock.lock(); defer { lock.unlock() }; return count })
    }

    /// Spin the main runloop until `condition` returns true or `timeout` passes.
    /// Watcher fires onto `DispatchQueue.main.async`, so we must let the main
    /// loop process events.
    @discardableResult
    private func waitForCondition(
        timeout: TimeInterval,
        _ condition: () -> Bool
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        return condition()
    }

    // MARK: - Tests

    func testAttachFiresInitialCallback() throws {
        let (watcher, getCount) = makeWatcher()
        watcher.start()
        defer { watcher.stop() }

        XCTAssertTrue(waitForCondition(timeout: 2.0) { getCount() >= 1 },
                      "watcher should fire once on attach; count=\(getCount())")
    }

    func testNewFileFiresReload() throws {
        let (watcher, getCount) = makeWatcher()
        watcher.start()
        defer { watcher.stop() }

        // Swallow the on-attach fire.
        _ = waitForCondition(timeout: 2.0) { getCount() >= 1 }
        let before = getCount()

        try writeFile("new-file.md")
        XCTAssertTrue(waitForCondition(timeout: 2.0) { getCount() > before },
                      "expected watcher to fire after new file write; count=\(getCount())")
    }

    func testModifyExistingFileFiresReload() throws {
        // Create file up front so its creation isn't what triggers us.
        try writeFile("existing.md", contents: "v1")

        let (watcher, getCount) = makeWatcher()
        watcher.start()
        defer { watcher.stop() }
        _ = waitForCondition(timeout: 2.0) { getCount() >= 1 }
        let before = getCount()

        try writeFile("existing.md", contents: "v2-modified")
        XCTAssertTrue(waitForCondition(timeout: 2.0) { getCount() > before },
                      "expected watcher to fire after modify; count=\(getCount())")
    }

    func testDeleteFileFiresReload() throws {
        try writeFile("todelete.md")

        let (watcher, getCount) = makeWatcher()
        watcher.start()
        defer { watcher.stop() }
        _ = waitForCondition(timeout: 2.0) { getCount() >= 1 }
        let before = getCount()

        try FileManager.default.removeItem(at: tmp.appendingPathComponent("todelete.md"))
        XCTAssertTrue(waitForCondition(timeout: 2.0) { getCount() > before },
                      "expected watcher to fire after delete; count=\(getCount())")
    }

    func testDirectoryRecreateRecoversWatcher() throws {
        let (watcher, getCount) = makeWatcher()
        watcher.start()
        defer { watcher.stop() }
        _ = waitForCondition(timeout: 2.0) { getCount() >= 1 }
        let before = getCount()

        // Remove + recreate the directory. The watcher's retry loop should
        // reattach, fire its on-attach callback, and fire again on the
        // subsequent write.
        try FileManager.default.removeItem(at: tmp)
        // Give the watcher a moment to notice.
        _ = waitForCondition(timeout: 1.0) { false }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        XCTAssertTrue(waitForCondition(timeout: 5.0) { getCount() > before },
                      "watcher should reattach within 5s after dir recreate; count=\(getCount())")

        let afterRecreate = getCount()
        try writeFile("after-recreate.md")
        XCTAssertTrue(waitForCondition(timeout: 3.0) { getCount() > afterRecreate },
                      "reattached watcher should fire on subsequent writes")
    }

    /// Regression test for the fd single-owner invariant in `stopInternal()`.
    /// The cancel handler (added in G7, `52c321495`) captures `fd` by value
    /// and closes it itself; `stopInternal()` must clear the property the
    /// moment it hands off that close, or a later `stop()`/`deinit` call
    /// (source == nil, stale fd) closes the same descriptor a second time.
    func testStopAfterCancelDoesNotDoubleClose() throws {
        let (watcher, getCount) = makeWatcher()
        watcher.start()
        defer { watcher.stop() }

        XCTAssertTrue(waitForCondition(timeout: 2.0) { getCount() >= 1 },
                      "watcher should fire once on attach; count=\(getCount())")

        watcher.stop()
        let fdAfterFirstStop = watcher.debugDrainAndReadFD()
        XCTAssertEqual(fdAfterFirstStop, -1,
            "fd must be cleared once its close is handed to the cancel handler, " +
            "or a later stop()/deinit call will close it a second time")

        // Mirrors TaskStore.deinit racing an explicit stop(): a second
        // teardown call must be a safe no-op now that fd is already -1.
        watcher.stop()
        let fdAfterSecondStop = watcher.debugDrainAndReadFD()
        XCTAssertEqual(fdAfterSecondStop, -1)
    }

    /// A watcher on a hand-cranked clock: nothing fires until `advance`.
    private final class Rig {
        private let start = DispatchTime.now()
        private var elapsed = 0
        private var time: DispatchTime { start + .milliseconds(elapsed) }
        private var scheduled: [(deadline: DispatchTime, item: DispatchWorkItem)] = []
        private(set) var fires = 0
        var watcher: TaskFileWatcher?

        init(url: URL) {
            watcher = TaskFileWatcher(
                url: url, debounceInterval: .milliseconds(300), maxWait: .milliseconds(600),
                now: { [unowned self] in time },
                schedule: { [unowned self] _, deadline, item in scheduled.append((deadline, item)) },
                onChange: { [unowned self] in fires += 1 }
            )
        }

        func advance(milliseconds: Int) {
            elapsed += milliseconds
            let due = scheduled.filter { $0.deadline <= time }
            scheduled.removeAll { $0.deadline <= time }
            due.forEach { watcher?.debugRun($0.item) }
        }
    }

    /// Returns once everything already queued on main has run.
    private func drainMain() {
        let drained = expectation(description: "main queue drained")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 10)
    }

    func testSteadyEventsStillFireWithinMaxWait() {
        let rig = Rig(url: tmp)
        // Events closer together than the debounce, for several caps' worth.
        for _ in 0..<30 {
            rig.watcher?.debugSimulateEvent()
            rig.advance(milliseconds: 100)
        }
        drainMain()

        XCTAssertGreaterThan(rig.fires, 1, "steady events held the reload back")
    }

    /// An event just before the capped fire may be a file still being
    /// written, so a quiet-time fire follows, once.
    func testAnEventJustBeforeTheCapIsReadAgainOnceQuiet() {
        let rig = Rig(url: tmp)
        rig.watcher?.debugSimulateEvent()     // cap at 600
        rig.advance(milliseconds: 200)
        rig.watcher?.debugSimulateEvent()     // fire moves to 500
        rig.advance(milliseconds: 200)
        rig.watcher?.debugSimulateEvent()     // 400: too near the cap to move it
        rig.advance(milliseconds: 100)
        drainMain()
        XCTAssertEqual(rig.fires, 1, "the cap holds")

        rig.advance(milliseconds: 300)
        drainMain()
        XCTAssertEqual(rig.fires, 2, "the late event was never read after settling")

        rig.advance(milliseconds: 2_000)
        drainMain()
        XCTAssertEqual(rig.fires, 2, "it must not keep firing by itself")
    }

    func testQueuedCallbackDoesNotFireAfterStop() {
        let rig = Rig(url: tmp)
        rig.watcher?.debugSimulateEvent()
        rig.advance(milliseconds: 300)   // callback now queued on main
        rig.watcher?.stop()
        drainMain()

        XCTAssertEqual(rig.fires, 0)
    }

    func testQueuedCallbackDoesNotFireAfterDeinit() {
        let rig = Rig(url: tmp)
        rig.watcher?.debugSimulateEvent()
        rig.advance(milliseconds: 300)
        rig.watcher = nil
        drainMain()

        XCTAssertEqual(rig.fires, 0)
    }

    func testBurstOfWritesDebouncesToOneFire() throws {
        // Use a longer debounce so the burst clearly falls inside one window.
        // A large cap, so a slow machine can't split the burst.
        let (watcher, getCount) = makeWatcher(debounce: .milliseconds(300), maxWait: .seconds(30))
        watcher.start()
        defer { watcher.stop() }
        _ = waitForCondition(timeout: 2.0) { getCount() >= 1 }
        let before = getCount()

        // 5 writes back-to-back.
        for i in 0..<5 {
            try writeFile("burst-\(i).md")
        }

        // Wait past the debounce window plus slack.
        _ = waitForCondition(timeout: 1.5) { false }

        let after = getCount()
        let fired = after - before
        XCTAssertEqual(fired, 1,
                       "burst of 5 writes should debounce to ONE fire, got \(fired)")
    }
}
