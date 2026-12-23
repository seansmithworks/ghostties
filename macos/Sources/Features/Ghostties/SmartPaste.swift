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

    /// The Claude running in the foreground of a terminal whose foreground
    /// process group is `group` (`Ghostty.Surface.foregroundPID`), if one is.
    /// The group's leader is not always Claude: a thread Ghostties launched
    /// is led by `login`, with Claude further down in the same group. A shell
    /// left behind by a Claude that ended makes a group of its own.
    static func claudeInForeground(ofGroup group: Int) -> Int? {
        if isClaudeProcess(pid: group) { return group }
        var pids = [pid_t](repeating: 0, count: 256)
        let count = proc_listpgrppids(pid_t(group), &pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        return pids.prefix(max(0, min(Int(count), pids.count))).map(Int.init).first { $0 > 0 && isClaudeProcess(pid: $0) }
    }

    /// Whether `pid`'s terminal gives it each key as it is pressed, as an
    /// agent with a prompt has it do. One that only prints (`claude -p`,
    /// `claude update`) leaves whole lines waiting there, and the shell runs
    /// them once it is done.
    static func readsKeys(pid: Int) -> Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard proc_pidinfo(pid_t(pid), PROC_PIDTBSDINFO, 0, &info, size) == size,
              let name = devname(dev_t(bitPattern: info.e_tdev), S_IFCHR) else { return false }
        let terminal = open("/dev/" + String(cString: name), O_RDONLY | O_NOCTTY | O_NONBLOCK)
        guard terminal >= 0 else { return false }
        defer { close(terminal) }
        var modes = termios()
        return tcgetattr(terminal, &modes) == 0 && modes.c_lflag & tcflag_t(ICANON) == 0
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
