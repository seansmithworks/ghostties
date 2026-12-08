#if DEBUG
import DialkitmacOS
#endif
import XCTest
@testable import Ghostty

/// The idle fold's fade swap (`SidebarFoldMotion`): the shipped values,
/// the open's stagger, the reversed close, the fade and label reveal, the
/// dials and the panel.
final class SidebarFoldMotionTests: PrivateDefaultsTestCase {
    private typealias Motion = SidebarFoldMotion

    private func run(opening: Bool, configure: (inout Motion.Settings) -> Void = { _ in }) -> Motion.Run {
        var settings = Motion.Settings()
        configure(&settings)
        return Motion.Run(opening: opening, start: Date(), settings: settings)
    }

    private func progresses(_ run: Motion.Run, at t: Double, count: Int = 3) -> [Double] {
        (0..<count).map { run.progress(index: $0, count: count, at: t) }
    }

    // MARK: What ships

    /// Sean's pick (2026-12-08), in Release and in an untuned Dev build:
    /// the open runs bezier (0.75, 0, 0.175, 1) over 0.2 s, staggered 50 ms,
    /// and the close is the open backwards.
    func testShippedValuesAreSeansPick() {
        let s = Motion.settings(defaults: defaults)
        XCTAssertEqual(s, Motion.Settings())
        XCTAssertEqual(s.open, .bezier(x1: 0.75, y1: 0, x2: 0.175, y2: 1, duration: 0.2))
        XCTAssertEqual(s.openCurve, .bezier(x1: 0.75, y1: 0, x2: 0.175, y2: 1, duration: 0.2))
        XCTAssertTrue(s.closeReversesOpen)
        XCTAssertEqual(s.slowMo, 1)
        XCTAssertEqual(Motion.stagger, 0.05)
        // Three headers: 0.2 s plus the third's 80 ms delay, open and close alike.
        XCTAssertEqual(run(opening: true).duration(count: 3), 0.28, accuracy: 1e-9)
        XCTAssertEqual(run(opening: false).duration(count: 3), 0.28, accuracy: 1e-9)
    }

    // MARK: Stagger and order

    func testOpenStaggerIsZeroOneAndOnePointSixSteps() {
        XCTAssertEqual(Motion.delay(index: 0, step: 0.05), 0)
        XCTAssertEqual(Motion.delay(index: 1, step: 0.05), 0.05, accuracy: 1e-12)
        XCTAssertEqual(Motion.delay(index: 2, step: 0.05), 0.08, accuracy: 1e-12)
    }

    /// The open runs front to back: the first header is always ahead.
    func testTheOpenRunsFirstHeaderFirst() {
        let p = progresses(run(opening: true), at: 0.1)
        XCTAssertGreaterThan(p[0], p[1])
        XCTAssertGreaterThan(p[1], p[2])
    }

    func testRunsStartAtTheirStartAndEndAtTheirEnd() {
        let open = run(opening: true), close = run(opening: false)
        XCTAssertEqual(progresses(open, at: 0), [0, 0, 0])
        XCTAssertEqual(progresses(close, at: 0), [1, 1, 1])
        for p in progresses(open, at: open.duration(count: 3)) { XCTAssertEqual(p, 1, accuracy: 0.006) }
        for p in progresses(close, at: close.duration(count: 3)) { XCTAssertEqual(p, 0, accuracy: 0.006) }
    }

    // MARK: Reverse of open

    /// On (what ships), the close at `t` is the open at `T - t`: each
    /// header's progress, its tile's place, scale and opacity, its labels'
    /// reveal and rise, and the fold row's "N Projects", chevron and stack.
    /// Same length; last out, first in.
    func testCloseIsTheOpenPlayedBackwards() {
        let count = 5
        let open = run(opening: true), close = run(opening: false)
        XCTAssertTrue(close.reversesOpen)
        let total = open.duration(count: count)
        XCTAssertEqual(close.duration(count: count), total)
        for step in 0...40 {
            let t = total * Double(step) / 40
            XCTAssertEqual(
                IdleProjectsFoldRow.Face.during(close, at: t, count: count),
                IdleProjectsFoldRow.Face.during(open, at: total - t, count: count), "t \(t)"
            )
            for index in 0..<count {
                let c = IdleFoldHeaderMotion.during(close, index: index, count: count, at: t)
                let o = IdleFoldHeaderMotion.during(open, index: index, count: count, at: total - t)
                XCTAssertEqual(c, o, "t \(t) header \(index)")
                XCTAssertEqual(c.labelReveal, o.labelReveal)
                XCTAssertEqual(Motion.labelRise(c.labelReveal), Motion.labelRise(o.labelReveal))
                XCTAssertEqual(Motion.place(progress: c.progress), Motion.place(progress: o.progress))
            }
        }
        // Labels sink out over the close's start, as they rose at the open's end.
        XCTAssertEqual(IdleFoldHeaderMotion.during(close, index: 0, count: count, at: 0).labelReveal, 1)
        let p = (0..<count).map { close.progress(index: $0, count: count, at: total * 0.5) }
        XCTAssertLessThanOrEqual(p[count - 1], p[0], "last out, first in")
    }

    /// Off, every header leaves together on the fold spring's settle, and
    /// the labels go at once.
    func testReverseOffClosesTogetherOnTheSettle() {
        let close = run(opening: false) { $0.closeReversesOpen = false }
        XCTAssertFalse(close.reversesOpen)
        let p = progresses(close, at: 0.05)
        XCTAssertEqual(p[0], p[1])
        XCTAssertEqual(p[1], p[2])
        XCTAssertEqual(p[0], 1 - close.settings.closeCurve.value(at: 0.05))
        XCTAssertEqual(close.duration(count: 3), close.settings.closeCurve.duration)
        XCTAssertEqual(IdleFoldHeaderMotion.during(close, index: 0, count: 3, at: 0).labelReveal, 0)
    }

    // MARK: The fade

    func testAHeaderRisesGrowsAndFadesIn() {
        let start = Motion.place(progress: 0)
        XCTAssertEqual(start.offset, CGSize(width: 0, height: 4))
        XCTAssertEqual(start.scale, 0.96, accuracy: 1e-9)
        XCTAssertEqual(start.opacity, 0)
        XCTAssertEqual(Motion.place(progress: 1), Motion.Place())
    }

    func testLabelsRevealOverTheLastFortyPercentAndLeaveOnClose() {
        XCTAssertEqual(Motion.labelReveal(progress: 0.6, followsProgress: true), 0)
        XCTAssertEqual(Motion.labelReveal(progress: 0.8, followsProgress: true), 0.5, accuracy: 1e-9)
        XCTAssertEqual(Motion.labelReveal(progress: 1, followsProgress: true), 1)
        XCTAssertEqual(Motion.labelReveal(progress: 1, followsProgress: false), 0)
    }

    // MARK: Dials

    func testDialsAreReadBack() {
        defaults.set("bezier 0 0 1 1 0.3", forKey: Motion.openCurveKey)
        defaults.set(false, forKey: Motion.closeReversesOpenKey)
        defaults.set(4.0, forKey: Motion.slowMoKey)
        let s = Motion.settings(defaults: defaults)
        XCTAssertEqual(s.openCurve, .bezier(x1: 0, y1: 0, x2: 1, y2: 1, duration: 0.3))
        XCTAssertFalse(s.closeReversesOpen)
        XCTAssertEqual(s.slowMo, 4)
        XCTAssertEqual(Motion.Run(opening: true, start: Date(), settings: s).wallDuration(count: 1), 0.3 * 4, accuracy: 1e-9)
    }

    /// Untuned, the close with Reverse of open off follows the "UI
    /// springs" fold response.
    func testUntunedCloseFollowsTheFoldSpringResponse() {
        defaults.set(0.45, forKey: SidebarDialTuning.uiSpringResponseKey)
        XCTAssertEqual(Motion.settings(defaults: defaults).closeCurve, .spring(response: 0.45, dampingFraction: 1))
    }

    func testCurvesRoundTripThroughTheStore() {
        let curves: [Motion.CurveSetting] = [
            .bezier(x1: 0.3, y1: -0.2, x2: 0.6, y2: 1.4, duration: 0.42),
            .spring(duration: 0.5, bounce: 0.3),
            .physics(stiffness: 320, damping: 18, mass: 1.5),
        ]
        for curve in curves {
            defaults.set(curve.stored, forKey: Motion.openCurveKey)
            XCTAssertEqual(Motion.settings(defaults: defaults).open, curve)
        }
        XCTAssertNil(Motion.CurveSetting(stored: "spring 0.3"))
        XCTAssertNil(Motion.CurveSetting(stored: "bezier a b c d e"))
    }

    /// Reset clears every key the panel writes, and only those.
    func testResetClearsWhatThePanelWrites() {
        XCTAssertEqual(Set(Motion.allKeys), [Motion.openCurveKey, Motion.closeReversesOpenKey, Motion.slowMoKey])
    }

    // MARK: Springs

    /// A simple spring is DialKit's (2π/d)² stiffness and 2(1 - bounce)√k
    /// damping, which is Apple's response d and damping fraction 1 - bounce;
    /// an advanced one reads back to the same spring.
    func testSpringConversions() {
        XCTAssertEqual(Motion.CurveSetting.spring(duration: 0.4, bounce: 0.25).curve, .spring(response: 0.4, dampingFraction: 0.75))
        let k = pow(2 * Double.pi / 0.4, 2)
        guard case let .spring(response, dampingFraction) = Motion.CurveSetting.physics(stiffness: k, damping: 2 * 0.75 * k.squareRoot(), mass: 1).curve
        else { return XCTFail("not a spring") }
        XCTAssertEqual(response, 0.4, accuracy: 1e-12)
        XCTAssertEqual(dampingFraction, 0.75, accuracy: 1e-12)
        // Mass slows it: four times the mass, twice the period.
        guard case let .spring(heavy, _) = Motion.CurveSetting.physics(stiffness: k, damping: 10, mass: 4).curve
        else { return XCTFail("not a spring") }
        XCTAssertEqual(heavy, 0.8, accuracy: 1e-12)
    }

    /// Critically damped, bouncy and overdamped springs all come to rest
    /// at 1 by their duration; only the bouncy one overshoots.
    func testSpringsSettleToOne() {
        let cases: [(Motion.CurveSetting, overshoots: Bool)] = [
            (.spring(duration: 0.3, bounce: 0), false),
            (.spring(duration: 0.35, bounce: 0.5), true),
            (.physics(stiffness: 200, damping: 60, mass: 1), false),
        ]
        for (setting, overshoots) in cases {
            let curve = setting.curve
            let samples = stride(from: 0.0, through: curve.duration, by: 0.002).map { curve.value(at: $0) }
            XCTAssertEqual(curve.value(at: curve.duration), 1, accuracy: 0.005, "\(setting)")
            XCTAssertEqual(curve.value(at: curve.duration + 2), 1, accuracy: 0.005, "\(setting)")
            XCTAssertEqual(samples.max()! > 1.005, overshoots, "\(setting)")
            XCTAssertTrue(samples.allSatisfy { $0 >= -1e-9 }, "\(setting)")
        }
    }

    /// An overdamped spring creeps in slower than a critical one: the
    /// critical formula it used to run on arrived too soon.
    func testOverdampedSpringIsSlowerThanCritical() {
        let critical = Motion.Curve.spring(response: 0.3, dampingFraction: 1)
        let over = Motion.Curve.spring(response: 0.3, dampingFraction: 2)
        XCTAssertLessThan(over.value(at: 0.15), critical.value(at: 0.15))
        XCTAssertGreaterThan(over.duration, critical.duration)
        XCTAssertEqual(over.value(at: over.duration), 1, accuracy: 0.005)
    }

    // MARK: Panel

    #if DEBUG
    /// The panel shows the shipped open curve, and each curve it writes,
    /// ease or either spring, reads back as written.
    @MainActor
    func testPanelCurvesRoundTrip() throws {
        guard #available(macOS 14, *) else { throw XCTSkip("DialKit is macOS 14+") }
        typealias Panel = FoldMotionDialPanel
        let shipped = Panel.read(defaults)
        XCTAssertEqual(shipped.open, .easing(duration: 0.2, bezier: DialBezier(x1: 0.75, y1: 0, x2: 0.175, y2: 1)))
        XCTAssertTrue(shipped.closeReversesOpen)
        for transition: DialTransition in [
            .easing(duration: 0.55, bezier: DialBezier(x1: 0.2, y1: 0.9, x2: 0.4, y2: 1.2)),
            .spring(.time(duration: 0.45, bounce: 0.35)),
            .spring(.physics(stiffness: 260, damping: 22, mass: 1.2)),
        ] {
            let old = Panel.read(defaults)
            var new = old
            new.open = transition
            Panel.write(defaults, from: old, to: new)
            XCTAssertEqual(Panel.read(defaults).open, transition)
        }
    }

    /// The shipped curve is none of the templates (Ease in-out is 0.77, not
    /// 0.75), so the panel reads Custom until one is picked.
    @MainActor
    func testTheShippedOpenReadsAsCustom() throws {
        guard #available(macOS 14, *) else { throw XCTSkip("DialKit is macOS 14+") }
        XCTAssertEqual(FoldMotionDialPanel.read(defaults).openTemplate, Motion.Template.customLabel)
    }

    /// Each template picked writes its curve into the editor (against the
    /// "UI springs" fold for the springs) and reads back as that template.
    @MainActor
    func testPickingEachTemplateWritesItsCurve() throws {
        guard #available(macOS 14, *) else { throw XCTSkip("DialKit is macOS 14+") }
        typealias Panel = FoldMotionDialPanel
        let spring = SidebarUISpring.fold.parameters(defaults: defaults)
        for template in Motion.Template.allCases {
            let old = Panel.read(defaults)
            var new = old
            new.openTemplate = template.rawValue
            Panel.write(defaults, from: old, to: new)
            var shown = new
            Panel.derive(&shown, defaults: defaults)
            let curve = Motion.CurveSetting(shown.open)
            XCTAssertTrue(curve.isClose(to: template.setting(replacing: curve, spring: spring)), "\(template)")
            XCTAssertEqual(shown.openTemplate, template.rawValue, "\(template)")
            XCTAssertEqual(Panel.read(defaults).openTemplate, template.rawValue, "\(template)")
        }
        XCTAssertEqual(
            Motion.Template.springApp.setting(duration: 1, spring: spring),
            .spring(duration: spring.safeResponse, bounce: 1 - spring.dampingFraction)
        )
        XCTAssertEqual(Motion.Template.settleApp.setting(duration: 1, spring: spring), .settle(response: spring.safeResponse))
    }

    /// An ease template keeps the curve's duration; a spring curve gives
    /// way to the shipped open's 0.2 s.
    func testEaseTemplatesKeepTheDuration() {
        let spring = SidebarUISpring.Parameters(response: 0.3, bounce: 0.25)
        let slow = Motion.CurveSetting.bezier(x1: 0.1, y1: 0.2, x2: 0.3, y2: 0.4, duration: 0.8)
        XCTAssertEqual(Motion.Template.easeOut.setting(replacing: slow, spring: spring).duration, 0.8)
        XCTAssertEqual(Motion.Template.linear.setting(replacing: .spring(duration: 0.5, bounce: 0), spring: spring).duration, 0.2)
        // Still Ease in-out at another duration.
        XCTAssertEqual(
            Motion.Template.matching(.bezier(x1: 0.77, y1: 0, x2: 0.175, y2: 1, duration: 0.6), spring: spring), .easeInOut
        )
    }

    /// A curve edited off its template reads as Custom; picking "Custom"
    /// writes nothing.
    @MainActor
    func testAnEditedCurveReadsAsCustom() throws {
        guard #available(macOS 14, *) else { throw XCTSkip("DialKit is macOS 14+") }
        typealias Panel = FoldMotionDialPanel
        let old = Panel.read(defaults)
        var picked = old
        picked.openTemplate = Motion.Template.easeInOut.rawValue
        Panel.write(defaults, from: old, to: picked)
        Panel.derive(&picked, defaults: defaults)
        var edited = picked
        edited.open = .easing(duration: 0.3, bezier: DialBezier(x1: 0.7, y1: 0, x2: 0.175, y2: 1))
        Panel.write(defaults, from: picked, to: edited)
        var shown = edited
        Panel.derive(&shown, defaults: defaults)
        XCTAssertEqual(shown.openTemplate, Motion.Template.customLabel)
        XCTAssertEqual(shown.open, edited.open, "the edit stays as drawn")
        var custom = shown
        custom.openTemplate = Motion.Template.customLabel
        let before = defaults.string(forKey: Motion.openCurveKey)
        Panel.write(defaults, from: shown, to: custom)
        XCTAssertEqual(defaults.string(forKey: Motion.openCurveKey), before)
        XCTAssertNil(Motion.Template.matching(.physics(stiffness: 200, damping: 20, mass: 1), spring: SidebarUISpring.fold.parameters(defaults: defaults)))
    }
    #endif
}
