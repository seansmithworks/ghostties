import SwiftUI
#if DEBUG
import DialkitmacOS
#endif

// MARK: - "Fold motion" panel (macOS 14+, DEBUG only)
//
// Tunes the idle fold's fade swap (`SidebarFoldMotion`) live in the DialKit
// inspector: the open curve (a template or the curve editor), whether the
// close is the open backwards, and a slow-mo for review. The values live
// in `SidebarDialTuning.store` under `SidebarFoldMotion.allKeys` and are
// read at each click (`SidebarFoldMotion.settings`), so a change lands on
// the next open or close. A Release build has no panel and reads the
// shipped `SidebarFoldMotion.Settings()`.
#if DEBUG
@available(macOS 14, *)
struct FoldMotionDialKitTuningModel: Codable, Equatable {
    var slowMo: String
    /// The open curve's template (`SidebarFoldMotion.Template`), or
    /// "Custom": read from the curve, never stored.
    var openTemplate: String
    var open: DialTransition
    var closeReversesOpen: Bool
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
        return Model(
            slowMo: Motion.slowMoOptions.first { $0.factor == s.slowMo }?.label ?? Motion.slowMoOptions[0].label,
            openTemplate: templateLabel(s.open, defaults),
            open: DialTransition(s.open),
            closeReversesOpen: s.closeReversesOpen
        )
    }

    static func write(_ defaults: UserDefaults, from old: Model, to new: Model) {
        func set<T: Equatable>(_ key: String, _ a: T, _ b: T, _ value: @autoclosure () -> Any) {
            guard a != b else { return }
            defaults.set(value(), forKey: key)
        }
        set(Motion.slowMoKey, old.slowMo, new.slowMo, Motion.slowMoOptions.first { $0.label == new.slowMo }?.factor ?? 1)
        set(Motion.openCurveKey, old.open, new.open, Motion.CurveSetting(new.open).stored)
        set(Motion.closeReversesOpenKey, old.closeReversesOpen, new.closeReversesOpen, new.closeReversesOpen)
        // A template picked writes its curve over the one shown; "Custom"
        // writes nothing (`derive` shows what the curve is).
        if old.openTemplate != new.openTemplate, let template = Motion.Template(rawValue: new.openTemplate) {
            let spring = SidebarUISpring.fold.parameters(defaults: defaults)
            defaults.set(template.setting(replacing: Motion.CurveSetting(new.open), spring: spring).stored, forKey: Motion.openCurveKey)
        }
    }

    /// The curve and its template as stored: a picked template's curve
    /// lands in the editor, and an edited curve reads as "Custom".
    static func derive(_ model: inout Model, defaults: UserDefaults) {
        let s = Motion.settings(defaults: defaults)
        model.open = DialTransition(s.open)
        model.openTemplate = templateLabel(s.open, defaults)
    }

    /// The template that draws `curve` against the "UI springs" panel's
    /// fold, or "Custom".
    static func templateLabel(_ curve: Motion.CurveSetting, _ defaults: UserDefaults) -> String {
        Motion.Template.matching(curve, spring: SidebarUISpring.fold.parameters(defaults: defaults))?.rawValue
            ?? Motion.Template.customLabel
    }

    private static var templateOptions: [String] { Motion.Template.allCases.map(\.rawValue) + [Motion.Template.customLabel] }

    static var controls: [DialControl<Model>] {
        [
            .select("slowMo", keyPath: \.slowMo, label: "Slow-mo", options: Motion.slowMoOptions.map(\.label)),
            .group("open", label: "Open", children: [
                .select("openTemplate", keyPath: \.openTemplate, label: "Template", options: templateOptions),
                .transition("openCurve", keyPath: \.open, label: "Curve"),
            ]),
            .group("close", label: "Close", children: [
                // Off: every header leaves together on the app's settle spring.
                .toggle("closeReversesOpen", keyPath: \.closeReversesOpen, label: "Reverse of open"),
            ]),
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
