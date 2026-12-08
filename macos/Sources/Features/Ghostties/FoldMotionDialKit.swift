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
    var openPreset: String
    var openDuration: Double
    var closeSameAsOpen: Bool
    var closePreset: String
    var closeDuration: Double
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
            openPreset: s.openPreset.rawValue,
            openDuration: s.openDuration,
            closeSameAsOpen: s.closeSameAsOpen,
            closePreset: s.closePreset.rawValue,
            closeDuration: s.closeDuration,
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
        set(Motion.openPresetKey, old.openPreset, new.openPreset, new.openPreset)
        set(Motion.openDurationKey, old.openDuration, new.openDuration, new.openDuration)
        set(Motion.closeSameAsOpenKey, old.closeSameAsOpen, new.closeSameAsOpen, new.closeSameAsOpen)
        set(Motion.closePresetKey, old.closePreset, new.closePreset, new.closePreset)
        set(Motion.closeDurationKey, old.closeDuration, new.closeDuration, new.closeDuration)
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

    private static func travel(_ variant: Motion.Variant, _ keyPath: WritableKeyPath<Model, Model.Travel>) -> DialControl<Model> {
        let id = Motion.arcKey(variant).components(separatedBy: ".").dropLast().last ?? "travel"
        return .group(id, label: variant.rawValue, children: [
            .slider("\(id)Arc", keyPath: keyPath.appending(path: \.arc), label: "Arc", range: -0.6...0.6, step: 0.01),
            .slider("\(id)Stagger", keyPath: keyPath.appending(path: \.stagger), label: "Stagger", range: 0...120, step: 5, unit: "ms"),
        ])
    }

    static var controls: [DialControl<Model>] {
        let presets = Motion.Preset.allCases.map(\.rawValue)
        return [
            .select("variant", keyPath: \.variant, label: "Variant", options: Motion.Variant.allCases.map(\.rawValue)),
            .select("slowMo", keyPath: \.slowMo, label: "Slow-mo", options: Motion.slowMoOptions.map(\.label)),
            .group("open", label: "Open", children: [
                .select("openPreset", keyPath: \.openPreset, label: "Curve", options: presets),
                // Springs run on the app's fold spring ("UI springs").
                .slider("openDuration", keyPath: \.openDuration, label: "Duration (eases only)", range: 0.05...1, step: 0.01, unit: "s"),
            ]),
            .group("close", label: "Close", children: [
                .toggle("closeSameAsOpen", keyPath: \.closeSameAsOpen, label: "Same as open"),
                .select("closePreset", keyPath: \.closePreset, label: "Curve", options: presets),
                .slider("closeDuration", keyPath: \.closeDuration, label: "Duration (eases only)", range: 0.05...1, step: 0.01, unit: "s"),
            ]),
            // Off: D runs 250/150 ms and E 180/120 ms on ease-out, as specced.
            .toggle("shareCurve", keyPath: \.shareCurve, label: "D and E share the curves"),
            travel(.flat, \.flat),
            travel(.fanOut, \.fanOut),
            travel(.fanOutFanIn, \.fanOutFanIn),
        ]
    }
}
#endif
