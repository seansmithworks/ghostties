import SwiftUI
import XCTest
import GhosttiesCore

/// A public type in GhosttiesCore that takes a platform type's name hides that
/// type in every file that imports the module, upstream code included. Each
/// bare name below stops compiling if that happens.
final class PlatformNameShadowingTests: XCTestCase {
    func testPlatformNamesStillMeanThePlatformTypes() {
        _ = Task<Void, Never>.self
        _ = Result<Void, Error>.self
        _ = Data.self
        _ = URL.self
        _ = Text.self
        _ = Color.self
        _ = Image.self
        _ = Font.self
        _ = Notification.self
    }
}
