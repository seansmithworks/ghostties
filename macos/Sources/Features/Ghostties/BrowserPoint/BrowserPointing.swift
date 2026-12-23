import AppKit
import Combine
import GhosttiesCore

/// Pointing at the page in the browser panel: on or off, and on which page.
/// The work is `PointSession`'s; this ties it to the page's view and the card.
@MainActor
final class BrowserPointing: ObservableObject {
    /// Told when pointing starts, stops (whoever stopped it), or has
    /// something new for the card to show.
    var onChange: () -> Void = {}

    private(set) var session: PointSession?
    /// Whether a note goes on the clipboard, since no agent is listening.
    private(set) var copies = false
    private weak var page: NSView?

    var isOn: Bool { session != nil }

    func start(
        on page: NSView & PageDevTools, copies: Bool,
        now: (() -> TimeInterval)? = nil, later: PointSession.Later? = nil,
        deliver: @escaping PointSession.Delivery
    ) {
        end()
        guard let script = Self.script else {
            assertionFailure("browser-point.js is missing from the app")
            return
        }
        self.page = page
        self.copies = copies
        let session = PointSession(
            page: page, script: script, deliver: deliver,
            onChange: { [weak self] in self?.changed() },
            onEnd: { [weak self] in
                self?.session = nil
                self?.changed()
            },
            now: now, later: later
        )
        self.session = session
        changed()
        session.start()
    }

    func end() { session?.end() }

    /// Stops unless `page` is the one being pointed at: a note belongs to the
    /// page the user can see.
    func end(unlessOn page: NSView?) {
        if page == nil || page !== self.page { end() }
    }

    private func changed() {
        objectWillChange.send()
        onChange()
    }

    static let script: String? = Bundle.main.url(forResource: "browser-point", withExtension: "js")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
}

extension CEFBrowserView: PageDevTools {
    public func run(_ method: String, _ params: [String: Any], done: @escaping @MainActor ([String: Any]?) -> Void) {
        runDevToolsMethod(method, params: params) { result in
            // Documented to arrive on the main thread.
            MainActor.assumeIsolated { done(result) }
        }
    }
}
