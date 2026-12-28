import Testing
@testable import Ghostty

/// The rest of the type ramp's guard reads source files and lives in
/// `cli/Tests/RepoGuardTests/FontSizeLintTests.swift`; this one needs `TypeRole`.
struct TypeRampTests {
    /// Every role's size and line height is even (the ramp's rule).
    @Test func rampIsEven() {
        for role in TypeRole.allCases {
            #expect(role.size.truncatingRemainder(dividingBy: 2) == 0, "\(role) size \(role.size) is odd")
            #expect(role.lineHeight.truncatingRemainder(dividingBy: 2) == 0, "\(role) line height \(role.lineHeight) is odd")
        }
    }
}
