import Foundation

/// A page that answers DevTools commands. The app's is a `CEFBrowserView`.
@MainActor
public protocol PageDevTools: AnyObject {
    /// Runs `method`. `done` gets its result, or nil when the page refused it
    /// or went away before answering.
    func run(_ method: String, _ params: [String: Any], done: @escaping @MainActor ([String: Any]?) -> Void)
}

/// One go at pointing on one page: puts `browser-point.js` there, hands on
/// what the user sends, and ends when they close it or the page leaves.
///
/// The script runs in an isolated world, so the page's own scripts can't call
/// it or answer in its place. It is asked for one message at a time, with a
/// call that settles when there is one; a page that navigates drops that
/// call, which is how the end of the page is known.
@MainActor
public final class PointSession {
    public struct Options: Equatable, Sendable {
        public var dark: Bool
        /// No agent to type to: the note goes to the clipboard.
        public var copies: Bool

        public init(dark: Bool, copies: Bool) {
            (self.dark, self.copies) = (dark, copies)
        }
    }

    private enum State: Equatable {
        case starting, running(context: Int), ended
    }

    private let page: PageDevTools
    private let script: String
    private let options: Options
    /// Takes a note, and says when it's done why it couldn't be delivered, to
    /// show the user, or nil when it was.
    private let deliver: (PointNote, @escaping (String?) -> Void) -> Void
    private let onEnd: () -> Void
    private var state: State = .starting

    public init(
        page: PageDevTools,
        script: String,
        options: Options,
        deliver: @escaping (PointNote, @escaping (String?) -> Void) -> Void,
        onEnd: @escaping () -> Void
    ) {
        self.page = page
        self.script = script
        self.options = options
        self.deliver = deliver
        self.onEnd = onEnd
    }

    public func start() {
        page.run("Page.getFrameTree", [:]) { [weak self] result in
            guard let self, state == .starting else { return }
            guard let frame = ((result?["frameTree"] as? [String: Any])?["frame"] as? [String: Any])?["id"] as? String else {
                return finish()
            }
            page.run("Page.createIsolatedWorld", ["frameId": frame, "worldName": "Ghostties"]) { [weak self] result in
                guard let self, state == .starting else { return }
                guard let context = result?["executionContextId"] as? Int else { return finish() }
                state = .running(context: context)
                evaluate("\(script)\n;ghosttiesPoint.start({dark: \(options.dark), copies: \(options.copies)})") { [weak self] answered, _ in
                    if answered { self?.listen() } else { self?.finish() }
                }
            }
        }
    }

    /// Takes everything off the page.
    public func end() {
        guard state != .ended else { return }
        evaluate("globalThis.ghosttiesPoint?.end()") { _, _ in }
        finish()
    }

    private func finish() {
        guard state != .ended else { return }
        state = .ended
        onEnd()
    }

    private func listen() {
        evaluate("ghosttiesPoint.next()") { [weak self] answered, message in
            guard let self, state != .ended else { return }
            guard answered, let message = message as? [String: Any], message["type"] as? String == "send" else { return end() }
            if let note = Self.note(from: message) {
                deliver(note) { [weak self] in self?.tell($0) }
            } else {
                tell("That couldn't be read. Try again.")
            }
            listen()
        }
    }

    private func tell(_ problem: String?) {
        // A JSON string is a JavaScript string.
        let argument = problem.flatMap { try? JSONEncoder().encode($0) }.map { String(decoding: $0, as: UTF8.self) } ?? "null"
        evaluate("ghosttiesPoint.sent(\(argument))") { _, _ in }
    }

    static func note(from message: [String: Any]) -> PointNote? {
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return nil }
        return try? JSONDecoder().decode(PointNote.self, from: data)
    }

    /// Runs `expression` in the script's world. `done` gets whether it ran,
    /// and its value once it settles.
    private func evaluate(_ expression: String, done: @escaping @MainActor (Bool, Any?) -> Void) {
        guard case .running(let context) = state else { return }
        let params: [String: Any] = [
            "expression": expression,
            "contextId": context,
            "awaitPromise": true,
            "returnByValue": true,
        ]
        page.run("Runtime.evaluate", params) { result in
            done(result != nil && result?["exceptionDetails"] == nil, (result?["result"] as? [String: Any])?["value"])
        }
    }
}
