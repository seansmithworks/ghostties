import Foundation
import Testing
@testable import Ghostty

struct DispatchSessionTests {
    private func session(launcher: String?, hasResume: Bool = true) -> AgentSession {
        AgentSession(
            name: "Fixture",
            templateId: UUID(),
            projectId: UUID(),
            resume: hasResume ? AgentResume(agent: .claude, sessionId: "fixture", launcher: launcher) : nil
        )
    }

    @Test func ccdLauncherIsDispatch() {
        #expect(session(launcher: "ccd").isDispatchSession)
    }

    @Test func rowAccessibilityLabelSpeaksDispatch() {
        let kind = SessionIndicatorState.idle.statusGlyphKind
        let on = RecentsRowView.accessibilityLabel(name: "n", projectName: "p", kind: kind, isDispatch: true, isActive: false)
        let off = RecentsRowView.accessibilityLabel(name: "n", projectName: "p", kind: kind, isActive: false)
        #expect(on.contains("dispatch session"))
        #expect(!off.contains("dispatch session"))
    }

    @Test func otherLaunchersAndNoRecordAreNot() {
        #expect(!session(launcher: "cco").isDispatchSession)
        #expect(!session(launcher: "devdesk").isDispatchSession)
        #expect(!session(launcher: nil).isDispatchSession)
        #expect(!session(launcher: nil, hasResume: false).isDispatchSession)
    }
}
