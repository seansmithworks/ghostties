import CoreGraphics

/// Ghostties' spacing ramp: the one place a padding, gap or inset lives.
///
/// An 8pt grid with 4pt fine steps (DESIGN.md §5), plus one 2pt micro step
/// for chips and badges. Each token is named for its value, so
/// `.padding(.horizontal, Space.s12)` reads as 12. Hairlines (0, 0.5, 1)
/// stay bare numbers.
///
/// Sizes aren't tokens (a sheet is 420 wide); a literal `.frame` size lands
/// on a multiple of 4. Type sizes and line heights live in `TypeRamp.swift`.
///
/// `SpacingLintTests` fails on a spacing literal anywhere else in
/// `Features/Ghostties`.
enum Space {
    /// Micro: inside chips and badges only.
    static let s2: CGFloat = 2
    static let s4: CGFloat = 4
    static let s8: CGFloat = 8
    static let s12: CGFloat = 12
    static let s16: CGFloat = 16
    static let s24: CGFloat = 24
    static let s32: CGFloat = 32
    static let s40: CGFloat = 40
    static let s48: CGFloat = 48
    static let s64: CGFloat = 64
}
