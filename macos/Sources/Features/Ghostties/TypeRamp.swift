import AppKit
import SwiftUI

/// Ghostties' type ramp: the one place a font size lives.
///
/// All SF: SF Pro for the UI, SF Mono for mono UI and anything quoting the
/// terminal. Every size and line height is even (DESIGN.md §3). Tracking is
/// 0 everywhere; SF applies its own optical tracking.
///
/// A view sets its type with `.typeRamp(.label, .medium)` (font plus the
/// role's line height) or, where a `Text` must stay a `Text` or AppKit needs
/// a font, `Font.ramp(_:_:)` / `TypeRole.nsFont(_:)`. A size a DialKit dial
/// tunes live passes it as `tuned:`; the dial's default is the role's size.
///
/// SF Symbols and drawn glyphs are not type: they size with `Font.icon(_:)`.
///
/// `FontSizeLintTests` fails on a font-size literal anywhere else in
/// `Features/Ghostties` or the fork's `Features/Settings` files.
enum TypeRole: CaseIterable {
    /// SF Pro 24/32 regular: the composer's query field.
    case title
    /// SF Pro 16/24 semibold (sheet and dialog titles) or regular (composer rows).
    case heading
    /// SF Pro 14/20 regular or medium: session and project names, task
    /// titles, menu items, buttons, sheet text.
    case body
    /// SF Pro 12/16 regular or medium: row subtitles, section and zone
    /// headers, sidebar actions, field labels, empty states.
    case label
    /// SF Pro 10/16 regular or medium: help text under fields, badges,
    /// uppercase tags, build info.
    case caption
    /// SF Mono 10/16 regular: key hints, priority glyphs, tiny mono marks.
    case monoCaption
    /// SF Mono 12/16 regular: timestamps, counts, meta lines, paths, args
    /// and keys in forms.
    case monoLabel
    /// SF Mono 14/20 regular or medium: UI that quotes terminal text (the
    /// popover command, the history browser). The terminal's own default.
    case terminal

    var size: CGFloat {
        switch self {
        case .title: 24
        case .heading: 16
        case .body, .terminal: 14
        case .label, .monoLabel: 12
        case .caption, .monoCaption: 10
        }
    }

    var lineHeight: CGFloat {
        switch self {
        case .title: 32
        case .heading: 24
        case .body, .terminal: 20
        case .label, .caption, .monoCaption, .monoLabel: 16
        }
    }

    var isMonospaced: Bool {
        switch self {
        case .monoCaption, .monoLabel, .terminal: true
        default: false
        }
    }

    /// The weight drawn: semibold only on `heading`; everywhere else it
    /// folds to medium.
    func resolved(_ weight: TypeWeight) -> TypeWeight {
        weight == .semibold && self != .heading ? .medium : weight
    }

    func font(_ weight: TypeWeight = .regular, tuned: CGFloat? = nil) -> Font {
        .system(
            size: tuned ?? size,
            weight: resolved(weight).fontWeight,
            design: isMonospaced ? .monospaced : .default
        )
    }

    func nsFont(_ weight: TypeWeight = .regular, tuned: CGFloat? = nil) -> NSFont {
        let pointSize = tuned ?? size
        let nsWeight = resolved(weight).nsFontWeight
        return isMonospaced
            ? .monospacedSystemFont(ofSize: pointSize, weight: nsWeight)
            : .systemFont(ofSize: pointSize, weight: nsWeight)
    }

    /// The room the role's line height adds to one line of its font: what
    /// `typeRamp` spends as `lineSpacing` between lines and splits as half
    /// above the first line and half below the last, so one line draws at
    /// exactly `lineHeight` and N wrapped lines at N × `lineHeight`. A tuned
    /// size keeps the role's line height (never less than the font's own).
    @MainActor
    func leading(_ weight: TypeWeight = .regular, tuned: CGFloat? = nil) -> CGFloat {
        max(0, lineHeight - TypeLineMeasure.drawnLineHeight(of: font(weight, tuned: tuned)))
    }
}

/// The height one line of a font draws at in SwiftUI, measured once per
/// font from a render.
///
/// Measured, not computed: SwiftUI lays a line out at whole points that no
/// font metric predicts (SF 14 draws 17 against an ascender − descender of
/// 16.49; SF 16 draws 19 where `NSLayoutManager.defaultLineHeight` says
/// 18; SF 10 draws 13 against 12). Rendering a one-line `Text` in the
/// font is the only number that matches what the ramp's text draws at.
@MainActor
enum TypeLineMeasure {
    private static var cache: [Font: CGFloat] = [:]

    static func drawnLineHeight(of font: Font) -> CGFloat {
        if let height = cache[font] { return height }
        let height = NSHostingView(rootView: Text(verbatim: "Hg").font(font).fixedSize()).fittingSize.height
        cache[font] = height
        return height
    }
}

/// The ramp's weights. Bold is not one: it draws medium, like semibold
/// outside `heading`.
enum TypeWeight {
    case regular, medium, semibold

    var fontWeight: Font.Weight {
        switch self {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        }
    }

    var nsFontWeight: NSFont.Weight {
        switch self {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        }
    }
}

extension Font {
    /// A ramp role's font, for a `Text` that must stay a `Text`.
    static func ramp(_ role: TypeRole, _ weight: TypeWeight = .regular, tuned: CGFloat? = nil) -> Font {
        role.font(weight, tuned: tuned)
    }

    /// An SF Symbol's or drawn glyph's size. Not type: an icon beside text
    /// takes that text's role size, even where it can. The size rounds to
    /// the nearest even point, so a derived size (`size * 0.8`) or a dial
    /// value can't draw odd.
    static func icon(_ size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        .system(size: evenIconSize(size), weight: weight, design: design)
    }

    /// `size` rounded to the nearest even point.
    static func evenIconSize(_ size: CGFloat) -> CGFloat {
        (size / 2).rounded() * 2
    }
}

extension View {
    /// A ramp role's font and line height: every line of its text sits in
    /// a box of the role's line height, one line or wrapped.
    @MainActor
    func typeRamp(_ role: TypeRole, _ weight: TypeWeight = .regular, tuned: CGFloat? = nil) -> some View {
        let leading = role.leading(weight, tuned: tuned)
        return font(role.font(weight, tuned: tuned))
            .lineSpacing(leading)
            .padding(.vertical, leading / 2)
    }
}
