import AppKit
import SwiftUI

/// The idle fold's open and close (`SidebarIdleFold`): the fade swap Sean
/// picked from his motion study of 2026-12-07
/// (`drafts/2026-12-07-sidebar-motion-study/`, variant E).
///
/// Nothing travels. Opening, the folded row's tile stack fades out as "N
/// Projects" fades in where it was, the chevron turns down, and each idle
/// header fades in where it lives, rising 4pt and growing from 96%, on the
/// open curve, one stagger step after the header before it; its name and
/// count rise in over the last 40% of its progress. The close is the open
/// played backwards in time ("Reverse of open"); with that off, every
/// header leaves together on the app's settle spring and the labels go at
/// once.
///
/// Everything here is pure: it maps a time to where things are. The views
/// read it through a `Run`, one click's motion (`IdleProjectsFoldRow`,
/// `ProjectAccordionHeader`, `RecentsListView`). The Dev build tunes the
/// open curve, the reverse and a slow-mo in the "Fold motion" DialKit
/// panel. Reduce Motion, or the rail: there is no run, so the fold snaps,
/// as `SidebarUISpring` does.
enum SidebarFoldMotion {

    // MARK: Curves

    /// A timing curve: progress 0 to 1 over time, which a spring may
    /// overshoot.
    enum Curve: Equatable {
        /// A CSS cubic-bezier over `duration` seconds.
        case bezier(x1: Double, y1: Double, x2: Double, y2: Double, duration: Double)
        /// Apple's terms (`SidebarUISpring.Parameters`): `response` is the
        /// undamped period in seconds, `dampingFraction` 1 never overshoots.
        case spring(response: Double, dampingFraction: Double)

        /// Progress `t` seconds in: 0 before the start.
        func value(at t: Double) -> Double {
            guard t > 0 else { return 0 }
            switch self {
            case let .bezier(x1, y1, x2, y2, duration):
                return SidebarFoldMotion.bezier(x1, y1, x2, y2, at: t / max(duration, 0.01))
            case let .spring(response, dampingFraction):
                return SidebarFoldMotion.spring(response: response, dampingFraction: dampingFraction, at: t)
            }
        }

        /// How long it runs: a bezier's duration, a spring's time to settle
        /// within 0.5% of its rest (at most 10 s, for a heavily damped or
        /// barely damped spring).
        var duration: Double {
            switch self {
            case let .bezier(_, _, _, _, duration):
                return max(duration, 0.01)
            case .spring:
                var last = 0.0
                var t = 0.0
                while t < 10 {
                    if abs(1 - value(at: t)) > 0.005 { last = t }
                    t += 0.005
                }
                return last + 0.005
            }
        }
    }

    /// A curve as the panel edits it: DialKit's transition, which is an
    /// ease (any cubic-bezier over a duration) or a spring, in its simple
    /// (duration and bounce) or advanced (stiffness, damping and mass)
    /// terms. Kept in those terms so the panel shows what was set; runs as
    /// a `Curve`.
    enum CurveSetting: Equatable {
        case bezier(x1: Double, y1: Double, x2: Double, y2: Double, duration: Double)
        /// DialKit's simple spring: `duration` is the period, `bounce` 0
        /// never overshoots.
        case spring(duration: Double, bounce: Double)
        /// DialKit's advanced spring.
        case physics(stiffness: Double, damping: Double, mass: Double)

        /// The curve it runs, in Apple's terms. DialKit resolves a simple
        /// spring to stiffness (2π/duration)², damping 2(1 - bounce)√k,
        /// mass 1, which is response `duration`, damping fraction
        /// `1 - bounce`; an advanced one is response 2π√(m/k), damping
        /// fraction c/(2√(km)). Out-of-range values are held as DialKit
        /// holds them, so what runs is what its graph draws.
        var curve: Curve {
            switch self {
            case let .bezier(x1, y1, x2, y2, duration):
                return .bezier(x1: x1, y1: y1, x2: x2, y2: y2, duration: duration)
            case let .spring(duration, bounce):
                let d = duration.isFinite && duration > 0 ? max(duration, 0.1) : 0.1
                let b = bounce.isFinite ? min(max(bounce, 0), 1) : 0
                return .spring(response: d, dampingFraction: 1 - b)
            case let .physics(stiffness, damping, mass):
                let k = stiffness.isFinite && stiffness > 0 ? stiffness : 1
                let c = damping.isFinite && damping >= 0 ? damping : 1
                let m = mass.isFinite && mass > 0 ? mass : 0.1
                return .spring(response: 2 * Double.pi * (m / k).squareRoot(), dampingFraction: c / (2 * (k * m).squareRoot()))
            }
        }

        /// As stored: the case's name, then its numbers, space-separated
        /// (`"bezier 0.77 0 0.175 1 0.3"`), so a launch argument can set it.
        var stored: String {
            let parts: [Double]
            let name: String
            switch self {
            case let .bezier(x1, y1, x2, y2, duration): (name, parts) = ("bezier", [x1, y1, x2, y2, duration])
            case let .spring(duration, bounce): (name, parts) = ("spring", [duration, bounce])
            case let .physics(stiffness, damping, mass): (name, parts) = ("physics", [stiffness, damping, mass])
            }
            return ([name] + parts.map { String($0) }).joined(separator: " ")
        }

        init?(stored: String) {
            let words = stored.split(separator: " ")
            guard let name = words.first else { return nil }
            let n = words.dropFirst().compactMap { Double($0) }
            guard n.count == words.count - 1 else { return nil }
            switch (name, n.count) {
            case ("bezier", 5): self = .bezier(x1: n[0], y1: n[1], x2: n[2], y2: n[3], duration: n[4])
            case ("spring", 2): self = .spring(duration: n[0], bounce: n[1])
            case ("physics", 3): self = .physics(stiffness: n[0], damping: n[1], mass: n[2])
            default: return nil
            }
        }

        /// A bezier's duration; nil for a spring.
        var duration: Double? {
            if case let .bezier(_, _, _, _, duration) = self { return duration }
            return nil
        }

        /// The same curve, within the panel's rounding.
        func isClose(to other: CurveSetting) -> Bool {
            let a = numbers, b = other.numbers
            return a.name == b.name && zip(a.values, b.values).allSatisfy { abs($0 - $1) < 1e-3 }
        }

        private var numbers: (name: String, values: [Double]) {
            switch self {
            case let .bezier(x1, y1, x2, y2, duration): ("bezier", [x1, y1, x2, y2, duration])
            case let .spring(duration, bounce): ("spring", [duration, bounce])
            case let .physics(stiffness, damping, mass): ("physics", [stiffness, damping, mass])
            }
        }

        /// What the open ships (Sean, 2026-12-08): bezier (0.75, 0, 0.175, 1)
        /// over 0.2 s.
        static let shippedOpen = CurveSetting.bezier(x1: 0.75, y1: 0, x2: 0.175, y2: 1, duration: 0.2)

        /// The close with "Reverse of open" off: the app's settle
        /// (`SidebarUISpring.settle`), the fold spring's response,
        /// critically damped.
        static func settle(response: Double) -> CurveSetting {
            .spring(duration: response, bounce: 0)
        }
    }

    /// The panel's curve templates, open and close alike: the presets the
    /// panel picked from before it edited curves. Picking one writes its
    /// curve, which stays editable; which template a curve is reads back
    /// from the curve itself (`matching`), so an edited one is "Custom".
    enum Template: String, CaseIterable, Equatable {
        /// The fold's spring (`SidebarUISpring.fold`): overshoots by the
        /// "UI springs" panel's bounce.
        case springApp = "Spring (app)"
        /// The same spring critically damped (`SidebarUISpring.settle`).
        case settleApp = "Settle (app)"
        case easeOut = "Ease out"
        case easeInOut = "Ease in-out"
        case easeIn = "Ease in"
        case ease = "Ease"
        case linear = "Linear"

        /// What the panel shows for a curve no template draws.
        static let customLabel = "Custom"

        /// The template's curve. The springs run on `spring` (the "UI
        /// springs" panel's fold); the eases run over `duration`.
        func setting(duration: Double, spring: SidebarUISpring.Parameters) -> CurveSetting {
            switch self {
            case .springApp: .spring(duration: spring.safeResponse, bounce: 1 - spring.dampingFraction)
            case .settleApp: .settle(response: spring.safeResponse)
            case .easeOut: .bezier(x1: 0.23, y1: 1, x2: 0.32, y2: 1, duration: duration)
            case .easeInOut: .bezier(x1: 0.77, y1: 0, x2: 0.175, y2: 1, duration: duration)
            case .easeIn: .bezier(x1: 0.55, y1: 0, x2: 1, y2: 0.45, duration: duration)
            case .ease: .bezier(x1: 0.25, y1: 0.1, x2: 0.25, y2: 1, duration: duration)
            case .linear: .bezier(x1: 0, y1: 0, x2: 1, y2: 1, duration: duration)
            }
        }

        /// The template's curve in place of `current`: an ease keeps
        /// `current`'s duration when that is an ease too, else runs 0.3 s.
        func setting(replacing current: CurveSetting, spring: SidebarUISpring.Parameters) -> CurveSetting {
            setting(duration: current.duration ?? CurveSetting.shippedOpen.duration ?? 0.3, spring: spring)
        }

        /// The template that draws `setting`, or nil (Custom). An ease
        /// matches on its shape at any duration; a spring on its duration
        /// and bounce. Settle wins over Spring when the app's spring has
        /// no bounce, as they are then the same curve.
        static func matching(_ setting: CurveSetting, spring: SidebarUISpring.Parameters) -> Template? {
            let order: [Template] = [.settleApp] + allCases.filter { $0 != .settleApp }
            return order.first { $0.setting(replacing: setting, spring: spring).isClose(to: setting) }
        }
    }

    /// A CSS cubic-bezier's y at x (0 to 1): Newton's method on x, with a
    /// bisection fallback where the slope flattens.
    static func bezier(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, at x: Double) -> Double {
        guard x > 0 else { return 0 }
        guard x < 1 else { return 1 }
        let cx = 3 * x1, bx = 3 * (x2 - x1) - cx, ax = 1 - cx - bx
        let cy = 3 * y1, by = 3 * (y2 - y1) - cy, ay = 1 - cy - by
        func sampleX(_ u: Double) -> Double { ((ax * u + bx) * u + cx) * u }
        func sampleY(_ u: Double) -> Double { ((ay * u + by) * u + cy) * u }
        func slopeX(_ u: Double) -> Double { (3 * ax * u + 2 * bx) * u + cx }
        var u = x
        for _ in 0..<8 {
            let slope = slopeX(u)
            if abs(slope) < 1e-6 { break }
            u -= (sampleX(u) - x) / slope
        }
        if u < 0 || u > 1 || abs(sampleX(u) - x) > 1e-4 {
            var lo = 0.0, hi = 1.0
            u = x
            for _ in 0..<30 {
                if sampleX(u) < x { lo = u } else { hi = u }
                u = (lo + hi) / 2
            }
        }
        return sampleY(u)
    }

    /// A spring from 0 to 1 at rest, `t` seconds in.
    static func spring(response: Double, dampingFraction: Double, at t: Double) -> Double {
        guard t > 0 else { return 0 }
        let w0 = 2 * Double.pi / max(response, 0.01)
        let zeta = max(dampingFraction, 0.05)
        if zeta < 1 {
            let wd = w0 * (1 - zeta * zeta).squareRoot()
            return 1 - exp(-zeta * w0 * t) * (cos(wd * t) + (zeta * w0 / wd) * sin(wd * t))
        }
        if zeta - 1 < 1e-6 {
            return 1 - exp(-w0 * t) * (1 + w0 * t)
        }
        // Overdamped: two real roots, both decaying, no overshoot.
        let s = (zeta * zeta - 1).squareRoot()
        let r1 = -w0 * (zeta - s), r2 = -w0 * (zeta + s)
        return 1 - (r2 * exp(r1 * t) - r1 * exp(r2 * t)) / (r2 - r1)
    }

    // MARK: Settings

    /// Every dial the panel tunes, read once per run so a dial change lands
    /// on the next click.
    struct Settings: Equatable {
        var open: CurveSetting = .shippedOpen
        /// The close is the open played backwards in time (`Run.reversesOpen`).
        var closeReversesOpen = true
        /// The close with `closeReversesOpen` off: the fold spring's settle.
        var close: CurveSetting = .settle(response: SidebarUISpring.defaultResponse)
        /// Plays every run this many times slower, for review.
        var slowMo: Double = 1

        var openCurve: Curve { open.curve }
        var closeCurve: Curve { close.curve }
    }

    /// Seconds between one header's start and the next's.
    static let stagger = 0.05

    // MARK: Timing

    /// The open's delay for the header at `index`: 0, then one step, then
    /// 1.6 steps, each later header 0.6 of a step after the one before
    /// (the study's `[0, s, 1.6·s]`, carried on past three).
    static func delay(index: Int, step: Double) -> Double {
        index <= 0 ? 0 : step * (1 + 0.6 * Double(index - 1))
    }

    /// One click's motion: open or close, from `start`, with the dials as
    /// they were at the click.
    struct Run: Equatable {
        let id = UUID()
        let opening: Bool
        let start: Date
        let settings: Settings
        /// DEBUG capture: the run holds still this many seconds (of motion
        /// time) in.
        var frozenElapsed: Double?

        /// Motion time at `date`: wall time slowed by the slow-mo dial.
        func elapsed(at date: Date) -> Double {
            frozenElapsed ?? date.timeIntervalSince(start) / max(settings.slowMo, 1)
        }

        /// A close that is the open run backwards: at `t` every header is
        /// where the open had it at `T - t`, `T` the open's length, so the
        /// last header out is the first in and the labels sink as they rose.
        var reversesOpen: Bool { !opening && settings.closeReversesOpen }

        /// The header at `index` of `count`'s progress at motion time `t`:
        /// 0 folded, 1 open; a spring may overshoot either way.
        func progress(index: Int, count: Int, at t: Double) -> Double {
            if reversesOpen { return openProgress(index: index, at: openDuration(count: count) - t) }
            if opening { return openProgress(index: index, at: t) }
            return 1 - settings.closeCurve.value(at: t)
        }

        /// The open's progress for the header at `index`, `t` seconds in.
        private func openProgress(index: Int, at t: Double) -> Double {
            settings.openCurve.value(at: t - delay(index: index, step: SidebarFoldMotion.stagger))
        }

        /// The open's length for `count` headers.
        private func openDuration(count: Int) -> Double {
            settings.openCurve.duration + delay(index: max(count - 1, 0), step: SidebarFoldMotion.stagger)
        }

        /// Motion time until each of `count` headers has arrived.
        func duration(count: Int) -> Double {
            opening || reversesOpen ? openDuration(count: count) : settings.closeCurve.duration
        }

        /// Wall time until the run ends.
        func wallDuration(count: Int) -> Double { duration(count: count) * max(settings.slowMo, 1) }
    }

    // MARK: Placement

    /// How far a fading header rises into place, in points.
    static let fadeRise: CGFloat = 4
    /// A fading header's scale as it starts.
    static let fadeStartScale = 0.96
    /// A header's name and count reveal over its last 40%.
    static let labelRevealStart = 0.6
    /// The stack fades out this many times faster than the headers fade in.
    static let stackFadeRate = 1.8
    /// The chevron's turn may overshoot by a tenth on a spring, no more.
    static let chevronOvershoot = 1.1

    static func clamp(_ x: Double) -> Double { min(max(x, 0), 1) }

    /// Where a header's tile draws relative to its resting place.
    struct Place: Equatable {
        var offset: CGSize = .zero
        var scale: Double = 1
        var opacity: Double = 1
    }

    /// A header's tile at progress `p`: rising and growing in as it fades in.
    static func place(progress p: Double) -> Place {
        let c = clamp(p)
        return Place(
            offset: CGSize(width: 0, height: fadeRise * (1 - c)),
            scale: fadeStartScale + (1 - fadeStartScale) * c,
            opacity: c
        )
    }

    /// A header's name and count: hidden until it is 60% in, then in by
    /// the end; with `followsProgress` false (a close not reversing the
    /// open), gone the moment the close starts.
    static func labelReveal(progress p: Double, followsProgress: Bool) -> Double {
        followsProgress ? clamp((p - labelRevealStart) / (1 - labelRevealStart)) : 0
    }

    /// How far below its place a revealing label sits.
    static func labelRise(_ reveal: Double) -> CGFloat { fadeRise * (1 - reveal) }

    /// The stack's opacity: out well before the headers arrive.
    static func stackOpacity(_ progresses: [Double]) -> Double {
        guard !progresses.isEmpty else { return 1 }
        return 1 - clamp(progresses.reduce(0, +) / Double(progresses.count) * stackFadeRate)
    }

    /// The chevron's angle from `chevron.down`: -90 points right (folded),
    /// 0 down (open), following the first header.
    static func chevronAngle(_ p0: Double) -> Double {
        -90 + 90 * min(chevronOvershoot, max(0, p0))
    }
}

// MARK: - Dials

extension SidebarFoldMotion {
    static let openCurveKey = "ghostties.sidebarDial.foldMotion.openCurve"
    static let closeReversesOpenKey = "ghostties.sidebarDial.foldMotion.closeReversesOpen"
    static let slowMoKey = "ghostties.sidebarDial.foldMotion.slowMo"

    /// Every key the "Fold motion" panel writes.
    static let allKeys: [String] = [openCurveKey, closeReversesOpenKey, slowMoKey]

    /// The slow-mo choices, as the panel names them.
    static let slowMoOptions: [(label: String, factor: Double)] = [("1×", 1), ("2×", 2), ("4×", 4), ("8×", 8)]

    /// The dials as stored, each falling back to what ships: a Release
    /// build (or a Dev build nobody has tuned) reads `Settings()`, its
    /// close following the "UI springs" panel's fold response.
    static func settings(defaults: UserDefaults = SidebarDialTuning.store) -> Settings {
        var s = Settings()
        s.close = .settle(response: SidebarUISpring.fold.parameters(defaults: defaults).safeResponse)
        if let raw = defaults.string(forKey: openCurveKey), let c = CurveSetting(stored: raw) { s.open = c }
        s.closeReversesOpen = flag(closeReversesOpenKey, defaults) ?? s.closeReversesOpen
        s.slowMo = number(slowMoKey, defaults) ?? s.slowMo
        return s
    }

    /// A stored number, or one passed as a launch argument (a string).
    private static func number(_ key: String, _ defaults: UserDefaults) -> Double? {
        switch defaults.object(forKey: key) {
        case let stored as NSNumber: stored.doubleValue
        case let argument as String: Double(argument)
        default: nil
        }
    }

    private static func flag(_ key: String, _ defaults: UserDefaults) -> Bool? {
        switch defaults.object(forKey: key) {
        case let stored as Bool: stored
        case let argument as String: (argument as NSString).boolValue
        default: nil
        }
    }
}

// MARK: - What the views read

/// One idle header's part in a run, handed to its `ProjectAccordionHeader`
/// through the environment (`\.idleFoldHeaderMotion`); nil outside a run.
struct IdleFoldHeaderMotion: Equatable {
    var progress: Double
    /// The name and count follow `progress` (an open, or a close reversing
    /// it); false, they leave the moment a close starts.
    var labelsFollowProgress: Bool

    var labelReveal: Double { SidebarFoldMotion.labelReveal(progress: progress, followsProgress: labelsFollowProgress) }

    /// The header at `index` of the fold's `count` projects, `t` seconds
    /// into `run`.
    static func during(_ run: SidebarFoldMotion.Run, index: Int, count: Int, at t: Double) -> IdleFoldHeaderMotion {
        IdleFoldHeaderMotion(
            progress: run.progress(index: index, count: count, at: t),
            labelsFollowProgress: run.opening || run.reversesOpen
        )
    }
}

private struct IdleFoldHeaderMotionKey: EnvironmentKey {
    static let defaultValue: IdleFoldHeaderMotion? = nil
}

extension EnvironmentValues {
    var idleFoldHeaderMotion: IdleFoldHeaderMotion? {
        get { self[IdleFoldHeaderMotionKey.self] }
        set { self[IdleFoldHeaderMotionKey.self] = newValue }
    }
}

/// Puts one idle header in a run: each frame, its progress into the
/// environment (`\.idleFoldHeaderMotion`). Outside a run, nothing.
struct IdleFoldHeaderMotionScope: ViewModifier {
    let run: SidebarFoldMotion.Run?
    /// The header's place among the fold's `count` projects, which sets
    /// its timing.
    let index: Int
    let count: Int

    func body(content: Content) -> some View {
        if let run {
            TimelineView(.animation(paused: run.frozenElapsed != nil)) { context in
                content.environment(
                    \.idleFoldHeaderMotion,
                    .during(run, index: index, count: count, at: run.elapsed(at: context.date))
                )
            }
        } else {
            content
        }
    }
}

/// A header's tile in a run (`IdleFoldHeaderMotion`): fading in where it
/// rests (`SidebarFoldMotion.place`).
struct IdleFoldTileFade: ViewModifier {
    @Environment(\.idleFoldHeaderMotion) private var motion

    func body(content: Content) -> some View {
        if let motion {
            let place = SidebarFoldMotion.place(progress: motion.progress)
            content
                .scaleEffect(place.scale)
                .opacity(place.opacity)
                .offset(place.offset)
        } else {
            content
        }
    }
}

/// A header's name, chevron and count in a run: they rise in over the
/// last 40% of its progress and, unless the close reverses the open,
/// leave the moment a close starts.
struct IdleFoldLabelReveal: ViewModifier {
    @Environment(\.idleFoldHeaderMotion) private var motion

    func body(content: Content) -> some View {
        if let motion {
            let reveal = motion.labelReveal
            content
                .opacity(reveal)
                .offset(y: SidebarFoldMotion.labelRise(reveal))
        } else {
            content
        }
    }
}

/// Lays out the fold row's two faces, the stack and "N Projects", over one
/// another at their leading edges, `fraction` of the way from the first's
/// width to the second's.
struct IdleFoldFaceSwapLayout: Layout {
    var fraction: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let widths = sizes.map(\.width)
        let from = widths.first ?? 0
        let to = widths.count > 1 ? widths[1] : from
        return CGSize(width: from + (to - from) * fraction, height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: .unspecified)
        }
    }
}
