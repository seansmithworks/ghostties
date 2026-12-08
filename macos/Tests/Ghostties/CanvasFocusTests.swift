import XCTest
#if DEBUG
import DialkitmacOS
#endif
@testable import Ghostty

/// Which card shows the keys while the terminal and its browser share the
/// canvas (`CanvasFocus`): each mode's treatment, nothing with one canvas
/// or no focused canvas, and the treatment following focus both ways.
final class CanvasFocusTests: XCTestCase {
    private typealias Card = CanvasFocusTreatment.Card

    private func treatment(
        _ mode: CanvasFocusMode, _ focused: CanvasFocusCard?, both: Bool = true,
        dim: Double = 0.55, ring: CGFloat = 1
    ) -> CanvasFocusTreatment {
        CanvasFocus.treatment(mode: mode, focused: focused, bothCanvasesShown: both, dimOpacity: dim, ringWidth: ring)
    }

    func testOffIsTodayInEveryState() {
        for focused in [CanvasFocusCard.terminal, .browser, nil] {
            XCTAssertEqual(treatment(.off, focused), .unchanged)
        }
    }

    func testOneCanvasShownIsTodayInEveryMode() {
        for mode in CanvasFocusMode.allCases {
            for focused in [CanvasFocusCard.terminal, .browser, nil] {
                XCTAssertEqual(treatment(mode, focused, both: false), .unchanged, "\(mode) \(String(describing: focused))")
            }
        }
    }

    func testNoFocusedCanvasIsToday() {
        for mode in CanvasFocusMode.allCases {
            XCTAssertEqual(treatment(mode, nil), .unchanged, "\(mode)")
        }
    }

    func testLiftDropsTheOtherCardsShadowForAHairline() {
        let flat = Card(castsShadow: false, contentOpacity: 1, edge: .hairline)
        XCTAssertEqual(treatment(.lift, .browser), CanvasFocusTreatment(terminal: flat, browser: .plain))
        XCTAssertEqual(treatment(.lift, .terminal), CanvasFocusTreatment(terminal: .plain, browser: flat))
    }

    func testDimFadesTheOtherCardAndClampsTheDial() {
        let faded = Card(castsShadow: true, contentOpacity: 0.55, edge: .none)
        XCTAssertEqual(treatment(.dim, .browser), CanvasFocusTreatment(terminal: faded, browser: .plain))
        XCTAssertEqual(treatment(.dim, .terminal), CanvasFocusTreatment(terminal: .plain, browser: faded))
        XCTAssertEqual(treatment(.dim, .browser, dim: 0.1).terminal.contentOpacity, 0.3)
        XCTAssertEqual(treatment(.dim, .browser, dim: 1.4).terminal.contentOpacity, 1)
    }

    func testRingMarksTheFocusedCardAndClampsTheDial() {
        let ringed = Card(castsShadow: true, contentOpacity: 1, edge: .ring(width: 1.5))
        XCTAssertEqual(treatment(.ring, .browser, ring: 1.5), CanvasFocusTreatment(terminal: .plain, browser: ringed))
        XCTAssertEqual(treatment(.ring, .terminal, ring: 1.5), CanvasFocusTreatment(terminal: ringed, browser: .plain))
        XCTAssertEqual(treatment(.ring, .terminal, ring: 0).terminal.edge, .ring(width: 1))
        XCTAssertEqual(treatment(.ring, .terminal, ring: 5).terminal.edge, .ring(width: 3))
    }

    /// Focus moving terminal → browser → terminal swaps the treatment over
    /// and back, in every mode that has one.
    func testTreatmentFollowsFocusBothWays() {
        for mode in CanvasFocusMode.allCases where mode != .off {
            let onTerminal = treatment(mode, .terminal)
            let onBrowser = treatment(mode, .browser)
            XCTAssertNotEqual(onTerminal, onBrowser, "\(mode)")
            XCTAssertEqual(onTerminal.terminal, onBrowser.browser, "\(mode)")
            XCTAssertEqual(onTerminal.browser, onBrowser.terminal, "\(mode)")
            XCTAssertEqual(treatment(mode, .terminal), onTerminal, "\(mode): back to the terminal")
        }
    }

    func testKeyHolderMapsToItsCard() {
        XCTAssertEqual(CanvasFocus.card(holding: .terminalCard), .terminal)
        XCTAssertEqual(CanvasFocus.card(holding: .browser), .browser)
        XCTAssertNil(CanvasFocus.card(holding: .nobody))
        XCTAssertNil(CanvasFocus.card(holding: .elsewhere))
    }
}

#if DEBUG
/// The "Canvas focus" DialKit panel (DEBUG only): an empty store reads Off
/// and the shipped defaults, a write reads back, and both resets clear it.
@MainActor
final class CanvasFocusDialsTests: XCTestCase {
    private func suite(_ tag: String) -> UserDefaults {
        let name = "com.seansmithdesign.ghostties.tests.canvas-focus-dials.\(tag)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        addTeardownBlock { d.removePersistentDomain(forName: name) }
        return d
    }

    func testEmptyStoreReadsOff() {
        let d = suite("empty")
        XCTAssertEqual(CanvasFocusDialPanel.read(d), CanvasFocusDialKitTuningModel(mode: "off", dimOpacity: 0.55, ringWidth: 1))
        XCTAssertEqual(CanvasFocusStyle.treatment(focused: .browser, bothCanvasesShown: true, defaults: d), .unchanged)
        for key in CanvasFocusTuning.allKeys { XCTAssertNil(d.object(forKey: key), key) }
    }

    func testWriteReadsBackAndDrivesTheTreatment() {
        let d = suite("round-trip")
        let before = CanvasFocusDialPanel.read(d)
        for mode in CanvasFocusMode.allCases {
            var after = CanvasFocusDialPanel.read(d)
            after.mode = mode.rawValue
            CanvasFocusDialPanel.write(d, from: CanvasFocusDialPanel.read(d), to: after)
            XCTAssertEqual(CanvasFocusStyle.mode(defaults: d), mode)
        }
        var tuned = CanvasFocusDialPanel.read(d)
        tuned.mode = "dim"
        tuned.dimOpacity = 0.4
        tuned.ringWidth = 2.5
        CanvasFocusDialPanel.write(d, from: CanvasFocusDialPanel.read(d), to: tuned)
        XCTAssertEqual(CanvasFocusDialPanel.read(d), tuned)
        XCTAssertNotEqual(tuned, before)
        XCTAssertEqual(
            CanvasFocusStyle.treatment(focused: .browser, bothCanvasesShown: true, defaults: d).terminal.contentOpacity, 0.4)
    }

    /// Only the moved field is stored.
    func testWritesOnlyTheMovedField() {
        let d = suite("diff")
        let before = CanvasFocusDialPanel.read(d)
        var after = before
        after.ringWidth = 2
        CanvasFocusDialPanel.write(d, from: before, to: after)
        XCTAssertEqual(CanvasFocusTuning.allKeys.filter { d.object(forKey: $0) != nil }, [CanvasFocusTuning.ringWidthKey])
    }

    func testResetAndResetAllClearTheKeys() {
        XCTAssertTrue(Set(CanvasFocusTuning.allKeys).isSubset(of: SidebarDialTuning.allKeys))
        XCTAssertTrue(Set(CanvasFocusTuning.allKeys).isDisjoint(with: CanvasTuning.allKeys))

        let d = suite("reset")
        let coordinator = FocusedDialKitCoordinator<CanvasFocusDialPanel>(defaults: d, onChange: {})
        d.set("ring", forKey: CanvasFocusTuning.modeKey)
        d.set(0.4, forKey: CanvasFocusTuning.dimOpacityKey)
        d.set(2.0, forKey: CanvasFocusTuning.ringWidthKey)
        coordinator.handleAction("reset")
        for key in CanvasFocusTuning.allKeys { XCTAssertNil(d.object(forKey: key), key) }
        XCTAssertEqual(coordinator.state.values.mode, "off")

        let all = suite("reset-all")
        let glass = SidebarDialKitCoordinator(defaults: all, onChange: {})
        all.set("lift", forKey: CanvasFocusTuning.modeKey)
        all.set(0.4, forKey: CanvasFocusTuning.dimOpacityKey)
        glass.handleAction("resetSidebar")
        for key in CanvasFocusTuning.allKeys { XCTAssertNil(all.object(forKey: key), key) }
    }
}
#endif
