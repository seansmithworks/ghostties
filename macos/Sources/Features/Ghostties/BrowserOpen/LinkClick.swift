import AppKit
import GhosttyKit

/// A left click held on a link in a thread terminal. Its press has not been
/// sent to the terminal, so neither the shell nor a full-screen app with
/// mouse reporting on (Claude Code) sees it. Release opens the link; a drag
/// hands the press back so a selection starts where it began.
struct PendingLinkClick {
    let open: LinkRouting.Open
    let sessionId: UUID
    /// Where the press was, in window coordinates.
    let location: NSPoint
    let mods: ghostty_input_mods_e

    /// Further than this from the press and it is a drag, not a click.
    static let dragSlop: CGFloat = 3

    func isDrag(to point: NSPoint) -> Bool {
        hypot(point.x - location.x, point.y - location.y) > Self.dragSlop
    }
}

extension Ghostty.SurfaceView {
    /// The link click a left press at the mouse starts, or nil when the press
    /// is the terminal's: not a thread, no browser for it, a modifier other
    /// than Command, or nothing openable under the pointer. The link is what
    /// the terminal's own link detection finds there (URLs, paths, OSC 8),
    /// else the word there, which opens only if it names a file.
    func linkClick(for event: NSEvent) -> PendingLinkClick? {
        guard event.clickCount == 1,
              let sessionId = ghosttiesSessionId,
              LinkRouting.placement(for: event.modifierFlags) != nil,
              let surface,
              BrowserAgentControl.canOpen(sessionId: sessionId)
        else { return nil }

        var candidates: [String] = []
        var text = ghostty_text_s()
        if ghostty_surface_link_at_cursor(surface, &text) {
            candidates.append(String(cString: text.text))
            ghostty_surface_free_text(surface, &text)
        }
        text = ghostty_text_s()
        if ghostty_surface_quicklook_word(surface, &text) {
            candidates.append(String(cString: text.text))
            ghostty_surface_free_text(surface, &text)
        }

        // Usually the same text twice; check the file once.
        if candidates.count == 2, candidates[0] == candidates[1] { candidates.removeLast() }

        for link in candidates {
            if let open = LinkRouting.route(
                link: link, modifiers: event.modifierFlags, sessionId: sessionId,
                browserAvailable: true, pwd: pwd) {
                return PendingLinkClick(
                    open: open, sessionId: sessionId, location: event.locationInWindow,
                    mods: Ghostty.ghosttyMods(event.modifierFlags))
            }
        }
        return nil
    }
}
