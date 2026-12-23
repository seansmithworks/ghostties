import Foundation

/// Which of a thread's views is on the canvas: its terminal, its browser, or
/// both side by side. Neither view is the main one; a thread remembers what
/// it was showing and comes back to it.
public enum SessionCanvas: String, Equatable, Sendable, CaseIterable {
    case terminal
    case both
    case browser

    public var showsTerminal: Bool { self != .browser }
    public var showsBrowser: Bool { self != .terminal }

    /// "Toggle Browser" (Cmd+B): puts the browser away, whatever size it was,
    /// or brings it back beside the terminal.
    public var togglingBrowser: SessionCanvas {
        showsBrowser ? .terminal : .both
    }

    /// The browser bar's expand button: the whole canvas, or back beside the
    /// terminal.
    public var togglingFullCanvas: SessionCanvas {
        self == .browser ? .both : .browser
    }

    /// Something opened a page for the user to look at (an agent, a clicked
    /// link): the browser comes up beside the terminal, unless it is already
    /// showing, in which case it stays the size the user gave it.
    public var revealingBrowser: SessionCanvas {
        showsBrowser ? self : .both
    }
}

/// What each thread was last showing. Runtime only: a thread's browser does
/// not outlive a launch, so neither does its place on the canvas.
public struct SessionCanvases: Equatable, Sendable {
    private var canvases: [UUID: SessionCanvas] = [:]

    public init() {}

    /// A thread whose browser has never been moved shows both.
    public subscript(thread: UUID) -> SessionCanvas {
        get { canvases[thread] ?? .both }
        set { canvases[thread] = newValue }
    }

    /// The thread's browser closed, so the next one starts beside the
    /// terminal.
    public mutating func forget(_ thread: UUID) {
        canvases.removeValue(forKey: thread)
    }
}
