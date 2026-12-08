#if DEBUG
import DialkitmacOS
#endif
import XCTest
@testable import Ghostty

/// The idle fold's open and close (`SidebarFoldMotion`): the arc each tile
/// travels, the order tiles leave in on open and close per variant, D and
/// E's spec timing, and the dials' shipped values.
final class SidebarFoldMotionTests: PrivateDefaultsTestCase {
    private typealias Motion = SidebarFoldMotion

    private func run(_ variant: Motion.Variant, opening: Bool, configure: (inout Motion.Settings) -> Void = { _ in }) -> Motion.Run {
        var settings = Motion.Settings()
        settings.variant = variant
        configure(&settings)
        return Motion.Run(opening: opening, start: Date(), settings: settings)
    }

    private func progresses(_ run: Motion.Run, at t: Double, count: Int = 3) -> [Double] {
        (0..<count).map { run.progress(index: $0, count: count, at: t) }
    }

    // MARK: Arc

    func testArcStartsAtTheStackAndEndsAtTheRow() {
        let a = CGPoint(x: 44, y: 434), b = CGPoint(x: 0, y: 530)
        for arc in [0, 0.15, -0.6] {
            XCTAssertEqual(Motion.arcPoint(from: a, to: b, progress: 0, arc: arc), a)
            XCTAssertEqual(Motion.arcPoint(from: a, to: b, progress: 1, arc: arc), b)
        }
    }

    func testFlatArcIsAStraightLine() {
        let mid = Motion.arcPoint(from: CGPoint(x: 40, y: 0), to: CGPoint(x: 0, y: 100), progress: 0.5, arc: 0)
        XCTAssertEqual(mid.x, 20, accuracy: 1e-9)
        XCTAssertEqual(mid.y, 50, accuracy: 1e-9)
    }

    /// The study's sign: a path down the list bows toward its trailing
    /// edge, by half of `arc` times the distance at the midpoint.
    func testPositiveArcBowsTowardTheTrailingEdge() {
        let mid = Motion.arcPoint(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 100), progress: 0.5, arc: 0.25)
        XCTAssertEqual(mid.x, 12.5, accuracy: 1e-9)
        XCTAssertEqual(mid.y, 50, accuracy: 1e-9)
    }

    func testTravellingTileLiftsMidFlightAndLandsFlat() {
        let rest = CGPoint(x: 0, y: 100), stack = CGPoint(x: 40, y: 0)
        let start = Motion.place(.fly, progress: 0, rest: rest, stack: stack, dropFromY: nil, arc: 0.25)
        let middle = Motion.place(.fly, progress: 0.5, rest: rest, stack: stack, dropFromY: nil, arc: 0.25)
        let end = Motion.place(.fly, progress: 1, rest: rest, stack: stack, dropFromY: nil, arc: 0.25)
        XCTAssertEqual(start.offset, CGSize(width: 40, height: -100))
        XCTAssertEqual(start.scale, 1)
        XCTAssertEqual(middle.scale, 1.06, accuracy: 1e-9)
        XCTAssertEqual(end, Motion.Place())
    }

    // MARK: Which header each stack tile flies to

    /// A fold whose stack shows projects at rows 1, 4 and 5 (those with
    /// icons) flies each stacked tile to its own row, by project id; the
    /// rows before and between them fade, as headers past the stack do.
    func testEachStackTileFliesToItsOwnProjectsRow() {
        let rows = ["annotie", "brukas", "fieldwork", "pendulum", "ghostties", "switchboard"]
        let stacked = ["brukas", "ghostties", "switchboard"]
        let slot = Dictionary(uniqueKeysWithValues: stacked.enumerated().map { ($1, $0) })
        let centers: [Int: CGPoint] = [0: CGPoint(x: 20, y: 400), 1: CGPoint(x: 38, y: 400), 2: CGPoint(x: 56, y: 400)]
        for variant in Motion.travelling {
            for opening in [true, false] {
                let r = run(variant, opening: opening)
                for (index, id) in rows.enumerated() {
                    let m = IdleFoldHeaderMotion.during(
                        r, index: index, count: rows.count, stackSlot: slot[id], stackCenters: centers, at: 0.1
                    )
                    let label = "\(variant) \(opening ? "open" : "close") \(id)"
                    XCTAssertEqual(m.stackCenter, slot[id].flatMap { centers[$0] }, label)
                    XCTAssertEqual(m.showsRing, slot[id] != nil, label)
                    XCTAssertEqual(m.coveredWidth, slot[id].map { IdleProjectsFoldRow.coveredWidth(index: $0) } ?? 0, label)
                    // Timing follows the row, as before.
                    XCTAssertEqual(m.progress, r.progress(index: index, count: rows.count, at: 0.1), label)
                }
            }
        }
    }

    /// D and E never fly: no header takes a stack centre, and D still
    /// drops from above the stack's first tile.
    func testDropdownAndFadeSwapIgnoreTheStackSlot() {
        let centers: [Int: CGPoint] = [0: CGPoint(x: 20, y: 400), 1: CGPoint(x: 38, y: 400)]
        for variant in [Motion.Variant.dropdown, .fadeSwap] {
            let m = IdleFoldHeaderMotion.during(
                run(variant, opening: true), index: 3, count: 5, stackSlot: 1, stackCenters: centers, at: 0.1
            )
            XCTAssertNil(m.stackCenter, "\(variant)")
            XCTAssertFalse(m.showsRing, "\(variant)")
            XCTAssertEqual(m.dropFromY, 400 - Motion.dropRise, "\(variant)")
        }
    }

    // MARK: Stagger and order

    func testOpenStaggerIsZeroOneAndOnePointSixSteps() {
        XCTAssertEqual(Motion.delay(index: 0, step: 0.05), 0)
        XCTAssertEqual(Motion.delay(index: 1, step: 0.05), 0.05, accuracy: 1e-12)
        XCTAssertEqual(Motion.delay(index: 2, step: 0.05), 0.08, accuracy: 1e-12)
    }

    /// Every variant opens front to back: the first tile is always ahead.
    func testEveryVariantOpensFirstTileFirst() {
        for variant in Motion.Variant.allCases {
            let p = progresses(run(variant, opening: true), at: 0.1)
            XCTAssertGreaterThan(p[0], p[1], "\(variant)")
            XCTAssertGreaterThan(p[1], p[2], "\(variant)")
        }
    }

    /// C's own close (Reverse of open off) is last out, first in: the last
    /// tile leaves first.
    func testFanInClosesLastTileFirst() {
        let p = progresses(run(.fanOutFanIn, opening: false) { $0.closeReversesOpen = false }, at: 0.1)
        XCTAssertLessThan(p[2], p[1])
        XCTAssertLessThan(p[1], p[0])
    }

    /// A, B, D and E's own close (Reverse of open off) returns every tile
    /// together.
    func testOtherVariantsCloseTogether() {
        for variant in [Motion.Variant.flat, .fanOut, .dropdown, .fadeSwap] {
            let p = progresses(run(variant, opening: false) { $0.closeReversesOpen = false }, at: 0.05)
            XCTAssertEqual(p[0], p[1], "\(variant)")
            XCTAssertEqual(p[1], p[2], "\(variant)")
            XCTAssertLessThan(p[0], 1, "\(variant)")
        }
    }

    // MARK: Reverse of open

    /// On (the default), every variant's close at `t` is its open at
    /// `T - t`: each header's progress, its tile's place, scale and
    /// opacity, its labels' reveal and rise, and the fold row's "N
    /// Projects", chevron and stack. Same length; last out, first in.
    func testCloseIsTheOpenPlayedBackwards() {
        let count = 5
        let slots: [Int?] = [2, nil, 0, nil, 1]
        let centers: [Int: CGPoint] = [0: CGPoint(x: 20, y: 400), 1: CGPoint(x: 38, y: 400), 2: CGPoint(x: 56, y: 400)]
        let rests = (0..<count).map { CGPoint(x: 20, y: 460 + 40 * CGFloat($0)) }
        for variant in Motion.Variant.allCases {
            for shareCurve in [false, true] {
                let open = run(variant, opening: true) { $0.shareCurve = shareCurve }
                let close = run(variant, opening: false) { $0.shareCurve = shareCurve }
                XCTAssertTrue(close.reversesOpen)
                let total = open.duration(count: count)
                XCTAssertEqual(close.duration(count: count), total, "\(variant)")
                for step in 0...40 {
                    let t = total * Double(step) / 40
                    let label = "\(variant) share \(shareCurve) t \(t)"
                    XCTAssertEqual(
                        IdleProjectsFoldRow.Face.during(close, at: t, count: count),
                        IdleProjectsFoldRow.Face.during(open, at: total - t, count: count), label
                    )
                    for index in 0..<count {
                        let c = IdleFoldHeaderMotion.during(close, index: index, count: count, stackSlot: slots[index], stackCenters: centers, at: t)
                        let o = IdleFoldHeaderMotion.during(open, index: index, count: count, stackSlot: slots[index], stackCenters: centers, at: total - t)
                        XCTAssertEqual(c, o, "\(label) header \(index)")
                        XCTAssertEqual(c.labelReveal, o.labelReveal, "\(label) header \(index)")
                        XCTAssertEqual(Motion.labelRise(c.labelReveal), Motion.labelRise(o.labelReveal))
                        func place(_ m: IdleFoldHeaderMotion) -> Motion.Place {
                            Motion.place(m.kind, progress: m.progress, rest: rests[index], stack: m.stackCenter, dropFromY: m.dropFromY, arc: m.arc)
                        }
                        XCTAssertEqual(place(c), place(o), "\(label) header \(index)")
                    }
                }
                // Labels sink out over the close's start, as they rose at the open's end.
                let early = IdleFoldHeaderMotion.during(close, index: 0, count: count, stackSlot: 2, stackCenters: centers, at: 0)
                XCTAssertEqual(early.labelReveal, 1, "\(variant)")
                // Last out, first in.
                let p = (0..<count).map { close.progress(index: $0, count: count, at: total * 0.5) }
                XCTAssertLessThanOrEqual(p[count - 1], p[0], "\(variant)")
            }
        }
    }

    /// Off, the close is each variant's own, as before: its curve or spec,
    /// its length, and labels gone at once.
    func testReverseOffKeepsEachVariantsOwnClose() {
        for variant in Motion.Variant.allCases {
            let close = run(variant, opening: false) { $0.closeReversesOpen = false }
            XCTAssertFalse(close.reversesOpen)
            let s = close.settings
            if let spec = s.spec {
                XCTAssertEqual(close.duration(count: 3), spec.close, "\(variant)")
                XCTAssertEqual(close.progress(index: 1, count: 3, at: 0.05), 1 - Motion.Curve.easeOut.value(at: 0.05 / spec.close))
            } else {
                let wait = Motion.closeDelay(index: 1, count: 3, step: s.stagger, reversed: variant.staggersClose)
                XCTAssertEqual(close.progress(index: 1, count: 3, at: 0.1), 1 - s.closeCurve.value(at: 0.1 - wait), "\(variant)")
            }
            let m = IdleFoldHeaderMotion.during(close, index: 0, count: 3, stackSlot: 0, stackCenters: [:], at: 0)
            XCTAssertEqual(m.labelReveal, 0, "\(variant)")
        }
    }

    func testRunsStartAtTheirStartAndEndAtTheirEnd() {
        for variant in Motion.Variant.allCases {
            let open = run(variant, opening: true), close = run(variant, opening: false)
            XCTAssertEqual(progresses(open, at: 0), [0, 0, 0], "\(variant)")
            XCTAssertEqual(progresses(close, at: 0), [1, 1, 1], "\(variant)")
            for p in progresses(open, at: open.duration(count: 3)) { XCTAssertEqual(p, 1, accuracy: 0.006, "\(variant)") }
            for p in progresses(close, at: close.duration(count: 3)) { XCTAssertEqual(p, 0, accuracy: 0.006, "\(variant)") }
        }
    }

    // MARK: D and E

    func testDropdownAndFadeSwapRunTheirSpecUnlessSharingTheCurve() {
        XCTAssertEqual(run(.dropdown, opening: true).duration(count: 3), 0.25 + 0.048, accuracy: 1e-9)
        XCTAssertEqual(run(.fadeSwap, opening: true).duration(count: 3), 0.18 + 0.04, accuracy: 1e-9)
        // Their own close, with Reverse of open off; on, the close is the open's length.
        let ownClose: (inout Motion.Settings) -> Void = { $0.closeReversesOpen = false }
        XCTAssertEqual(run(.dropdown, opening: false, configure: ownClose).duration(count: 3), 0.15, accuracy: 1e-9)
        XCTAssertEqual(run(.fadeSwap, opening: false, configure: ownClose).duration(count: 3), 0.12, accuracy: 1e-9)
        XCTAssertEqual(run(.fadeSwap, opening: false).duration(count: 3), 0.18 + 0.04, accuracy: 1e-9)
        let shared = run(.fadeSwap, opening: true) { $0.shareCurve = true }
        // The 0.3s ease in-out, staggered by C's 50ms, the widest of A to C.
        XCTAssertEqual(shared.duration(count: 3), 0.3 + 0.08, accuracy: 1e-9)
    }

    func testFadeSwapHeaderRisesAndScalesIn() {
        let start = Motion.place(.fade, progress: 0, rest: .zero, stack: nil, dropFromY: nil, arc: 0)
        XCTAssertEqual(start.offset.height, 4)
        XCTAssertEqual(start.scale, 0.96, accuracy: 1e-9)
        XCTAssertEqual(start.opacity, 0)
        let end = Motion.place(.fade, progress: 1, rest: .zero, stack: nil, dropFromY: nil, arc: 0)
        XCTAssertEqual(end.offset, .zero)
        XCTAssertEqual(end.scale, 1, accuracy: 1e-12)
        XCTAssertEqual(end.opacity, 1)
    }

    func testLabelsRevealOverTheLastFortyPercentAndLeaveOnClose() {
        XCTAssertEqual(Motion.labelReveal(progress: 0.6, opening: true), 0)
        XCTAssertEqual(Motion.labelReveal(progress: 0.8, opening: true), 0.5, accuracy: 1e-9)
        XCTAssertEqual(Motion.labelReveal(progress: 1, opening: true), 1)
        XCTAssertEqual(Motion.labelReveal(progress: 1, opening: false), 0)
    }

    // MARK: Dials

    func testShippedSettingsAreTheStudysDefaults() {
        let s = Motion.settings(defaults: defaults)
        XCTAssertEqual(s.variant, .fanOutFanIn)
        XCTAssertEqual(s, Motion.Settings())
        // Today's curves: the 0.3 s ease in-out, and the app's settle spring.
        XCTAssertEqual(s.openCurve, .bezier(x1: 0.77, y1: 0, x2: 0.175, y2: 1, duration: 0.3))
        XCTAssertEqual(s.closeCurve, .spring(response: SidebarUISpring.defaultResponse, dampingFraction: 1))
        XCTAssertFalse(s.closeSameAsOpen)
        XCTAssertTrue(s.closeReversesOpen, "the close is the open backwards unless turned off")
        XCTAssertFalse(s.shareCurve)
        XCTAssertEqual(s.slowMo, 1)
        XCTAssertEqual(s.flat, .init(arc: 0, stagger: 0.015))
        XCTAssertEqual(s.fanOut, .init(arc: 0.15, stagger: 0.03))
        XCTAssertEqual(s.fanOutFanIn, .init(arc: 0.25, stagger: 0.05))
    }

    func testDialsAreReadBack() {
        defaults.set(Motion.Variant.dropdown.rawValue, forKey: Motion.variantKey)
        defaults.set("bezier 0 0 1 1 0.3", forKey: Motion.openCurveKey)
        defaults.set(true, forKey: Motion.closeSameAsOpenKey)
        defaults.set(false, forKey: Motion.closeReversesOpenKey)
        defaults.set(4.0, forKey: Motion.slowMoKey)
        defaults.set(80.0, forKey: Motion.staggerKey(.fanOut))
        let s = Motion.settings(defaults: defaults)
        XCTAssertEqual(s.variant, .dropdown)
        XCTAssertFalse(s.closeReversesOpen)
        XCTAssertEqual(s.closeCurve, .bezier(x1: 0, y1: 0, x2: 1, y2: 1, duration: 0.3))
        XCTAssertEqual(s.slowMo, 4)
        XCTAssertEqual(s.fanOut.stagger, 0.08, accuracy: 1e-12)
        XCTAssertEqual(Motion.Run(opening: true, start: Date(), settings: s).wallDuration(count: 1), 0.25 * 4, accuracy: 1e-9)
    }

    /// Untuned, the close follows the "UI springs" fold response, as the
    /// settle preset did.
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
            defaults.set(curve.stored, forKey: Motion.closeCurveKey)
            let s = Motion.settings(defaults: defaults)
            XCTAssertEqual(s.open, curve)
            XCTAssertEqual(s.close, curve)
        }
        XCTAssertNil(Motion.CurveSetting(stored: "spring 0.3"))
        XCTAssertNil(Motion.CurveSetting(stored: "bezier a b c d e"))
    }

    func testResetClearsTheCurves() {
        XCTAssertTrue(Motion.allKeys.contains(Motion.openCurveKey))
        XCTAssertTrue(Motion.allKeys.contains(Motion.closeCurveKey))
        XCTAssertFalse(Motion.allKeys.contains { $0.hasSuffix("Preset") || $0.hasSuffix("Duration") })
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
    /// The panel shows the shipped curves untouched, and each curve it
    /// writes, ease or either spring, reads back as written.
    @MainActor
    func testPanelCurvesRoundTrip() throws {
        guard #available(macOS 14, *) else { throw XCTSkip("DialKit is macOS 14+") }
        typealias Panel = FoldMotionDialPanel
        let shipped = Panel.read(defaults)
        XCTAssertEqual(shipped.open, .easing(duration: 0.3, bezier: DialBezier(x1: 0.77, y1: 0, x2: 0.175, y2: 1)))
        XCTAssertEqual(shipped.close, .spring(.time(duration: SidebarUISpring.defaultResponse, bounce: 0)))
        for transition: DialTransition in [
            .easing(duration: 0.55, bezier: DialBezier(x1: 0.2, y1: 0.9, x2: 0.4, y2: 1.2)),
            .spring(.time(duration: 0.45, bounce: 0.35)),
            .spring(.physics(stiffness: 260, damping: 22, mass: 1.2)),
        ] {
            let old = Panel.read(defaults)
            var new = old
            new.open = transition
            new.close = transition
            Panel.write(defaults, from: old, to: new)
            let back = Panel.read(defaults)
            XCTAssertEqual(back.open, transition)
            XCTAssertEqual(back.close, transition)
        }
    }

    /// Untuned, Open shows Ease in-out and Close shows Settle (app).
    @MainActor
    func testPanelShowsTheShippedTemplates() throws {
        guard #available(macOS 14, *) else { throw XCTSkip("DialKit is macOS 14+") }
        let shipped = FoldMotionDialPanel.read(defaults)
        XCTAssertEqual(shipped.openTemplate, Motion.Template.easeInOut.rawValue)
        XCTAssertEqual(shipped.closeTemplate, Motion.Template.settleApp.rawValue)
    }

    /// Each template picked writes its curve into the editor (against the
    /// "UI springs" fold for the springs) and reads back as that template.
    @MainActor
    func testPickingEachTemplateWritesItsCurve() throws {
        guard #available(macOS 14, *) else { throw XCTSkip("DialKit is macOS 14+") }
        typealias Panel = FoldMotionDialPanel
        let spring = SidebarUISpring.fold.parameters(defaults: defaults)
        for template in Motion.Template.allCases {
            for side in [\FoldMotionDialKitTuningModel.openTemplate, \.closeTemplate] {
                let old = Panel.read(defaults)
                var new = old
                new[keyPath: side] = template.rawValue
                Panel.write(defaults, from: old, to: new)
                var shown = new
                Panel.derive(&shown, defaults: defaults)
                let curve = Motion.CurveSetting(side == \.openTemplate ? shown.open : shown.close)
                let label = "\(template) \(side == \.openTemplate ? "open" : "close")"
                XCTAssertTrue(curve.isClose(to: template.setting(replacing: curve, spring: spring)), label)
                XCTAssertEqual(shown[keyPath: side], template.rawValue, label)
                XCTAssertEqual(Panel.read(defaults)[keyPath: side], template.rawValue, label)
            }
        }
        // The springs run on the app's fold spring.
        XCTAssertEqual(
            Motion.Template.springApp.setting(duration: 1, spring: spring),
            .spring(duration: spring.safeResponse, bounce: 1 - spring.dampingFraction)
        )
        XCTAssertEqual(Motion.Template.settleApp.setting(duration: 1, spring: spring), .settle(response: spring.safeResponse))
    }

    /// An ease template keeps the curve's duration; a spring curve gives
    /// way to 0.3 s.
    func testEaseTemplatesKeepTheDuration() {
        let spring = SidebarUISpring.Parameters(response: 0.3, bounce: 0.25)
        let slow = Motion.CurveSetting.bezier(x1: 0.1, y1: 0.2, x2: 0.3, y2: 0.4, duration: 0.8)
        XCTAssertEqual(Motion.Template.easeOut.setting(replacing: slow, spring: spring).duration, 0.8)
        XCTAssertEqual(Motion.Template.linear.setting(replacing: .spring(duration: 0.5, bounce: 0), spring: spring).duration, 0.3)
        // Still Ease in-out at another duration.
        XCTAssertEqual(
            Motion.Template.matching(.bezier(x1: 0.77, y1: 0, x2: 0.175, y2: 1, duration: 0.6), spring: spring), .easeInOut
        )
    }

    /// A curve edited off its template reads as Custom.
    @MainActor
    func testAnEditedCurveReadsAsCustom() throws {
        guard #available(macOS 14, *) else { throw XCTSkip("DialKit is macOS 14+") }
        typealias Panel = FoldMotionDialPanel
        let old = Panel.read(defaults)
        var new = old
        new.open = .easing(duration: 0.3, bezier: DialBezier(x1: 0.7, y1: 0, x2: 0.175, y2: 1))
        new.close = .spring(.time(duration: SidebarUISpring.defaultResponse, bounce: 0.1))
        Panel.write(defaults, from: old, to: new)
        var shown = new
        Panel.derive(&shown, defaults: defaults)
        XCTAssertEqual(shown.openTemplate, Motion.Template.customLabel)
        XCTAssertEqual(shown.closeTemplate, Motion.Template.customLabel)
        XCTAssertEqual(shown.open, new.open, "the edit stays as drawn")
        XCTAssertEqual(Panel.read(defaults).openTemplate, Motion.Template.customLabel)
        // Picking "Custom" writes nothing.
        var custom = shown
        custom.openTemplate = Motion.Template.customLabel
        let before = defaults.string(forKey: Motion.openCurveKey)
        Panel.write(defaults, from: shown, to: custom)
        XCTAssertEqual(defaults.string(forKey: Motion.openCurveKey), before)
        XCTAssertNil(Motion.Template.matching(.physics(stiffness: 200, damping: 20, mass: 1), spring: SidebarUISpring.fold.parameters(defaults: defaults)))
    }
    #endif
}
