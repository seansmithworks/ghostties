import AppKit
import GhosttyKit

/// A left click held on a link in a thread terminal. Its press has not been
/// sent to the terminal, so neither the shell nor a full-screen app with
/// mouse reporting on (Claude Code) sees it. Release opens the link; a drag
/// hands the press back so a selection starts where it began.
struct PendingLinkClick {
    enum Destination: Equatable {
        case browser(LinkRouting.Open)
        /// The terminal's own open, given this text.
        case terminal(String)
    }

    let destination: Destination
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
    /// else the word there, which opens only if it names a file. Only the
    /// first of those may go to the terminal's own open.
    func linkClick(for event: NSEvent) -> PendingLinkClick? {
        guard event.clickCount == 1,
              let sessionId = ghosttiesSessionId,
              LinkRouting.placement(for: event.modifierFlags) != nil,
              let surface,
              canOpenLinks(sessionId)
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

        for (index, link) in candidates.enumerated() {
            var destination = LinkRouting.route(
                link: link, modifiers: event.modifierFlags, sessionId: sessionId,
                browserAvailable: true, pwd: pwd).map(PendingLinkClick.Destination.browser)
            if destination == nil, index == 0 {
                destination = LinkRouting.terminalOpen(
                    link: link, modifiers: event.modifierFlags, sessionId: sessionId,
                    browserAvailable: true, pwd: pwd).map(PendingLinkClick.Destination.terminal)
            }
            if let destination {
                return PendingLinkClick(
                    destination: destination, sessionId: sessionId, location: event.locationInWindow,
                    mods: Ghostty.ghosttyMods(event.modifierFlags))
            }
        }
        return nil
    }

    /// Opens a released link click. False when the browser could not.
    func openLinkClick(_ click: PendingLinkClick) -> Bool {
        switch click.destination {
        case .browser(let open):
            return BrowserAgentControl.openClickedLink(open, sessionId: click.sessionId)
        case .terminal(let text):
            return Ghostty.App.openUnknownURL(text)
        }
    }
}
