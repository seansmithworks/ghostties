import AppKit
import SwiftUI
#if DEBUG
import DialkitmacOS
#endif

// MARK: - Canvas focus (study)
//
// With the terminal and its paired browser side by side, which card has the
// keys? Three candidate answers, switchable live in a DEBUG build's
// "Canvas focus" DialKit panel. Release reads no key and ships `.off`: the
// look the cards had before this study, unchanged.

/// How the focused canvas stands out from the other one.
enum CanvasFocusMode: String, CaseIterable {
    /// No treatment: both cards look the same.
    case off
    /// A: only the focused card casts the canvas shadow; the other sits flat
    /// behind a hairline edge.
    case lift
    /// B: the other card's content fades.
    case dim
    /// C: a ring on the focused card, in the selected session row's ink.
    case ring

    var label: String {
        switch self {
        case .off: "Off"
        case .lift: "A · Lift follows focus"
        case .dim: "B · Dim the other"
        case .ring: "C · Focus ring"
        }
    }
}

/// One of the two canvases a thread can show at once.
enum CanvasFocusCard: Equatable {
    case terminal
    case browser
}

/// What each card draws for one focus state.
struct CanvasFocusTreatment: Equatable {
    enum Edge: Equatable {
        case none
        /// A one-pixel line where the shadow was (mode A's flat card).
        case hairline
        /// The focus ring (mode C), this wide in points.
        case ring(width: CGFloat)
    }

    struct Card: Equatable {
        var castsShadow = true
        var contentOpacity: Double = 1
        var edge: Edge = .none

        /// Today's card: its shadow, full content, no edge.
        static let plain = Card()
    }

    var terminal: Card
    var browser: Card

    /// Both cards plain: the look with one canvas, with no canvas focused,
    /// and with the study off.
    static let unchanged = CanvasFocusTreatment(terminal: .plain, browser: .plain)
}

enum CanvasFocus {
    static let dimOpacityRange: ClosedRange<Double> = 0.3...1
    static let ringWidthRange: ClosedRange<Double> = 1...3

    /// The treatment for a focus state. Nothing changes unless both canvases
    /// are on screen and one of them holds the keys.
    static func treatment(
        mode: CanvasFocusMode,
        focused: CanvasFocusCard?,
        bothCanvasesShown: Bool,
        dimOpacity: Double,
        ringWidth: CGFloat
    ) -> CanvasFocusTreatment {
        guard bothCanvasesShown, let focused, mode != .off else { return .unchanged }
        var focusedCard = CanvasFocusTreatment.Card.plain
        var otherCard = CanvasFocusTreatment.Card.plain
        switch mode {
        case .off:
            break
        case .lift:
            otherCard.castsShadow = false
            otherCard.edge = .hairline
        case .dim:
            otherCard.contentOpacity = min(max(dimOpacity, dimOpacityRange.lowerBound), dimOpacityRange.upperBound)
        case .ring:
            let width = min(max(Double(ringWidth), ringWidthRange.lowerBound), ringWidthRange.upperBound)
            focusedCard.edge = .ring(width: CGFloat(width))
        }
        return focused == .terminal
            ? CanvasFocusTreatment(terminal: focusedCard, browser: otherCard)
            : CanvasFocusTreatment(terminal: otherCard, browser: focusedCard)
    }

    /// The canvas the window's first responder is in, if either.
    static func card(holding holder: BrowserPlacement.KeyHolder) -> CanvasFocusCard? {
        switch holder {
        case .terminalCard: .terminal
        case .browser: .browser
        case .nobody, .elsewhere: nil
        }
    }
}

// MARK: - Style

/// The study's values, read through one place. Release returns the shipped
/// expressions and reads nothing.
enum CanvasFocusStyle {
    static let defaultDimOpacity: Double = 0.55
    /// The selected session row's outline width (`SelectedRowOutline`).
    static var defaultRingWidth: CGFloat { SelectedRowOutline.strokeWidth }

    static func mode(defaults: UserDefaults = SidebarDialTuning.store) -> CanvasFocusMode {
        #if DEBUG
        if let raw = defaults.string(forKey: CanvasFocusTuning.modeKey), let mode = CanvasFocusMode(rawValue: raw) { return mode }
        #endif
        return .off
    }

    static func dimOpacity(defaults: UserDefaults = SidebarDialTuning.store) -> Double {
        #if DEBUG
        if let tuned = CanvasFocusTuning.number(CanvasFocusTuning.dimOpacityKey, defaults: defaults) { return tuned }
        #endif
        return defaultDimOpacity
    }

    static func ringWidth(defaults: UserDefaults = SidebarDialTuning.store) -> CGFloat {
        #if DEBUG
        if let tuned = CanvasFocusTuning.number(CanvasFocusTuning.ringWidthKey, defaults: defaults) { return CGFloat(tuned) }
        #endif
        return defaultRingWidth
    }

    /// The treatment for this window's focus state at the current dials.
    static func treatment(
        focused: CanvasFocusCard?,
        bothCanvasesShown: Bool,
        defaults: UserDefaults = SidebarDialTuning.store
    ) -> CanvasFocusTreatment {
        CanvasFocus.treatment(
            mode: mode(defaults: defaults),
            focused: focused,
            bothCanvasesShown: bothCanvasesShown,
            dimOpacity: dimOpacity(defaults: defaults),
            ringWidth: ringWidth(defaults: defaults)
        )
    }

    /// The ring's ink: the selected session row's outline, `inkSecondary` at
    /// its resting opacity (`SelectedRowOutlineShape`).
    static func ringColor(_ scheme: ColorScheme) -> CGColor {
        ChromeTheme.active(scheme).inkSecondary
            .withAlphaComponent(CGFloat(SelectedRowMix.restOutlineOpacity)).cgColor
    }

    /// Mode A's flat card edge: ink at the overlay sidebar panel's stroke
    /// opacity (`#00000026`), the canvas's one existing card hairline.
    static func hairlineColor(_ scheme: ColorScheme) -> CGColor {
        ChromeTheme.active(scheme).ink.withAlphaComponent(CGFloat(0x26) / 255.0).cgColor
    }

    /// The change between two focus states: the sidebar's quick hover
    /// response, critically damped (an opacity or colour change never
    /// overshoots, `SidebarUISpring`). nil under Reduce Motion: it snaps.
    static func animation(
        keyPath: String,
        reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    ) -> CASpringAnimation? {
        guard !reduceMotion else { return nil }
        let response = SidebarUISpring.hover.parameters().safeResponse
        let spring = CASpringAnimation(keyPath: keyPath)
        spring.mass = 1
        spring.stiffness = pow(2 * .pi / response, 2)
        spring.damping = 4 * .pi / response
        spring.initialVelocity = 0
        spring.duration = spring.settlingDuration
        return spring
    }
}

#if DEBUG
// MARK: - "Canvas focus" panel (DEBUG only)

/// DEBUG-only storage behind `CanvasFocusStyle`. Keys live in
/// `SidebarDialTuning.store`, so "Reset all panels" clears them too.
enum CanvasFocusTuning {
    static let modeKey = "ghostties.sidebarDial.canvasFocus.mode"
    static let dimOpacityKey = "ghostties.sidebarDial.canvasFocus.dimOpacity"
    static let ringWidthKey = "ghostties.sidebarDial.canvasFocus.ringWidth"

    static let allKeys: [String] = [modeKey, dimOpacityKey, ringWidthKey]

    /// A number dial's stored value, or nil while it isn't stored.
    static func number(_ key: String, defaults: UserDefaults) -> Double? {
        switch defaults.object(forKey: key) {
        case let stored as Double: return stored
        case let argument as String: return Double(argument)
        default: return nil
        }
    }
}

@available(macOS 14, *)
struct CanvasFocusDialKitTuningModel: Codable, Equatable {
    var mode: String
    var dimOpacity: Double
    var ringWidth: Double
}

@available(macOS 14, *)
@MainActor
enum CanvasFocusDialPanel: FocusedDialPanel {
    typealias Model = CanvasFocusDialKitTuningModel

    static let name = "Canvas focus"
    static let resetLabel = "Reset canvas focus"
    static var resetKeys: [String] { CanvasFocusTuning.allKeys }

    static func read(_ defaults: UserDefaults) -> Model {
        Model(
            mode: CanvasFocusStyle.mode(defaults: defaults).rawValue,
            dimOpacity: CanvasFocusStyle.dimOpacity(defaults: defaults),
            ringWidth: Double(CanvasFocusStyle.ringWidth(defaults: defaults))
        )
    }

    static func write(_ defaults: UserDefaults, from old: Model, to new: Model) {
        if old.mode != new.mode { defaults.set(new.mode, forKey: CanvasFocusTuning.modeKey) }
        if old.dimOpacity != new.dimOpacity { defaults.set(new.dimOpacity, forKey: CanvasFocusTuning.dimOpacityKey) }
        if old.ringWidth != new.ringWidth { defaults.set(new.ringWidth, forKey: CanvasFocusTuning.ringWidthKey) }
    }

    static var controls: [DialControl<Model>] {
        [
            .select(
                "mode", keyPath: \.mode, label: "Focus treatment",
                options: CanvasFocusMode.allCases.map { DialOption($0.rawValue, label: $0.label) }
            ),
            .slider("dimOpacity", keyPath: \.dimOpacity, label: "B · Other canvas opacity", range: CanvasFocus.dimOpacityRange, step: 0.01),
            .slider("ringWidth", keyPath: \.ringWidth, label: "C · Ring width", range: CanvasFocus.ringWidthRange, step: 0.25, unit: "pt"),
        ]
    }
}
#endif
