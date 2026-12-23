import AppKit
import GhosttiesCore

/// Pointing at the page in the browser panel: on or off, and on which page.
/// The work is `PointSession`'s; this ties it to the page's view.
@MainActor
final class BrowserPointing {
    /// Told when pointing starts or stops, whoever stopped it.
    var onChange: (Bool) -> Void = { _ in }

    private var session: PointSession?
    private weak var page: CEFBrowserView?

    var isOn: Bool { session != nil }

    func start(
        on page: CEFBrowserView,
        options: PointSession.Options,
        deliver: @escaping (PointNote, @escaping (String?) -> Void) -> Void
    ) {
        end()
        guard let script = Self.script else {
            assertionFailure("browser-point.js is missing from the app")
            onChange(false)
            return
        }
        self.page = page
        let session = PointSession(page: page, script: script, options: options, deliver: deliver) { [weak self] in
            self?.session = nil
            self?.onChange(false)
        }
        self.session = session
        onChange(true)
        session.start()
    }

    func end() { session?.end() }

    /// Stops unless `page` is the one being pointed at: a note belongs to the
    /// page the user can see.
    func end(unlessOn page: NSView?) {
        if page == nil || page !== self.page { end() }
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
