import Foundation
import Testing
@testable import Ghostty

/// In fixture mode the composer store and the Cmd+T preference must use the
/// throwaway `ghostties.capture.<pid>` suite, never Sean's real Dev domain.
@MainActor
@Suite(.serialized)
struct CaptureFixtureDefaultsTests {

    private let suiteName = "ghostties.capture.\(ProcessInfo.processInfo.processIdentifier)"
    private let probeKey = "ghostties.captureFixtureDefaultsTests.probe"

    @Test func suiteNameIsPerProcess() {
        #expect(CaptureFixture.defaultsSuiteName == suiteName)
    }

    @Test func storeResolvesToCaptureSuiteInFixtureMode() {
        let store = SessionComposerStore(captureFixtureActive: true)
        defer { CaptureFixture.cleanUpDefaults(fixtureActive: true) }
        store.defaultsForTesting.set("x", forKey: probeKey)
        let suite = UserDefaults(suiteName: suiteName)!
        #expect(suite.string(forKey: probeKey) == "x")
        #expect(UserDefaults.standard.object(forKey: probeKey) == nil)
    }

    @Test func storeUsesStandardOutsideFixtureMode() {
        let store = SessionComposerStore(captureFixtureActive: false)
        #expect(store.defaultsForTesting === AppDefaults.sharedStore)
    }

    @Test func prefResolvesToCaptureSuiteInFixtureMode() {
        let defaults = WorkspaceViewContainer.composerPreferenceDefaults(fixtureActive: true)
        let key = "ghostties.newSessionOpensComposer"
        defer { CaptureFixture.cleanUpDefaults(fixtureActive: true) }
        defaults.set(false, forKey: key)
        #expect(WorkspaceViewContainer.newSessionOpensComposer(in: defaults) == false)
        #expect(UserDefaults(suiteName: suiteName)!.object(forKey: "ghostties.newSessionOpensComposer") != nil)
        #expect(WorkspaceViewContainer.composerPreferenceDefaults(fixtureActive: false) === AppDefaults.sharedStore)
    }

    @Test func cleanupRemovesTheSuite() {
        let defaults = CaptureFixture.defaults(fixtureActive: true)
        defaults.set("x", forKey: probeKey)
        #expect(defaults.string(forKey: probeKey) == "x")
        CaptureFixture.cleanUpDefaults(fixtureActive: true)
        let path = CaptureFixture.defaultsPlistURL.path
        #expect(!FileManager.default.fileExists(atPath: path))
        #expect(UserDefaults(suiteName: suiteName)!.string(forKey: probeKey) == nil)
        #expect(defaults.string(forKey: probeKey) == nil)
        #expect(UserDefaults.standard.persistentDomain(forName: suiteName)?.isEmpty ?? true)
        // cfprefsd can write the emptied domain back as an empty plist (see
        // `cleanUpDefaults`), so a file may return; it must never hold a key.
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if let data = FileManager.default.contents(atPath: path) {
                let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
                guard (plist as? [String: Any])?.isEmpty == true else {
                    Issue.record("the plist came back holding \(String(describing: plist))")
                    return
                }
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
    }
}
