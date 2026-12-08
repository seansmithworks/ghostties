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

    /// C closes last out, first in: the last tile leaves first.
    func testFanInClosesLastTileFirst() {
        let p = progresses(run(.fanOutFanIn, opening: false), at: 0.1)
        XCTAssertLessThan(p[2], p[1])
        XCTAssertLessThan(p[1], p[0])
    }

    /// A, B, D and E close every tile together.
    func testOtherVariantsCloseTogether() {
        for variant in [Motion.Variant.flat, .fanOut, .dropdown, .fadeSwap] {
            let p = progresses(run(variant, opening: false), at: 0.05)
            XCTAssertEqual(p[0], p[1], "\(variant)")
            XCTAssertEqual(p[1], p[2], "\(variant)")
            XCTAssertLessThan(p[0], 1, "\(variant)")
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
        XCTAssertEqual(run(.dropdown, opening: false).duration(count: 3), 0.15, accuracy: 1e-9)
        XCTAssertEqual(run(.fadeSwap, opening: true).duration(count: 3), 0.18 + 0.04, accuracy: 1e-9)
        XCTAssertEqual(run(.fadeSwap, opening: false).duration(count: 3), 0.12, accuracy: 1e-9)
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
        XCTAssertEqual(s.openCurve, .bezier(x1: 0.77, y1: 0, x2: 0.175, y2: 1, duration: 0.3))
        XCTAssertEqual(s.closePreset, .settleApp)
        XCTAssertFalse(s.closeSameAsOpen)
        XCTAssertFalse(s.shareCurve)
        XCTAssertEqual(s.slowMo, 1)
        XCTAssertEqual(s.flat, .init(arc: 0, stagger: 0.015))
        XCTAssertEqual(s.fanOut, .init(arc: 0.15, stagger: 0.03))
        XCTAssertEqual(s.fanOutFanIn, .init(arc: 0.25, stagger: 0.05))
    }

    func testDialsAreReadBack() {
        defaults.set(Motion.Variant.dropdown.rawValue, forKey: Motion.variantKey)
        defaults.set(Motion.Preset.linear.rawValue, forKey: Motion.openPresetKey)
        defaults.set(true, forKey: Motion.closeSameAsOpenKey)
        defaults.set(4.0, forKey: Motion.slowMoKey)
        defaults.set(80.0, forKey: Motion.staggerKey(.fanOut))
        let s = Motion.settings(defaults: defaults)
        XCTAssertEqual(s.variant, .dropdown)
        XCTAssertEqual(s.closeCurve, .bezier(x1: 0, y1: 0, x2: 1, y2: 1, duration: 0.3))
        XCTAssertEqual(s.slowMo, 4)
        XCTAssertEqual(s.fanOut.stagger, 0.08, accuracy: 1e-12)
        XCTAssertEqual(Motion.Run(opening: true, start: Date(), settings: s).wallDuration(count: 1), 0.25 * 4, accuracy: 1e-9)
    }
}
