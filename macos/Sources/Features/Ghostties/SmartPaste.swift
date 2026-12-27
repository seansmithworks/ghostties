import AppKit
import Darwin
import UniformTypeIdentifiers

/// Cmd+V with an image and no text on the clipboard. The terminal can only
/// paste text, so the paste would do nothing; Claude Code reads an image off
/// the clipboard when it receives Ctrl+V instead.
enum SmartPaste {
    enum Decision: Equatable {
        case normalPaste
        case sendCtrlV
    }

    /// Pasteboard types that carry text. Any one of them keeps Cmd+V a normal
    /// paste, because the terminal can serve it (a copied file is pasted as its
    /// path).
    private static let textTypes: Set<String> = [
        "public.utf8-plain-text",
        "public.plain-text",
        "public.file-url",
    ]

    /// Any pasteboard type that is an image (png, tiff, heic, the legacy
    /// "Apple PNG pasteboard type" / "NeXT TIFF" aliases, ...), not a fixed list.
    private static func isImage(_ type: String) -> Bool {
        legacyImageTypes.contains(type) || (UTType(type)?.conforms(to: .image) ?? false)
    }

    /// The pre-UTI names AppKit lists beside png/tiff; they are not UTIs.
    private static let legacyImageTypes: Set<String> = [
        "Apple PNG pasteboard type",
        "NeXT TIFF v4.0 pasteboard type",
    ]

    /// Raw pasteboard type identifiers in, decision out. Ctrl+V only when an
    /// image is there and no text is.
    static func decision(forPasteboardTypes types: [String]) -> Decision {
        let present = Set(types)
        guard present.contains(where: isImage),
              present.isDisjoint(with: textTypes) else { return .normalPaste }
        return .sendCtrlV
    }

    /// The whole gate: the clipboard is image-only, and Claude is running in
    /// this surface. Claude counts as running when the session's hook state
    /// says so (however long idle) OR the PTY's foreground process is Claude.
    /// The process check is what is true for a resumed or restored thread
    /// before its first hook event, and for split panes (no session stamp).
    /// When neither says Claude, the paste stays normal: an image-only normal
    /// paste does nothing, but Ctrl+V in a shell is quoted-insert and in vim
    /// is visual-block, so guessing would trade a no-op for a stuck prompt.
    @MainActor
    static func decision(
        sessionId: UUID?,
        store: ClaudeStateStore,
        foregroundIsClaude: @autoclosure () -> Bool,
        pasteboardTypes: [String]
    ) -> Decision {
        guard decision(forPasteboardTypes: pasteboardTypes) == .sendCtrlV else { return .normalPaste }
        if let sessionId, store.isClaudeAlive(for: sessionId) { return .sendCtrlV }
        return foregroundIsClaude() ? .sendCtrlV : .normalPaste
    }

    /// Whether `pid` is a Claude Code process. The native install runs from
    /// `.../claude/versions/<n>` (its comm is the version number, so the name
    /// alone is useless); the npm install is `node .../claude-code/cli.js`.
    static func isClaudeProcess(pid: Int) -> Bool {
        var pathBuf = [CChar](repeating: 0, count: 4096)
        let n = proc_pidpath(Int32(pid), &pathBuf, UInt32(pathBuf.count))
        let path = n > 0 ? String(cString: pathBuf) : ""
        return isClaudeProcess(executablePath: path, arguments: arguments(of: pid))
    }

    static func isClaudeProcess(executablePath: String, arguments: [String]) -> Bool {
        let parts = executablePath.split(separator: "/").map(String.init)
        guard let name = parts.last else { return false }
        // Native: the binary is `claude`, or `.../claude/versions/<version>`.
        if name == "claude" { return true }
        if parts.count >= 3, parts[parts.count - 2] == "versions", parts[parts.count - 3] == "claude" { return true }
        // npm: `node <bin>/claude` (the env-node shim) or `node .../claude-code/cli.js`.
        guard name == "node", arguments.count > 1 else { return false }
        return arguments[1].hasSuffix("claude-code/cli.js") || arguments[1].split(separator: "/").last == "claude"
    }

    /// argv of a process (KERN_PROCARGS2). Empty when unreadable.
    private static func arguments(of pid: Int) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, Int32(pid)]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return [] }
        let argc = Int(buf[0]) | Int(buf[1]) << 8 | Int(buf[2]) << 16 | Int(buf[3]) << 24
        // Layout: argc, exec path, NULs, then argv[0...argc-1], NUL-separated.
        var i = 4
        while i < size, buf[i] != 0 { i += 1 }
        while i < size, buf[i] == 0 { i += 1 }
        var args: [String] = []
        while i < size, args.count < argc {
            var j = i
            while j < size, buf[j] != 0 { j += 1 }
            args.append(String(decoding: buf[i..<j], as: UTF8.self))
            i = j + 1
        }
        return args
    }

    /// A real Ctrl+V key press and release, the same delivery Approve/Deny use
    /// (`Surface.sendKeyEvent`), never `sendText`, which is a paste.
    @MainActor
    static func sendCtrlV(to sink: some ApprovalKeySink) {
        sink.sendKeyEvent(ctrlV(action: .press))
        sink.sendKeyEvent(ctrlV(action: .release))
    }

    static func ctrlV(action: Ghostty.Input.Action) -> Ghostty.Input.KeyEvent {
        Ghostty.Input.KeyEvent(key: .v, action: action, mods: .ctrl, unshiftedCodepoint: 0x76)
    }
}

extension Ghostty.SurfaceView {
    /// The user is pasting and the terminal can take nothing from `pasteboard`.
    /// True when it holds an image and Claude Code, running here (hook state or
    /// foreground process), is sent a real Ctrl+V to read it with.
    func smartPaste(from pasteboard: NSPasteboard) -> Bool {
        guard pasteboard == .general, let model = surfaceModel,
              SmartPaste.decision(
                  sessionId: ghosttiesSessionId,
                  store: .shared,
                  foregroundIsClaude: model.foregroundPID.map(SmartPaste.isClaudeProcess(pid:)) ?? false,
                  pasteboardTypes: (pasteboard.types ?? []).map(\.rawValue)
              ) == .sendCtrlV,
              // Bound, it would never reach Claude Code, and bound to paste it
              // would be back here for good.
              model.keyIsBinding(SmartPaste.ctrlV(action: .press)) == nil else { return false }
        // The engine is in the middle of the key or click that pasted.
        DispatchQueue.main.async { SmartPaste.sendCtrlV(to: model) }
        return true
    }
}
