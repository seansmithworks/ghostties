import AppKit
import SwiftUI
#if DEBUG
import DialkitmacOS
#endif

// MARK: - Canvas focus ring
//
// With the terminal and its paired browser side by side, a ring marks the
// card that holds the keys, in the selected session row's outline ink.
// A DEBUG build tunes its width and opacity in the "Canvas focus" DialKit
// panel; Release reads no key and draws the shipped values.

/// One of the two canvases a thread can show at once.
enum CanvasFocusCard: Equatable {
    case terminal
    case browser
}

/// The focus ring one card draws.
struct CanvasFocusRing: Equatable {
    var width: CGFloat
    var opacity: Double
}

/// Which card draws the ring: at most one.
struct CanvasFocusTreatment: Equatable {
    var terminal: CanvasFocusRing?
    var browser: CanvasFocusRing?

    /// No ring: one canvas on screen, or no canvas focused.
    static let noRing = CanvasFocusTreatment(terminal: nil, browser: nil)
}

enum CanvasFocus {
    static let ringWidthRange: ClosedRange<Double> = 1...3
    static let ringOpacityRange: ClosedRange<Double> = 0.2...1

    /// The ring for a focus state: on the focused card, only while both
    /// canvases are on screen.
    static func treatment(
        focused: CanvasFocusCard?,
        bothCanvasesShown: Bool,
        ringWidth: CGFloat,
        ringOpacity: Double
    ) -> CanvasFocusTreatment {
        guard bothCanvasesShown, let focused else { return .noRing }
        let ring = CanvasFocusRing(
            width: CGFloat(min(max(Double(ringWidth), ringWidthRange.lowerBound), ringWidthRange.upperBound)),
            opacity: min(max(ringOpacity, ringOpacityRange.lowerBound), ringOpacityRange.upperBound)
        )
        return focused == .terminal
            ? CanvasFocusTreatment(terminal: ring, browser: nil)
            : CanvasFocusTreatment(terminal: nil, browser: ring)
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

/// The ring's values, read through one place. Release returns the shipped
/// values and reads nothing.
enum CanvasFocusStyle {
    /// The selected session row's outline width (`SelectedRowOutline`).
    static var defaultRingWidth: CGFloat { SelectedRowOutline.strokeWidth }
    /// The selected session row's outline opacity at rest (`SelectedRowMix`).
    static var defaultRingOpacity: Double { SelectedRowMix.restOutlineOpacity }

    static func ringWidth(defaults: UserDefaults = SidebarDialTuning.store) -> CGFloat {
        #if DEBUG
        if let tuned = CanvasFocusTuning.number(CanvasFocusTuning.ringWidthKey, defaults: defaults) { return CGFloat(tuned) }
        #endif
        return defaultRingWidth
    }

    static func ringOpacity(defaults: UserDefaults = SidebarDialTuning.store) -> Double {
        #if DEBUG
        if let tuned = CanvasFocusTuning.number(CanvasFocusTuning.ringOpacityKey, defaults: defaults) { return tuned }
        #endif
        return defaultRingOpacity
    }

    /// The ring for this window's focus state at the current values.
    static func treatment(
        focused: CanvasFocusCard?,
        bothCanvasesShown: Bool,
        defaults: UserDefaults = SidebarDialTuning.store
    ) -> CanvasFocusTreatment {
        CanvasFocus.treatment(
            focused: focused,
            bothCanvasesShown: bothCanvasesShown,
            ringWidth: ringWidth(defaults: defaults),
            ringOpacity: ringOpacity(defaults: defaults)
        )
    }

    /// The ring's ink: the selected session row's outline, `inkSecondary`
    /// (`SelectedRowOutlineShape`), at the ring's opacity.
    static func ringColor(_ scheme: ColorScheme, opacity: Double) -> CGColor {
        ChromeTheme.active(scheme).inkSecondary.withAlphaComponent(CGFloat(opacity)).cgColor
    }

    /// The ring moving between cards: the sidebar's quick hover response,
    /// critically damped (a colour change never overshoots,
    /// `SidebarUISpring`). nil under Reduce Motion: it snaps.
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
    static let ringWidthKey = "ghostties.sidebarDial.canvasFocus.ringWidth"
    static let ringOpacityKey = "ghostties.sidebarDial.canvasFocus.ringOpacity"

    static let allKeys: [String] = [ringWidthKey, ringOpacityKey]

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
    var ringWidth: Double
    var ringOpacity: Double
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
            ringWidth: Double(CanvasFocusStyle.ringWidth(defaults: defaults)),
            ringOpacity: CanvasFocusStyle.ringOpacity(defaults: defaults)
        )
    }

    static func write(_ defaults: UserDefaults, from old: Model, to new: Model) {
        if old.ringWidth != new.ringWidth { defaults.set(new.ringWidth, forKey: CanvasFocusTuning.ringWidthKey) }
        if old.ringOpacity != new.ringOpacity { defaults.set(new.ringOpacity, forKey: CanvasFocusTuning.ringOpacityKey) }
    }

    static var controls: [DialControl<Model>] {
        [
            .slider("ringWidth", keyPath: \.ringWidth, label: "Ring width (ships 1)", range: CanvasFocus.ringWidthRange, step: 0.25, unit: "pt"),
            .slider("ringOpacity", keyPath: \.ringOpacity, label: "Ring opacity (ships 0.4)", range: CanvasFocus.ringOpacityRange, step: 0.01),
        ]
    }
}
#endif
