import Foundation

/// Where a note about a page goes, given what the thread's agent is doing.
///
/// The note is typed into a terminal, so the question is what is listening
/// there. A shell would run it, and a permission prompt takes Return as yes.
public enum PointDelivery: Equatable, Sendable {
    /// Typed into the agent's prompt, and sent if `submit`.
    case type(submit: Bool)
    /// Nothing there reads notes: it goes on the clipboard.
    case copy
    /// The agent is asking the user something: nothing is typed over that.
    case answerFirst

    /// - Parameters:
    ///   - isAgentRunning: an agent has reported from this thread and hasn't
    ///     said it ended.
    ///   - reported: what it last said it was doing; nil when that is too old
    ///     to go by, or it never said.
    ///   - paneCount: the panes in the thread's terminal. Nothing says which
    ///     one the agent is in, so more than one is nobody's.
    public static func decide(
        isAgentRunning: Bool,
        reported: AgentReportedState?,
        paneCount: Int
    ) -> PointDelivery {
        guard isAgentRunning, paneCount == 1 else { return .copy }
        switch reported {
        case .needsInput, .needsPermission: return .answerFirst
        case .idle, .busy: return .type(submit: true)
        case nil: return .type(submit: false)
        case .ended: return .copy
        }
    }
}
