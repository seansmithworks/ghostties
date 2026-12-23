import Foundation

/// Where a note about a page goes, given what the thread's agent is doing.
///
/// The note is typed into a terminal, so the question is what is listening
/// there. A shell would run it, and a permission prompt takes Return as yes.
public enum PointDelivery: Equatable, Sendable {
    /// Typed at the agent's prompt, and sent if `submit`.
    case type(submit: Bool)
    /// Nothing there reads notes: it goes on the clipboard.
    case copy
    /// The agent is asking the user something: nothing is typed over that.
    case answerFirst

    /// - Parameters:
    ///   - agentPaneCount: the panes whose foreground process is the agent
    ///     itself, right now. What an agent last reported is not enough: one
    ///     that crashed or was suspended leaves its shell there instead.
    ///   - reported: what the agent last said it was doing, however long ago;
    ///     nil when it never said.
    public static func decide(agentPaneCount: Int, reported: AgentReportedState?) -> PointDelivery {
        guard agentPaneCount == 1 else { return .copy }
        switch reported {
        case .needsInput, .needsPermission: return .answerFirst
        case .idle, .busy: return .type(submit: true)
        // It hasn't said, so it may be asking something: Return is the user's.
        case .ended, nil: return .type(submit: false)
        }
    }
}
