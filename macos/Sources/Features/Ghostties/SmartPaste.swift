import AppKit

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

    private static let imageTypes: Set<String> = [
        "public.png",
        "public.tiff",
        "public.jpeg",
    ]

    /// Raw pasteboard type identifiers in, decision out. Ctrl+V only when an
    /// image is there and no text is.
    static func decision(forPasteboardTypes types: [String]) -> Decision {
        let present = Set(types)
        guard !present.isDisjoint(with: imageTypes),
              present.isDisjoint(with: textTypes) else { return .normalPaste }
        return .sendCtrlV
    }

    static func decision(for pasteboard: NSPasteboard) -> Decision {
        decision(forPasteboardTypes: (pasteboard.types ?? []).map(\.rawValue))
    }

    /// The whole gate: the surface carries a session stamp, that session has
    /// Claude running (however long idle), and the clipboard is image-only.
    @MainActor
    static func decision(sessionId: UUID?, store: ClaudeStateStore, pasteboardTypes: [String]) -> Decision {
        guard let sessionId, store.isClaudeAlive(for: sessionId) else { return .normalPaste }
        return decision(forPasteboardTypes: pasteboardTypes)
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
