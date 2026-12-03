import Foundation
import SwiftUI
import Testing
import XCTest
@testable import Ghostty

/// The test bundle's principal class (`NSPrincipalClass` in the GhosttyTests
/// build settings). XCTest instantiates it once, when the bundle loads and
/// before any test runs, so every test in `GhosttyTests` reads and writes the
/// sidebar dials and the app's settings in a throwaway suite instead of the
/// test host's real defaults domain. That domain belongs to whichever live app
/// shares the bundle ID: live-tuned values would leak into layout and pixel
/// tests, and a test's write would reach that app's windows at their next
/// redraw. A new test cannot forget it; `scripts/check-test-defaults.sh` fails
/// any test that goes around it.
///
/// The suite is private to this process (its name carries the pid), so a
/// parallel test process starting up can't clear it mid-render. A test that
/// needs its own dial values never writes this shared suite: it binds a
/// private one around its render with `withDials(_:_:)`.
@objc(GhosttiesTestIsolation)
final class GhosttiesTestIsolation: NSObject, XCTestObservation {
    static let suiteName = "com.seansmithdesign.ghostties.tests.sidebar-dials.\(getpid())"

    override init() {
        super.init()
        let suite = UserDefaults(suiteName: Self.suiteName)!
        suite.removePersistentDomain(forName: Self.suiteName)
        SidebarDialTuning.sharedStore = suite
        AppDefaults.sharedStore = suite
        XCTestObservationCenter.shared.addTestObserver(self)
    }

    func testBundleDidFinish(_ testBundle: Bundle) {
        UserDefaults(suiteName: Self.suiteName)?.removePersistentDomain(forName: Self.suiteName)
    }
}

/// Runs `body` with every dial and `AppDefaults` reader (and every such
/// `@AppStorage` built inside it) reading a fresh private suite, seeded by
/// `configure`. Nothing
/// is written to the suite other tests read, so concurrent tests can't see
/// these values or clear them. Render inside `body`: views constructed and
/// laid out there read this suite.
@discardableResult
func withDials<R>(_ configure: (UserDefaults) -> Void = { _ in }, _ body: () throws -> R) rethrows -> R {
    let name = "com.seansmithdesign.ghostties.tests.dials.\(UUID().uuidString)"
    let suite = UserDefaults(suiteName: name)!
    defer { suite.removePersistentDomain(forName: name) }
    configure(suite)
    return try SidebarDialTuning.$scopedStore.withValue(suite) { try body() }
}

/// `withDials` for XCTest: each test method, `setUp` and `tearDown` included,
/// runs inside its own private suite, written through `defaults`. Nothing
/// needs resetting afterwards, and a nested `withDials` replaces this suite.
class PrivateDefaultsTestCase: XCTestCase {
    private(set) var defaults: UserDefaults!

    override func invokeTest() {
        withDials({ defaults = $0 }) { super.invokeTest() }
    }
}

@Suite("Test isolation: sidebar dial defaults")
struct SidebarDialIsolationTests {
    @Test("Dial readers see the test suite, not UserDefaults.standard")
    func dialReadersUseTheInjectedStore() throws {
        let key = SidebarDialTuning.trayInnerPaddingKey
        let sentinel = 12345.0
        let standardBefore = UserDefaults.standard.object(forKey: key) as? Double

        #expect(SidebarDialTuning.store !== UserDefaults.standard)
        // Whatever Dev's domain holds must not reach the production reader.
        #expect(SidebarDialTuning.trayInnerPadding() == TrayGlassStyle.innerPadding)

        withDials({ $0.set(sentinel, forKey: key) }) {
            #expect(SidebarDialTuning.trayInnerPadding() == CGFloat(sentinel))
        }
        // The value never reached the shared suite or standard.
        #expect(SidebarDialTuning.sharedStore.object(forKey: key) == nil)
        #expect(UserDefaults.standard.object(forKey: key) as? Double == standardBefore)
    }

    @Test("App settings read the test suite, not UserDefaults.standard")
    func appDefaultsUseTheInjectedStore() {
        #expect(AppDefaults.sharedStore !== UserDefaults.standard)
        #expect(AppDefaults.sharedStore === SidebarDialTuning.sharedStore)
        withDials({ $0.set(false, forKey: ApprovalFlag.defaultsKey) }) {
            #expect(!ApprovalFlag.isEnabled)
        }
        #expect(ApprovalFlag.isEnabled)
    }

    @Test("The shared suite is private to this test process")
    func sharedSuiteIsPerProcess() {
        #expect(GhosttiesTestIsolation.suiteName.hasSuffix(".\(getpid())"))
    }

    /// A dial `@AppStorage` built inside the scope reads the scoped suite.
    @Test("Views built inside withDials read the scoped suite")
    @MainActor
    func appStorageInsideScopeReadsScopedSuite() {
        struct Probe: View {
            @AppStorage(SidebarDialTuning.windowMarginKey, store: SidebarDialTuning.store) var margin = 0.0
            var body: some View { Color.clear }
        }
        let read = withDials({ $0.set(31.0, forKey: SidebarDialTuning.windowMarginKey) }) { Probe().margin }
        #expect(read == 31)
        #expect(Probe().margin == 0)
    }
}

@Suite("Locked sidebar dial defaults")
struct SidebarLockedDefaultsTests {
    /// The values tuned in the Dev DialKit, locked as the code defaults for
    /// beta.26 (re-baked 2026-10-08, light glass 2026-10-11, from Dev's stored dials, plus Sean's
    /// calls: Tint + shimmer selected row, One view, History hidden, A5
    /// Resume list). Read from an empty suite so nothing stored can mask them.
    @Test("Empty defaults read the locked, tuned values")
    func emptyDefaultsEqualTunedSnapshot() throws {
        let name = "com.seansmithdesign.ghostties.tests.locked-defaults"
        let d = try #require(UserDefaults(suiteName: name))
        d.removePersistentDomain(forName: name)
        defer { d.removePersistentDomain(forName: name) }

        #expect(SidebarDialTuning.windowMargin(defaults: d) == 8)
        #expect(SidebarDialTuning.trayHorizontalButtonSize(defaults: d) == 48)
        #expect(SidebarDialTuning.trayHorizontalIconSize(defaults: d) == 18)
        #expect(SidebarDialTuning.trayVerticalIconSize(defaults: d) == 18)
        #expect(SidebarDialTuning.trayInnerPadding(defaults: d) == 2)
        #expect(SidebarDialTuning.trayGroupGap(defaults: d) == 8)
        #expect(SidebarDialTuning.trayWidth(defaults: d) == .split)
        #expect(SidebarDialTuning.trayGlassInteractive(defaults: d))
        #expect(SidebarDialTuning.trayGlassCornerStyle(defaults: d) == .radius)
        #expect(SidebarDialTuning.trayCornerRadius(defaults: d) == WorkspaceLayout.windowCornerRadius - 8)
        #expect(SidebarDialTuning.selectedTitleWeight(defaults: d) == .regular)
        #expect(SidebarDialTuning.contentPaddingLeading(defaults: d) == 0)
        #expect(SidebarDialTuning.contentPaddingTop(defaults: d) == 0)
        #expect(SidebarDialTuning.listToTrayGap(defaults: d) == 0)
        #expect(SidebarDialTuning.railExtraWidth(defaults: d) == 0)
        #expect(SidebarDialTuning.rowHeight(defaults: d) == 48)
        #expect(SidebarDialTuning.rowGap(defaults: d) == 4)
        #expect(SidebarDialTuning.rowTitleSize(defaults: d) == 14)
        #expect(SidebarDialTuning.rowSubtitleSize(defaults: d) == 12)
        #expect(SidebarDialTuning.rowGhostSize(defaults: d) == 16)
        #expect(SidebarDialTuning.rowLeadingPadding(defaults: d) == 4)
        // Spacing ramp (2026-12-03): the tuned 20 / 6 moved onto the 8pt
        // grid (SpaceRamp.swift, DESIGN.md §5); the dials still tune them.
        #expect(SidebarDialTuning.rowTrailingPadding(defaults: d) == 16)
        #expect(SidebarDialTuning.groupCardInset(defaults: d) == 4)
        // Tiles on the 8pt grid (Sean, 2026-10-10): sidebar 32 / glyph 16,
        // rail 40 / glyph 16, text 14 in both (the even ramp, 2026-12-02).
        #expect(SidebarDialTuning.sidebarProjectTileSize(defaults: d) == 32)
        #expect(SidebarDialTuning.sidebarProjectTileText(defaults: d) == 14)
        #expect(SidebarDialTuning.sidebarThreadTileSize(defaults: d) == 32)
        #expect(SidebarDialTuning.sidebarThreadTileIcon(defaults: d) == 16)
        #expect(SidebarDialTuning.railProjectTileSize(defaults: d) == 40)
        #expect(SidebarDialTuning.railProjectTileText(defaults: d) == 14)
        #expect(SidebarDialTuning.railThreadTileSize(defaults: d) == 40)
        #expect(SidebarDialTuning.railThreadTileIcon(defaults: d) == 16)
        #expect(SidebarDialTuning.railTrayPillSize(defaults: d) == 48)
        #expect(SidebarDialTuning.railTrayIconGap(defaults: d) == 30)
        #expect(SidebarDialTuning.trayHoverInset(defaults: d) == 4)
        #expect(SidebarDialTuning.projectsLayout(defaults: d) == .oneView)
        #expect(!SidebarDialTuning.historyInSidebar(defaults: d))
        #expect(ComposerResumeLayout.current(defaults: d) == .list)
        #expect(ComposerSingleLineShadowDials.radius(defaults: d) == 48)
        #expect(ComposerSingleLineShadowDials.yOffset(defaults: d) == 43)
        #expect(ComposerSingleLineShadowDials.opacity(defaults: d) == 0.34)

        // Sean's second DialKit export (2026-10-11), baked as the light
        // defaults; the shadow re-tuned to 12%, radius 8, y 4 (beta.27).
        let light = SidebarDialTuning.trayGlass(for: .light, defaults: d)
        #expect(light == TrayGlassStyle.Look(
            variant: .identity, tintOpacity: 0.35, surfaceOpacity: 0.6,
            rimWidth: 1, rimOpacity: 0.6,
            shadowOpacity: 0.12, shadowRadius: 8, shadowYOffset: 4,
            chromaticIntensity: 0.15, chromaticWidth: 1.5, chromaticRotation: 80, chromaticBlur: 2.5,
            chromaticPalette: .signal, chromaticBlend: .normal,
            specularStrength: 0.75, specularAngle: 270,
            backdropMaterial: .regular, backdropOpacity: 0.75, surfaceBlur: 6
        ))

        // Every state's "Tray shadow" default is that light shadow.
        for state in SidebarDialTuning.TrayShadowState.allCases {
            let look = SidebarDialTuning.trayGlass(for: .light, state: state, defaults: d)
            #expect(look.shadowOpacity == 0.12 && look.shadowRadius == 8 && look.shadowYOffset == 4, "\(state)")
        }

        // The same export's dark set; its rim now draws in `borderDark`, not white.
        let dark = SidebarDialTuning.trayGlass(for: .dark, defaults: d)
        #expect(dark == TrayGlassStyle.Look(
            variant: .identity, tintOpacity: 0.35, surfaceOpacity: 0.6,
            rimWidth: 1, rimOpacity: 0.6,
            shadowOpacity: 0.4, shadowRadius: 12, shadowYOffset: 4,
            chromaticIntensity: 0.15, chromaticWidth: 1.5, chromaticRotation: 80, chromaticBlur: 2.5,
            chromaticPalette: .signal, chromaticBlend: .normal,
            specularStrength: 0.1, specularAngle: 270,
            backdropMaterial: .regular, backdropOpacity: 0.75, surfaceBlur: 6
        ))
    }
}
