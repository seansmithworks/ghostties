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
/// call, which is how the end of the page is known. Only a recording goes on
/// from there: on the next page, with what it had.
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

    /// What a note comes with, besides itself.
    public typealias Delivery = (PointNote, [PointRecorder.Frame], @escaping (String?) -> Void) -> Void

    private let page: PageDevTools
    private let script: String
    private let options: Options
    /// Takes a note, and says when it's done why it couldn't be delivered, to
    /// show the user, or nil when it was.
    private let deliver: Delivery
    private let onEnd: () -> Void
    private var state: State = .starting
    private let later: PointRecorder.Later
    private let recorder: PointRecorder
    private var moments: [PointNote.Clip.Moment] = []
    /// What was picked before the recording started, to take to the next page.
    private var kept: [Any] = []
    /// Tries left at finding the page a recording goes on at.
    private var tries = 0

    public init(
        page: PageDevTools,
        script: String,
        options: Options,
        deliver: @escaping Delivery,
        onEnd: @escaping () -> Void,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        later: @escaping PointRecorder.Later = { delay, act in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { act() } }
        }
    ) {
        self.page = page
        self.script = script
        self.options = options
        self.deliver = deliver
        self.onEnd = onEnd
        self.later = later
        self.recorder = PointRecorder(page: page, now: now, later: later)
    }

    public func start() {
        page.run("Page.getFrameTree", [:]) { [weak self] result in
            guard let self, state == .starting else { return }
            guard let frame = ((result?["frameTree"] as? [String: Any])?["frame"] as? [String: Any])?["id"] as? String else {
                return lost()
            }
            page.run("Page.createIsolatedWorld", ["frameId": frame, "worldName": "Ghostties"]) { [weak self] result in
                guard let self, state == .starting else { return }
                guard let context = result?["executionContextId"] as? Int else { return lost() }
                state = .running(context: context)
                evaluate("\(script)\n;ghosttiesPoint.start(\(startOptions))") { [weak self] answered, _ in
                    if answered { self?.listen() } else { self?.lost() }
                }
            }
        }
    }

    private var startOptions: String {
        var fields: [String: Any] = ["dark": options.dark, "copies": options.copies]
        if recorder.isRunning {
            fields["elapsed"] = recorder.elapsed
            fields["kept"] = kept
        }
        let json = try? JSONSerialization.data(withJSONObject: fields, options: .sortedKeys)
        return json.map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    /// The page left, or wasn't there. A recording goes on at the next one,
    /// which may take a moment to arrive; anything else is over.
    private func lost() {
        guard state != .ended else { return }
        guard recorder.isRunning, tries > 0 else { return finish() }
        tries -= 1
        state = .starting
        later(0.25) { [weak self] in
            if self?.state == .starting { self?.start() }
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
        recorder.stop()
        onEnd()
    }

    private func listen() {
        evaluate("ghosttiesPoint.next()") { [weak self] answered, message in
            guard let self, state != .ended else { return }
            guard answered, let message = message as? [String: Any] else { return lost() }
            guard hear(message) else { return end() }
            listen()
        }
    }

    /// Whether to keep listening.
    private func hear(_ message: [String: Any]) -> Bool {
        switch message["type"] as? String {
        case "send":
            guard var note = Self.note(from: message) else {
                tell("That couldn't be read. Try again.")
                return true
            }
            note.clip?.moments = moments
            deliver(note, note.clip == nil ? [] : recorder.frames) { [weak self] in self?.tell($0) }
        case "record":
            kept = message["items"] as? [Any] ?? []
            moments = []
            tries = 40
            recorder.start()
        case "moment":
            guard recorder.isRunning, let at = message["at"] as? Double, let what = message["what"] as? String else { break }
            moments.append(.init(at: at, what: what))
        case "cut", "drop":
            recorder.stop()
        default:
            return false
        }
        return true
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
