import AppKit
import os
import XCTest
@testable import Ghostty

/// The first browser to open loads Chromium into an app that is already busy.
/// If CEF cannot start, these FAIL rather than skip.
@MainActor
final class BrowserFirstLoadTests: XCTestCase {
    /// A surface must never outlive the `ghostty_app_t` it was created from.
    private static var apps: [Ghostty.App] = []

    private var zoneNames: [String] {
        var zones: UnsafeMutablePointer<vm_address_t>?
        var count: UInt32 = 0
        guard malloc_get_all_zones(mach_task_self_, nil, &zones, &count) == KERN_SUCCESS, let zones else { return [] }
        return (0..<Int(count)).map { index in
            guard let zone = UnsafeMutablePointer<malloc_zone_t>(bitPattern: UInt(zones[index])),
                  let name = malloc_get_zone_name(zone) else { return "" }
            return String(cString: name)
        }
    }

    /// Chromium puts its allocator in front of the system's as it loads. Unless
    /// our stand-in zone is there first, it takes the system's away and puts it
    /// back last, and any thread that frees memory in between aborts the app.
    ///
    /// Loads it with terminals printing and text laying out on other threads, so
    /// without the stand-in this also crashes. To count, repeat it with
    /// `-test-iterations 30 -test-repetition-relaunch-enabled YES`.
    func testChromiumNeverTakesTheSystemAllocatorAway() async throws {
        if !CEFBridgeManager.isInitialized {
            XCTAssertEqual(zoneNames.first, "DelegatingDefaultZoneForPartitionAlloc")
            try await keepTheAppBusy()
        }
        defer { busy.withLock { $0 = false } }
        CEFBridgeManager.initializeIfNeeded()
        XCTAssertTrue(CEFBridgeManager.isInitialized, "CEF did not initialize (this must fail, not skip)")

        let zones = zoneNames
        XCTAssertEqual(zones.first, "PartitionAlloc", "\(zones)")
        XCTAssertFalse(zones.contains("DelegatingDefaultZoneForPartitionAlloc"), "CEF did not know the stand-in: \(zones)")
        let system = try XCTUnwrap(zones.lastIndex(of: "DefaultMallocZone"), "\(zones)")
        let purgeable = try XCTUnwrap(zones.firstIndex(of: "DefaultPurgeableMallocZone"), "\(zones)")
        XCTAssertLessThan(system, purgeable, "the system's zone was taken out and put back: \(zones)")
    }

    private let busy = OSAllocatedUnfairLock(initialState: true)

    private func keepTheAppBusy() async throws {
        let config = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).ghostty")
        try "command = /bin/sh -c 'while :; do ls -lR /usr/share/man; done'\nconfirm-close-surface = false\n"
            .write(to: config, atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(at: config) }
        let app = Ghostty.App(configPath: config.path)
        Self.apps.append(app)
        let ghostty = try XCTUnwrap(app.app)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = try XCTUnwrap(window.contentView)
        for index in 0..<3 {
            let surface = Ghostty.SurfaceView(ghostty, baseConfig: nil)
            surface.frame = NSRect(x: 400 * index, y: 0, width: 400, height: 800)
            content.addSubview(surface)
        }
        window.orderBack(nil)
        addTeardownBlock { @MainActor in
            content.subviews.forEach { $0.removeFromSuperview() }
            window.close()
        }
        for index in 0..<8 {
            Thread.detachNewThread { [busy] in
                let font = CTFontCreateWithName("Helvetica" as CFString, CGFloat(10 + index), nil)
                let text = NSAttributedString(string: String(repeating: "An agent is busy. ", count: 20), attributes: [.font: font])
                let path = CGPath(rect: CGRect(x: 0, y: 0, width: 200, height: 1000), transform: nil)
                while busy.withLock({ $0 }) {
                    autoreleasepool {
                        _ = CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(text), CFRange(), path, nil)
                    }
                }
            }
        }
        try await _Concurrency.Task.sleep(nanoseconds: 500_000_000)
    }

    /// By the time a page finds out the last launch died, Chromium has the
    /// profile open. Moved then, it puts up an alert and the app hangs.
    func testTheProfileIsNotMovedOnceChromiumHasItOpen() throws {
        let view = CEFBrowserView(frame: .zero, url: nil)
        XCTAssertTrue(CEFBridgeManager.isInitialized, "CEF did not initialize (this must fail, not skip)")
        let profile = try profileOfItsOwn()
        CEFBridgeManager.recordBrowserOpenAttempt() // by a launch that died

        // Chromium starts, and must find the old one gone already.
        XCTAssertTrue(CEFBridgeManager.startWithProfile(forTesting: {
            XCTAssertFalse(FileManager.default.fileExists(atPath: profile.appendingPathComponent("Cookies").path))
            try? "new".write(to: profile.appendingPathComponent("Cookies"), atomically: true, encoding: .utf8)
            return true
        }))
        XCTAssertTrue(CEFBridgeManager.priorLaunchLeftUnclearedAttempt)

        // What the page does about it.
        var reported: String?
        view.resetProfileDataAndRetry { moved, error in
            reported = moved
            XCTAssertNil(error)
        }
        XCTAssertEqual(try String(contentsOf: profile.appendingPathComponent("Cookies"), encoding: .utf8), "new")
        let moved = URL(fileURLWithPath: try XCTUnwrap(reported))
        XCTAssertEqual(try String(contentsOf: moved.appendingPathComponent("Cookies"), encoding: .utf8), "old")
        XCTAssertFalse(CEFBridgeManager.priorLaunchLeftUnclearedAttempt)
    }

    /// Chromium refuses to start while another copy of the app has the profile
    /// open. The next try must leave that profile where it is.
    func testAFailedStartIsNotACrash() throws {
        let profile = try profileOfItsOwn()
        XCTAssertFalse(CEFBridgeManager.startWithProfile(forTesting: {
            XCTAssertTrue(CEFBridgeManager.hasUnclearedBrowserOpenAttempt())
            return false
        }))
        XCTAssertFalse(CEFBridgeManager.hasUnclearedBrowserOpenAttempt(), "the next launch would reset the profile")

        // The other copy, whose marker is this same file.
        try "theirs".write(to: profile.appendingPathComponent("Cookies"), atomically: true, encoding: .utf8)
        CEFBridgeManager.recordBrowserOpenAttempt()
        _ = CEFBridgeManager.startWithProfile(forTesting: { false })
        XCTAssertEqual(try String(contentsOf: profile.appendingPathComponent("Cookies"), encoding: .utf8), "theirs")
    }

    /// In a temporary folder, with this process yet to look at it.
    private func profileOfItsOwn() throws -> URL {
        let support = FileManager.default.temporaryDirectory.appendingPathComponent("browser-first-load-\(UUID().uuidString)")
        CEFBridgeManager.testOverrideAppSupportBundleDirectory = support.path
        CEFBridgeManager.forgetProfileCheckForTesting()
        addTeardownBlock { @MainActor in
            CEFBridgeManager.testOverrideAppSupportBundleDirectory = nil
            CEFBridgeManager.forgetProfileCheckForTesting()
            CEFBridgeManager.acknowledgePriorLaunchAttemptHandled()
            try? FileManager.default.removeItem(at: support)
        }
        let profile = URL(fileURLWithPath: CEFBridgeManager.cefProfileDirectoryPath())
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        try "old".write(to: profile.appendingPathComponent("Cookies"), atomically: true, encoding: .utf8)
        return profile
    }
}
