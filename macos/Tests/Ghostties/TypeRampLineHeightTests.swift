import XCTest
import SwiftUI
@testable import Ghostty

/// A ramp role's line height is the height its text draws at: one line is
/// exactly the role's line height, and N wrapped lines are N times it.
/// Measured from a render (`NSHostingView`), not from font metrics.
@MainActor
final class TypeRampLineHeightTests: XCTestCase {
    /// Three words that each fill one line at `wrapWidth`, so the text wraps
    /// to exactly three lines in every role this test wraps.
    private static let threeWords = "Wrapping wrapping wrapping"
    private static let wrapWidth: CGFloat = 90

    private func height(_ role: TypeRole, _ weight: TypeWeight = .regular, _ text: String = "Hg", width: CGFloat? = nil) -> CGFloat {
        let view = Text(text)
            .typeRamp(role, weight)
            .frame(width: width, alignment: .leading)
            .fixedSize(horizontal: width == nil, vertical: true)
        let hosting = NSHostingView(rootView: view)
        hosting.layoutSubtreeIfNeeded()
        return hosting.fittingSize.height
    }

    func testOneLineIsTheRolesLineHeight() {
        XCTAssertEqual(height(.body), 20, "body: one line is 20")
        XCTAssertEqual(height(.label), 16, "label: one line is 16")
        XCTAssertEqual(height(.heading), 24, "heading: one line is 24")
        for role in TypeRole.allCases {
            for weight in [TypeWeight.regular, .medium, .semibold] {
                XCTAssertEqual(height(role, weight), role.lineHeight, "\(role) \(weight): one line")
            }
        }
    }

    func testWrappedLinesAreEachTheRolesLineHeight() {
        XCTAssertEqual(height(.body, .regular, Self.threeWords, width: Self.wrapWidth), 60, "body: three wrapped lines are 60")
        for role in TypeRole.allCases {
            XCTAssertEqual(height(role, .regular, "Hg\nHg\nHg"), 3 * role.lineHeight, "\(role): three lines")
        }
    }
}
