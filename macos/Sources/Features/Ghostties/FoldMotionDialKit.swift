import SwiftUI
#if DEBUG
import DialkitmacOS
#endif

// MARK: - "Fold motion" panel (macOS 14+, DEBUG only)
//
// Picks and tunes the idle fold's open and close (`SidebarFoldMotion`)
// live in the DialKit inspector: the variant, the open and close curves,
// A to C's arc and stagger, and a slow-mo for review. The values live in
// `SidebarDialTuning.store` under `SidebarFoldMotion.allKeys` and are read
// at each click (`SidebarFoldMotion.settings`), so a change lands on the
// next open or close. A Release build has no panel and reads the shipped
// `SidebarFoldMotion.Settings()`.
#if DEBUG
@available(macOS 14, *)
struct FoldMotionDialKitTuningModel: Codable, Equatable {
    struct Travel: Codable, Equatable {
        var arc: Double
        /// Milliseconds.
        var stagger: Double
    }

    var variant: String
    var slowMo: String
    /// The open curve's template (`SidebarFoldMotion.Template`), or
    /// "Custom": read from the curve, never stored.
    var openTemplate: String
    var open: DialTransition
    var closeReversesOpen: Bool
    var closeSameAsOpen: Bool
    var closeTemplate: String
    var close: DialTransition
    var shareCurve: Bool
    var flat: Travel
    var fanOut: Travel
    var fanOutFanIn: Travel
}

@available(macOS 14, *)
@MainActor
enum FoldMotionDialPanel: FocusedDialPanel {
    typealias Model = FoldMotionDialKitTuningModel
    typealias Motion = SidebarFoldMotion

    static let name = "Fold motion"
    static let resetLabel = "Reset fold motion"
    static var resetKeys: [String] { Motion.allKeys }

    static func read(_ defaults: UserDefaults) -> Model {
        let s = Motion.settings(defaults: defaults)
        func travel(_ c: Motion.Settings.Choreography) -> Model.Travel {
            Model.Travel(arc: c.arc, stagger: (c.stagger * 1000).rounded())
        }
        return Model(
            variant: s.variant.rawValue,
            slowMo: Motion.slowMoOptions.first { $0.factor == s.slowMo }?.label ?? Motion.slowMoOptions[0].label,
            openTemplate: templateLabel(s.open, defaults),
            open: DialTransition(s.open),
            closeReversesOpen: s.closeReversesOpen,
            closeSameAsOpen: s.closeSameAsOpen,
            closeTemplate: templateLabel(s.close, defaults),
            close: DialTransition(s.close),
            shareCurve: s.shareCurve,
            flat: travel(s.flat),
            fanOut: travel(s.fanOut),
            fanOutFanIn: travel(s.fanOutFanIn)
        )
    }

    static func write(_ defaults: UserDefaults, from old: Model, to new: Model) {
        func set<T: Equatable>(_ key: String, _ a: T, _ b: T, _ value: @autoclosure () -> Any) {
            guard a != b else { return }
            defaults.set(value(), forKey: key)
        }
        set(Motion.variantKey, old.variant, new.variant, new.variant)
        set(Motion.slowMoKey, old.slowMo, new.slowMo, Motion.slowMoOptions.first { $0.label == new.slowMo }?.factor ?? 1)
        set(Motion.openCurveKey, old.open, new.open, Motion.CurveSetting(new.open).stored)
        set(Motion.closeReversesOpenKey, old.closeReversesOpen, new.closeReversesOpen, new.closeReversesOpen)
        set(Motion.closeSameAsOpenKey, old.closeSameAsOpen, new.closeSameAsOpen, new.closeSameAsOpen)
        set(Motion.closeCurveKey, old.close, new.close, Motion.CurveSetting(new.close).stored)
        // A template picked writes its curve over the one shown; "Custom"
        // writes nothing (`derive` shows what the curve is).
        let spring = SidebarUISpring.fold.parameters(defaults: defaults)
        for (key, a, b, curve) in [
            (Motion.openCurveKey, old.openTemplate, new.openTemplate, new.open),
            (Motion.closeCurveKey, old.closeTemplate, new.closeTemplate, new.close),
        ] where a != b {
            guard let template = Motion.Template(rawValue: b) else { continue }
            defaults.set(template.setting(replacing: Motion.CurveSetting(curve), spring: spring).stored, forKey: key)
        }
        set(Motion.shareCurveKey, old.shareCurve, new.shareCurve, new.shareCurve)
        for (variant, a, b) in [
            (Motion.Variant.flat, old.flat, new.flat),
            (.fanOut, old.fanOut, new.fanOut),
            (.fanOutFanIn, old.fanOutFanIn, new.fanOutFanIn),
        ] {
            set(Motion.arcKey(variant), a.arc, b.arc, b.arc)
            set(Motion.staggerKey(variant), a.stagger, b.stagger, b.stagger)
        }
    }

    /// Each curve and its template as stored: a picked template's curve
    /// lands in the editor, and an edited curve reads as "Custom".
    static func derive(_ model: inout Model, defaults: UserDefaults) {
        let s = Motion.settings(defaults: defaults)
        model.open = DialTransition(s.open)
        model.openTemplate = templateLabel(s.open, defaults)
        model.close = DialTransition(s.close)
        model.closeTemplate = templateLabel(s.close, defaults)
    }

    /// The template that draws `curve` against the "UI springs" panel's
    /// fold, or "Custom".
    static func templateLabel(_ curve: Motion.CurveSetting, _ defaults: UserDefaults) -> String {
        Motion.Template.matching(curve, spring: SidebarUISpring.fold.parameters(defaults: defaults))?.rawValue
            ?? Motion.Template.customLabel
    }

    private static var templateOptions: [String] { Motion.Template.allCases.map(\.rawValue) + [Motion.Template.customLabel] }

    private static func travel(_ variant: Motion.Variant, _ keyPath: WritableKeyPath<Model, Model.Travel>) -> DialControl<Model> {
        let id = Motion.arcKey(variant).components(separatedBy: ".").dropLast().last ?? "travel"
        return .group(id, label: variant.rawValue, children: [
            .slider("\(id)Arc", keyPath: keyPath.appending(path: \.arc), label: "Arc", range: -0.6...0.6, step: 0.01),
            .slider("\(id)Stagger", keyPath: keyPath.appending(path: \.stagger), label: "Stagger", range: 0...120, step: 5, unit: "ms"),
        ])
    }

    static var controls: [DialControl<Model>] {
        [
            .select("variant", keyPath: \.variant, label: "Variant", options: Motion.Variant.allCases.map(\.rawValue)),
            .select("slowMo", keyPath: \.slowMo, label: "Slow-mo", options: Motion.slowMoOptions.map(\.label)),
            .group("open", label: "Open", children: [
                .select("openTemplate", keyPath: \.openTemplate, label: "Template", options: templateOptions),
                .transition("openCurve", keyPath: \.open, label: "Curve"),
            ]),
            .group("close", label: "Close", children: [
                // On: the open backwards, on every variant; the controls
                // below it apply only with it off.
                .toggle("closeReversesOpen", keyPath: \.closeReversesOpen, label: "Reverse of open (overrides close curve)"),
                .toggle("closeSameAsOpen", keyPath: \.closeSameAsOpen, label: "Same as open"),
                .select("closeTemplate", keyPath: \.closeTemplate, label: "Template", options: templateOptions),
                .transition("closeCurve", keyPath: \.close, label: "Curve"),
            ]),
            // Off: D runs 250/150 ms and E 180/120 ms on ease-out, as specced.
            .toggle("shareCurve", keyPath: \.shareCurve, label: "D and E share the curves"),
            travel(.flat, \.flat),
            travel(.fanOut, \.fanOut),
            travel(.fanOutFanIn, \.fanOutFanIn),
        ]
    }
}

/// The panel's curve and the model's, term for term (`SidebarFoldMotion.CurveSetting`).
@available(macOS 14, *)
extension DialTransition {
    init(_ setting: SidebarFoldMotion.CurveSetting) {
        switch setting {
        case let .bezier(x1, y1, x2, y2, duration):
            self = .easing(duration: duration, bezier: DialBezier(x1: x1, y1: y1, x2: x2, y2: y2))
        case let .spring(duration, bounce):
            self = .spring(.time(duration: duration, bounce: bounce))
        case let .physics(stiffness, damping, mass):
            self = .spring(.physics(stiffness: stiffness, damping: damping, mass: mass))
        }
    }
}

@available(macOS 14, *)
extension SidebarFoldMotion.CurveSetting {
    init(_ transition: DialTransition) {
        switch transition {
        case let .easing(duration, b):
            self = .bezier(x1: b.x1, y1: b.y1, x2: b.x2, y2: b.y2, duration: duration)
        case let .spring(.time(duration, bounce)):
            self = .spring(duration: duration, bounce: bounce)
        case let .spring(.physics(stiffness, damping, mass)):
            self = .physics(stiffness: stiffness, damping: damping, mass: mass)
        }
    }
}
#endif
