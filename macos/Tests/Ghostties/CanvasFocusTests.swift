import XCTest
#if DEBUG
import DialkitmacOS
#endif
@testable import Ghostty

/// The canvas focus ring (`CanvasFocus`): on the focused card only while
/// the terminal and its browser share the canvas, following focus both
/// ways, at the selected session row's outline values.
final class CanvasFocusTests: XCTestCase {
    private func treatment(
        _ focused: CanvasFocusCard?, both: Bool = true, width: CGFloat = 1, opacity: Double = 0.4
    ) -> CanvasFocusTreatment {
        CanvasFocus.treatment(focused: focused, bothCanvasesShown: both, ringWidth: width, ringOpacity: opacity)
    }

    /// Pinned: the ring ships at the selected row outline's width and
    /// resting opacity (1pt, 0.4).
    func testShippedRingIsTheSelectedRowOutline() {
        XCTAssertEqual(CanvasFocusStyle.defaultRingWidth, 1)
        XCTAssertEqual(CanvasFocusStyle.defaultRingWidth, SelectedRowOutline.strokeWidth)
        XCTAssertEqual(CanvasFocusStyle.defaultRingOpacity, 0.4)
        XCTAssertEqual(CanvasFocusStyle.defaultRingOpacity, SelectedRowMix.restOutlineOpacity)
    }

    func testOneCanvasShownDrawsNoRing() {
        for focused in [CanvasFocusCard.terminal, .browser, nil] {
            XCTAssertEqual(treatment(focused, both: false), .noRing, String(describing: focused))
        }
    }

    func testNoFocusedCanvasDrawsNoRing() {
        XCTAssertEqual(treatment(nil), .noRing)
    }

    func testRingIsOnTheFocusedCardOnly() {
        let ring = CanvasFocusRing(width: 1, opacity: 0.4)
        XCTAssertEqual(treatment(.terminal), CanvasFocusTreatment(terminal: ring, browser: nil))
        XCTAssertEqual(treatment(.browser), CanvasFocusTreatment(terminal: nil, browser: ring))
    }

    /// Focus moving terminal → browser → terminal moves the ring over and back.
    func testRingFollowsFocusBothWays() {
        let onTerminal = treatment(.terminal)
        let onBrowser = treatment(.browser)
        XCTAssertEqual(onTerminal.terminal, onBrowser.browser)
        XCTAssertNil(onTerminal.browser)
        XCTAssertNil(onBrowser.terminal)
        XCTAssertEqual(treatment(.terminal), onTerminal)
    }

    func testDialsAreClamped() {
        XCTAssertEqual(treatment(.terminal, width: 0, opacity: 0).terminal, CanvasFocusRing(width: 1, opacity: 0.2))
        XCTAssertEqual(treatment(.terminal, width: 5, opacity: 2).terminal, CanvasFocusRing(width: 3, opacity: 1))
    }

    func testKeyHolderMapsToItsCard() {
        XCTAssertEqual(CanvasFocus.card(holding: .terminalCard), .terminal)
        XCTAssertEqual(CanvasFocus.card(holding: .browser), .browser)
        XCTAssertNil(CanvasFocus.card(holding: .nobody))
        XCTAssertNil(CanvasFocus.card(holding: .elsewhere))
    }
}

#if DEBUG
/// The "Canvas focus" DialKit panel (DEBUG only): an empty store reads the
/// shipped ring, a write reads back, and both resets clear it.
@MainActor
final class CanvasFocusDialsTests: XCTestCase {
    private func suite(_ tag: String) -> UserDefaults {
        let name = "com.seansmithdesign.ghostties.tests.canvas-focus-dials.\(tag)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        addTeardownBlock { d.removePersistentDomain(forName: name) }
        return d
    }

    func testEmptyStoreReadsTheShippedRing() {
        let d = suite("empty")
        XCTAssertEqual(CanvasFocusDialPanel.read(d), CanvasFocusDialKitTuningModel(ringWidth: 1, ringOpacity: 0.4))
        XCTAssertEqual(
            CanvasFocusStyle.treatment(focused: .browser, bothCanvasesShown: true, defaults: d),
            CanvasFocusTreatment(terminal: nil, browser: CanvasFocusRing(width: 1, opacity: 0.4)))
        for key in CanvasFocusTuning.allKeys { XCTAssertNil(d.object(forKey: key), key) }
    }

    func testWriteReadsBackAndDrivesTheRing() {
        let d = suite("round-trip")
        var tuned = CanvasFocusDialPanel.read(d)
        tuned.ringWidth = 2.5
        tuned.ringOpacity = 0.8
        CanvasFocusDialPanel.write(d, from: CanvasFocusDialPanel.read(d), to: tuned)
        XCTAssertEqual(CanvasFocusDialPanel.read(d), tuned)
        XCTAssertEqual(
            CanvasFocusStyle.treatment(focused: .terminal, bothCanvasesShown: true, defaults: d).terminal,
            CanvasFocusRing(width: 2.5, opacity: 0.8))
    }

    /// Only the moved field is stored.
    func testWritesOnlyTheMovedField() {
        let d = suite("diff")
        let before = CanvasFocusDialPanel.read(d)
        var after = before
        after.ringOpacity = 0.6
        CanvasFocusDialPanel.write(d, from: before, to: after)
        XCTAssertEqual(CanvasFocusTuning.allKeys.filter { d.object(forKey: $0) != nil }, [CanvasFocusTuning.ringOpacityKey])
    }

    func testResetAndResetAllClearTheKeys() {
        XCTAssertTrue(Set(CanvasFocusTuning.allKeys).isSubset(of: SidebarDialTuning.allKeys))
        XCTAssertTrue(Set(CanvasFocusTuning.allKeys).isDisjoint(with: CanvasTuning.allKeys))

        let d = suite("reset")
        let coordinator = FocusedDialKitCoordinator<CanvasFocusDialPanel>(defaults: d, onChange: {})
        d.set(2.0, forKey: CanvasFocusTuning.ringWidthKey)
        d.set(0.9, forKey: CanvasFocusTuning.ringOpacityKey)
        coordinator.handleAction("reset")
        for key in CanvasFocusTuning.allKeys { XCTAssertNil(d.object(forKey: key), key) }
        XCTAssertEqual(coordinator.state.values, CanvasFocusDialKitTuningModel(ringWidth: 1, ringOpacity: 0.4))

        let all = suite("reset-all")
        let glass = SidebarDialKitCoordinator(defaults: all, onChange: {})
        all.set(2.0, forKey: CanvasFocusTuning.ringWidthKey)
        all.set(0.9, forKey: CanvasFocusTuning.ringOpacityKey)
        glass.handleAction("resetSidebar")
        for key in CanvasFocusTuning.allKeys { XCTAssertNil(all.object(forKey: key), key) }
    }
}
#endif
