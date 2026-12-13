import Foundation

/// ⌥⌘←/→ (upstream's `goto_split:left/right`) also moves keyboard focus
/// between a thread's terminal and the browser beside it. Splits keep
/// priority; with no browser on screen the key is upstream's, untouched.
enum BrowserFocusSwap {
    enum Direction: Equatable {
        case left
        case right
    }

    /// Which card holds the keys.
    enum Focus: Equatable {
        case terminal
        case browser
    }

    /// Where the keys go, or nil to leave the key to upstream's handling.
    /// `browserSide` is nil when no browser is beside the terminal.
    static func route(
        direction: Direction,
        hasSplitInDirection: Bool,
        browserSide: Direction?,
        focus: Focus
    ) -> Focus? {
        guard let browserSide else { return nil }
        switch focus {
        case .terminal:
            return !hasSplitInDirection && direction == browserSide ? .browser : nil
        case .browser:
            return direction != browserSide ? .terminal : nil
        }
    }
}
