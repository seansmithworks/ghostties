import AppKit

/// What a left click on a link in a Ghostties thread does. A plain click is
/// the terminal's. Cmd-click opens it in the thread's paired browser and goes
/// there: web links, folders that exist, and files the browser can show
/// (images, html, PDF, text). Shift+Cmd-click opens a web link in the default
/// browser. Cmd-click on a file the browser can't show is
/// the engine's to open, as in a plain shell. Anything else keeps the
/// terminal's own click.
enum LinkRouting {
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
    ) -> AgentBrowserTarget? {
        guard sessionId != nil, browserAvailable,
              isLinkClick(modifiers),
              let target = target(for: link, pwd: pwd, fileManager: fileManager)
        else { return nil }
        if case .path(let path) = target, !LocalContentServer.canShow(path, pwd: pwd) { return nil }
        return target
    }

    /// A Cmd-click on a file or folder that exists and the browser won't
    /// show: the engine opens or refuses it, as it would in a plain shell.
    static func isEnginesClick(
        link: String,
        modifiers: NSEvent.ModifierFlags,
        pwd: String?,
        fileManager: FileManager = .default
    ) -> Bool {
        guard isLinkClick(modifiers),
              case .path(let path) = target(for: link, pwd: pwd, fileManager: fileManager)
        else { return false }
        return !LocalContentServer.canShow(path, pwd: pwd)
    }

    /// Command alone. A plain click, and Shift, Option and Control (extend
    /// selection, rectangle select, context menu), are the terminal's.
    static func isLinkClick(_ modifiers: NSEvent.ModifierFlags) -> Bool {
        modifiers.intersection([.shift, .control, .option, .command]) == .command
    }

    /// Shift+Command on a web link, which is for the default browser. With
    /// mouse reporting on the engine does this itself, since Shift takes the
    /// mouse back; in a plain shell it matches no link with Shift held, so the
    /// app opens it. A program that claims Shift-clicks has reporting on, and
    /// keeps them.
    static func isDefaultBrowserClick(
        link: String, modifiers: NSEvent.ModifierFlags, captured: Bool
    ) -> Bool {
        let lowered = link.lowercased()
        return !captured
            && modifiers.intersection([.shift, .control, .option, .command]) == [.shift, .command]
            && (lowered.hasPrefix("http://") || lowered.hasPrefix("https://"))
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

    /// A path as a terminal prints it, made absolute: a trailing `:line` or
    /// `:line:col` comes off, `~/` is home, and a relative path is under
    /// `pwd`. Nil unless it exists. A bare name (no `/`) must be a file, so a
    /// click on a word that happens to name a folder stays the terminal's.
    static func resolvePath(_ text: String, pwd: String?, fileManager: FileManager = .default) -> String? {
        var path = text.replacingOccurrences(of: #"(?::\d+){1,2}$"#, with: "", options: .regularExpression)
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
