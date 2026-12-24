import AppKit

/// What a left click on a link in a Ghostties thread does, the way a browser
/// treats links: a plain click opens it in the thread's paired browser in
/// front, Cmd-click opens it in a background tab. Web links, and files and
/// folders that exist (images, html, text alike), all go there. Anything
/// else keeps the terminal's own click.
enum LinkRouting {
    enum Placement: Equatable {
        /// The browser shows it and takes the keys.
        case foreground
        /// A new tab behind the current one; the terminal keeps the keys.
        case background
    }

    struct Open: Equatable {
        let target: AgentBrowserTarget
        let placement: Placement
    }

    /// The whole decision. `link` is the text under the pointer (a URL, an
    /// OSC 8 target, or a path as printed); `sessionId` is the surface's
    /// thread stamp (nil for split panes and plain windows);
    /// `browserAvailable` says a window owns that thread and can host a
    /// browser; `pwd` is the terminal's working directory (OSC 7). Nil means
    /// the click is the terminal's.
    static func route(
        link: String,
        modifiers: NSEvent.ModifierFlags,
        sessionId: UUID?,
        browserAvailable: Bool,
        pwd: String?,
        fileManager: FileManager = .default
    ) -> Open? {
        guard sessionId != nil, browserAvailable,
              let placement = placement(for: modifiers),
              let target = target(for: link, pwd: pwd, fileManager: fileManager)
        else { return nil }
        return Open(target: target, placement: placement)
    }

    /// The link a click opens and the hover card previews, or nil when there
    /// is none: what the engine found, else the word there. Either may be one
    /// row's piece of a path the program wrapped, and then the whole path
    /// wins: `README.md` under `/repo/docs/` is `/repo/docs/README.md`, even
    /// with a `README.md` in the working directory.
    static func find(_ query: LinkPreviewQuery, fileManager: FileManager = .default) -> Found? {
        var found: Found?
        for (text, isWord) in [(query.link, false), (query.word, true)] where found == nil {
            guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines),
                  target(for: text, pwd: query.pwd, fileManager: fileManager) != nil else { continue }
            found = Found(link: text, isWord: isWord)
        }
        for whole in query.wrapped where found.map({ whole.contains($0.link) }) ?? true {
            if resolvePath(whole, pwd: query.pwd, fileManager: fileManager) != nil {
                return Found(link: whole, isWord: false)
            }
        }
        return found
    }

    struct Found: Equatable {
        let link: String
        /// A bare word that names a file.
        let isWord: Bool
    }

    /// No modifier opens in front, Command alone behind. Shift, Option and
    /// Control keep their terminal meanings (extend selection, rectangle
    /// select, context menu).
    static func placement(for modifiers: NSEvent.ModifierFlags) -> Placement? {
        switch modifiers.intersection([.shift, .control, .option, .command]) {
        case []: return .foreground
        case .command: return .background
        default: return nil
        }
    }

    static func isWeb(_ link: String) -> Bool {
        let lowered = link.lowercased()
        return lowered.hasPrefix("http://") || lowered.hasPrefix("https://")
    }

    /// An http(s) link `UntrustedURL` allows, a `file://` URL, or a path,
    /// resolved by `resolvePath`. Mail, ssh and other schemes are nil.
    static func target(for link: String, pwd: String?, fileManager: FileManager = .default) -> AgentBrowserTarget? {
        if isWeb(link) {
            guard case .allow = UntrustedURL(link).decision else { return nil }
            return .url(link)
        }
        if link.lowercased().hasPrefix("file://") {
            guard let url = URL(string: link), url.isFileURL,
                  url.host.map({ $0.isEmpty || $0 == "localhost" }) ?? true
            else { return nil }
            return resolvePath(url.path, pwd: nil, fileManager: fileManager).map { .path($0) }
        }
        return resolvePath(link, pwd: pwd, fileManager: fileManager).map { .path($0) }
    }

    /// `text` less a trailing `:line` or `:line:col`.
    static func withoutLineNumber(_ text: String) -> String {
        text.replacingOccurrences(of: #"(?::\d+){1,2}$"#, with: "", options: .regularExpression)
    }

    /// A path as a terminal prints it, made absolute: a trailing `:line` or
    /// `:line:col` comes off, `~/` is home, and a relative path is under
    /// `pwd`. Nil unless it exists. A bare name (no `/`) must be a file, so a
    /// click on a word that happens to name a folder stays the terminal's.
    static func resolvePath(_ text: String, pwd: String?, fileManager: FileManager = .default) -> String? {
        var path = withoutLineNumber(text)
        guard !path.isEmpty else { return nil }
        let bare = !path.contains("/")
        if path.hasPrefix("~/") {
            path = (path as NSString).expandingTildeInPath
        } else if !path.hasPrefix("/") {
            guard let pwd, pwd.hasPrefix("/") else { return nil }
            path = (pwd as NSString).appendingPathComponent(path)
        }
        path = URL(fileURLWithPath: path).standardizedFileURL.path
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory),
              !(bare && isDirectory.boolValue)
        else { return nil }
        return path
    }
}
