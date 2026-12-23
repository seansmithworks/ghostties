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
    /// The agent was asking the user something when it last spoke. Nothing is
    /// typed over that. It may have been answered since (Esc says nothing),
    /// so the note still has to end up somewhere.
    case answerFirst

    /// - Parameters:
    ///   - agentPaneCount: the panes an agent is running in the foreground of,
    ///     right now. What an agent last reported is not enough: one that
    ///     crashed leaves its shell there instead.
    ///   - paneCount: all the thread's panes. Reports are per thread and not
    ///     per pane, so with more than one, a report may be another agent's.
    ///   - reported: what the thread's agent last said it was doing, however
    ///     long ago; nil when it never said.
    public static func decide(agentPaneCount: Int, paneCount: Int, reported: AgentReportedState?) -> PointDelivery {
        guard agentPaneCount == 1 else { return .copy }
        guard paneCount == 1 else { return .type(submit: false) }
        switch reported {
        case .needsInput, .needsPermission: return .answerFirst
        case .idle: return .type(submit: true)
        // At work, it can be asking about one thing while it reports another.
        // And if it hasn't said, it may be asking something. Return is the
        // user's then.
        case .busy, .ended, nil: return .type(submit: false)
        }
    }
}
