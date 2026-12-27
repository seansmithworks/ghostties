import XCTest
@testable import Ghostty

@_silgen_name("GhosttiesStuckForks")
private func stuckForks(_ forks: Int32, _ threads: Int32) -> Int32

/// Starting a terminal forks the app, and the child must reach its program
/// with the browser loaded. If CEF cannot start, these FAIL rather than skip.
@MainActor
final class CEFForkSafetyTests: XCTestCase {
    override func setUp() async throws {
        CEFBridgeManager.initializeIfNeeded()
        try XCTUnwrap(CEFBridgeManager.isInitialized ? () : nil, "CEF did not initialize (this must fail, not skip)")
    }

    func testChromiumDoesNotOwnObjectDeallocation() throws {
        let method = try XCTUnwrap(class_getInstanceMethod(NSObject.self, NSSelectorFromString("dealloc")))
        var info = Dl_info()
        XCTAssertNotEqual(dladdr(unsafeBitCast(method_getImplementation(method), to: UnsafeRawPointer.self), &info), 0)
        let image = String(cString: info.dli_fname)
        XCTAssertFalse(image.contains("Chromium"), image)
    }

    func testAForkedChildNeverHangsReleasingAnObject() {
        // With Chromium's lock only a few of these get stuck.
        XCTAssertEqual(stuckForks(3000, 32), 0, "children stuck")
    }
}
