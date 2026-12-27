import AppKit

/// What a left click on a link in a Ghostties thread does, the way a browser
/// treats links: a plain click opens it in the thread's paired browser in
/// front, Cmd-click opens it in a background tab. Web links, folders that
/// exist, and files the browser can show (images, html, PDF, text) all go
/// there. Cmd-click on a file the browser can't show goes to the terminal's
/// own open. Anything else keeps the terminal's own click.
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
        if case .path(let path) = target, !LocalContentServer.canShow(path, pwd: pwd) { return nil }
        return Open(target: target, placement: placement)
    }

    /// What to hand the terminal's own open (`Ghostty.App.openUnknownURL`,
    /// which refuses what could run code) for a Cmd-click on a file that
    /// exists and the browser can't show. A full-screen app with mouse
    /// reporting on would otherwise get the click and the engine find no link.
    /// Not a `.fileloc`: that check lets it through, and it can point at an app.
    static func terminalOpen(
        link: String,
        modifiers: NSEvent.ModifierFlags,
        sessionId: UUID?,
        browserAvailable: Bool,
        pwd: String?,
        fileManager: FileManager = .default
    ) -> String? {
        guard sessionId != nil, browserAvailable,
              placement(for: modifiers) == .background,
              case .path(let path) = target(for: link, pwd: pwd, fileManager: fileManager),
              !LocalContentServer.canShow(path, pwd: pwd),
              URL(fileURLWithPath: path).resolvingSymlinksInPath().pathExtension.lowercased() != "fileloc"
        else { return nil }
        // A file URL goes as printed, so the safety check sees what was there.
        return link.lowercased().hasPrefix("file://") ? withoutLineNumber(link) : path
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

    /// An http(s) link `UntrustedURL` allows, a `file://` URL, or a path,
    /// resolved by `resolvePath`. Mail, ssh and other schemes are nil.
    static func target(for link: String, pwd: String?, fileManager: FileManager = .default) -> AgentBrowserTarget? {
        let lowered = link.lowercased()
        if lowered.hasPrefix("http://") || lowered.hasPrefix("https://") {
            guard case .allow = UntrustedURL(link).decision else { return nil }
            return .url(link)
        }
        if lowered.hasPrefix("file://") {
            guard let url = URL(string: link), url.isFileURL,
                  url.host.map({ $0.isEmpty || $0 == "localhost" }) ?? true
            else { return nil }
            return resolvePath(url.path, pwd: nil, fileManager: fileManager).map { .path($0) }
        }
        return resolvePath(link, pwd: pwd, fileManager: fileManager).map { .path($0) }
    }

    private static func withoutLineNumber(_ text: String) -> String {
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
