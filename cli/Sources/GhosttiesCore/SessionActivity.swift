import Foundation

/// Live status of a running session. Not persisted.
public enum SessionStatus: Equatable, Sendable {
    /// Process is alive and running.
    case running
    /// Process exited naturally (process_alive was false when surface closed).
    case exited
    /// Command completed successfully (exit code 0).
    case completed
    /// Command failed with a non-zero exit code.
    case error(exitCode: Int16)
    /// Surface was closed while the process was still running (force-killed by user).
    case killed

    /// Whether the underlying process is still alive.
    public var isAlive: Bool {
        switch self {
        case .running: return true
        case .exited, .completed, .error, .killed: return false
        }
    }
}

/// View-layer state combining lifecycle status + output activity + prompt state.
///
/// `SessionStatus` tracks *what happened* to the process. This enum tracks
/// *what the user should see* — it folds in output recency and shell prompt signals
/// so the ghost indicator can distinguish seven distinct visual states.
///
/// Conforms to `Comparable` so project headers can aggregate by priority.
/// States needing user attention (`needsAttention`, `waiting`) rank highest below `error`.
public enum SessionIndicatorState: Comparable, Sendable {
    case inactive       // exited/completed/killed — collapsed, outline ghost
    case idle           // at shell prompt, nothing to do
    case processing     // actively producing output
    case longRunning    // processing for 30+ min continuously
    case waiting        // silent, not at shell prompt (subprocess may be running)
    case needsAttention // agent blocked on user input (permission prompt, question)
    case error

    /// The priority for aggregation — higher value wins in project headers.
    private var priority: Int {
        switch self {
        case .inactive:       return 0
        case .idle:           return 1
        case .processing:     return 2
        case .longRunning:    return 3
        case .waiting:        return 4
        case .needsAttention: return 5
        case .error:          return 6
        }
    }

    public static func < (lhs: SessionIndicatorState, rhs: SessionIndicatorState) -> Bool {
        lhs.priority < rhs.priority
    }
}

/// What the agent itself last said it was doing, through its status hook.
public enum AgentReportedState: Equatable, Sendable {
    case busy
    case idle
    case needsInput
    case needsPermission
    case ended

    /// The indicator this report stands for; nil for `.ended`, which leaves
    /// the answer to `SessionActivity`'s own signals.
    public func indicator(isLongRunning: Bool) -> SessionIndicatorState? {
        switch self {
        case .busy: return isLongRunning ? .longRunning : .processing
        case .idle: return .idle
        case .needsInput, .needsPermission: return .needsAttention
        case .ended: return nil
        }
    }
}

/// What a session's agent is doing, whichever view shows it.
///
/// A session is the agent's work; a terminal is one way of looking at it.
/// This is the part that belongs to the work: when the agent last produced
/// output, how long it has been at it, and whether it is waiting for the
/// user. It lives in `GhosttiesCore` so it cannot reach a terminal type, and
/// so `swift test` runs its tests in CI (app-hosted tests only compile there).
public struct SessionActivity: Equatable, Sendable {
    /// How long after the last output before a running session stops reading
    /// as processing.
    public static let activityThreshold: ContinuousClock.Duration = .seconds(2)

    /// How long a session must be continuously processing before it reads as
    /// long-running.
    public static let longRunningThreshold: ContinuousClock.Duration = .seconds(1800)

    /// When the session last produced output (title change as proxy).
    public private(set) var lastOutputAt: ContinuousClock.Instant?

    /// When the session entered its current stretch of continuous work.
    public private(set) var processingStartedAt: ContinuousClock.Instant?

    /// Whether the session is at a shell prompt (OSC 133;B received). Any
    /// output clears it.
    public private(set) var isAtPrompt: Bool

    /// The last title seen, a proxy for the last line of output when
    /// deciding whether the agent is asking something.
    public private(set) var lastTitle: String?

    public init(
        lastOutputAt: ContinuousClock.Instant? = nil,
        processingStartedAt: ContinuousClock.Instant? = nil,
        isAtPrompt: Bool = false,
        lastTitle: String? = nil
    ) {
        self.lastOutputAt = lastOutputAt
        self.processingStartedAt = processingStartedAt
        self.isAtPrompt = isAtPrompt
        self.lastTitle = lastTitle
    }

    // MARK: - Signals

    /// The session produced output. An empty or missing `title` keeps the
    /// last one.
    public mutating func noteOutput(title: String?, at now: ContinuousClock.Instant = .now) {
        lastOutputAt = now
        // Output means we're no longer at the prompt.
        isAtPrompt = false
        // Start tracking processing duration if not already.
        if processingStartedAt == nil { processingStartedAt = now }
        if let title, !title.isEmpty { lastTitle = title }
    }

    /// The shell is at its prompt, ready for a command.
    public mutating func notePromptReady() {
        isAtPrompt = true
        processingStartedAt = nil
    }

    /// The agent reported the end of its turn: the current stretch of work is
    /// over, though nothing says a shell prompt is showing.
    public mutating func noteTurnEnded() {
        processingStartedAt = nil
    }

    // MARK: - Indicator

    /// The indicator for a session with this activity.
    ///
    /// Combines lifecycle status, output recency, and shell prompt signals into
    /// one of seven visual states. For running sessions:
    /// - A state the agent reported (if any, and not ended) wins outright
    /// - Recent output → processing (or long-running if 30+ min continuous)
    /// - No recent output + at shell prompt → idle
    /// - No recent output + NOT at prompt + likely prompting → needsAttention
    /// - No recent output + NOT at shell prompt → waiting, or idle for an agent
    ///
    /// `reported` and `isAgent` are lookups the caller owns; each is read
    /// only when the answer depends on it.
    public func indicator(
        status: SessionStatus,
        reported: @autoclosure () -> AgentReportedState?,
        isAgent: @autoclosure () -> Bool,
        now: ContinuousClock.Instant = .now
    ) -> SessionIndicatorState {
        switch status {
        case .running:
            if let mapped = reported()?.indicator(isLongRunning: isLongRunning(at: now)) {
                return mapped
            }
            // Check if the session has produced output recently.
            if let lastOutputAt, now - lastOutputAt < Self.activityThreshold {
                return isLongRunning(at: now) ? .longRunning : .processing
            }
            // No recent output — check if we're at a shell prompt.
            if isAtPrompt { return .idle }
            // Not at prompt — check if the agent is likely prompting for user input.
            if isLikelyPromptingForInput { return .needsAttention }
            // Silent, not at a shell prompt, no prompt-shaped title. For plain
            // shell sessions `isAtPrompt` is a trustworthy signal (driven by
            // real OSC 133 markers), so silence-without-it genuinely means
            // "waiting on something". Agent-kind sessions (Claude Code, custom
            // agent CLIs) are full-screen TUIs that never emit OSC 133 — for
            // those, `isAtPrompt` is permanently false and silence alone is not
            // evidence the user is needed. Absence of evidence must fall back
            // to the low-salience state, not an attention-seeking one.
            return isAgent() ? .idle : .waiting

        case .completed, .exited, .killed:
            return .inactive

        case .error:
            return .error
        }
    }

    private func isLongRunning(at now: ContinuousClock.Instant) -> Bool {
        guard let processingStartedAt else { return false }
        return now - processingStartedAt > Self.longRunningThreshold
    }

    /// Known prompt patterns for detecting "needs attention" state.
    private static let promptPatterns: [String] = [
        "\\[Y/n\\]", "\\[y/N\\]", "\\[yes/no\\]",
        "Allow\\s", "Do you want", "Press Enter",
        "Confirm", "approve", "permission",
        "\\(y\\)", "\\(yes\\)",
    ]

    /// Whether the session is likely blocked on user input, from its last title.
    ///
    /// Uses two layers of detection:
    /// - Layer 1: it ends with `?` or `:` (prompt character heuristic)
    /// - Layer 2: known prompt patterns (permission prompts, yes/no, confirm)
    ///
    /// A pattern match is a strong signal on its own. A prompt character is
    /// weaker, so it needs a line long enough to be meaningful (> 3 chars).
    private var isLikelyPromptingForInput: Bool {
        guard let lastTitle else { return false }
        let trimmed = lastTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let endsWithPromptChar = trimmed.hasSuffix("?") || trimmed.hasSuffix(":")
        let matchesPattern = Self.promptPatterns.contains { pattern in
            trimmed.range(of: pattern, options: .regularExpression) != nil
        }
        return matchesPattern || (endsWithPromptChar && trimmed.count > 3)
    }
}
