import XCTest
@testable import Ghostty

final class ExpiringUndoManagerTests: XCTestCase {
    /// Releasing the targets calls back into the manager; this used to abort
    /// with an exclusivity violation.
    func testRemovingAllActionsWithEntriesPending() {
        let undo = ExpiringUndoManager()
        undo.groupsByEvent = false
        let target = NSObject()
        undo.beginUndoGrouping()
        undo.registerUndo(withTarget: target, expiresAfter: .seconds(60)) { _ in }
        undo.endUndoGrouping()

        undo.removeAllActions()

        XCTAssertFalse(undo.canUndo)
    }
}
