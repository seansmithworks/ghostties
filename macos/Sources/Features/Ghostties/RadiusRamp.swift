import CoreGraphics

/// Ghostties' corner-radius ramp: the one place a corner radius lives.
///
/// Four steps (DESIGN.md, Radius), each named for its value, so
/// `RoundedRectangle(cornerRadius: Radius.r6)` reads as 6. Nested shapes
/// stay concentric: the outer radius is the inner radius plus the padding
/// between them. Capsule, Circle and the `.continuous` style are not
/// radii and stay as they are.
///
/// `RadiusLintTests` fails on a corner-radius literal anywhere else in
/// `Features/Ghostties` or the fork's `Features/Settings` files.
enum Radius {
    /// Badges, chips, keycaps, small marks.
    static let r4: CGFloat = 4
    /// Controls and rows: the native macOS control radius.
    static let r6: CGFloat = 6
    /// Cards and fields.
    static let r8: CGFloat = 8
    /// Panels, sheets, popovers.
    static let r12: CGFloat = 12
}
