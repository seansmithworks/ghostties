import AppKit
import GhosttyKit

/// A left click held on a link in a thread terminal. Its press has not been
/// sent to the terminal, so neither the shell nor a full-screen app with
/// mouse reporting on (Claude Code) sees it. Release opens the link; a drag
/// hands the press back so a selection starts where it began.
struct PendingLinkClick {
    enum Destination: Equatable {
        /// `orEngine`: the engine gets the click if the browser won't serve
        /// the file.
        case browser(LinkRouting.Open, orEngine: Bool)
        /// The engine's own link click, though the program has the mouse.
        case engine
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
    /// else the word there, which opens only if it names a file. A word
    /// never goes to the engine.
    func linkClick(for event: NSEvent) -> PendingLinkClick? {
        guard event.clickCount == 1,
              let sessionId = ghosttiesSessionId,
              LinkRouting.placement(for: event.modifierFlags) != nil,
              let surface,
              canOpenLinks(sessionId)
        else { return nil }

        var found: String?
        var candidates: [String] = []
        var text = ghostty_text_s()
        if ghostty_surface_link_at_cursor(surface, &text) {
            found = String(cString: text.text)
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

        func pending(_ destination: PendingLinkClick.Destination) -> PendingLinkClick {
            PendingLinkClick(
                destination: destination, sessionId: sessionId, location: event.locationInWindow,
                mods: Ghostty.ghosttyMods(event.modifierFlags))
        }

        // Without mouse reporting the engine gets a click handed back anyway.
        let captured = ghostty_surface_mouse_captured(surface)
        guard let link = LinkRouting.deciding(candidates, pwd: pwd) else { return nil }
        let enginesLink = captured && link == found
        if let open = LinkRouting.route(
            link: link, modifiers: event.modifierFlags, sessionId: sessionId,
            browserAvailable: true, pwd: pwd) {
            return pending(.browser(open, orEngine: enginesLink && open.placement == .background))
        }
        if enginesLink,
           LinkRouting.isEnginesClick(link: link, modifiers: event.modifierFlags, pwd: pwd) {
            return pending(.engine)
        }
        return nil
    }

    /// Opens a released link click. False when the browser could not.
    func openLinkClick(_ click: PendingLinkClick) -> Bool {
        switch click.destination {
        case .browser(let open, let orEngine):
            if BrowserAgentControl.openClickedLink(open, sessionId: click.sessionId) { return true }
            return orEngine && clickEngineLink(click)
        case .engine:
            return clickEngineLink(click)
        }
    }

    /// Makes the engine's own Cmd-click while the program has the mouse, by
    /// adding Shift, which takes the mouse back. So what opens or is refused
    /// is the engine's decision, made now. False when the click is still the
    /// program's: it has claimed Shift-clicks, or text is selected, which
    /// Shift would stretch.
    private func clickEngineLink(_ click: PendingLinkClick) -> Bool {
        guard let surface, !ghostty_surface_has_selection(surface) else { return false }
        let point = convert(click.location, from: nil)
        let shifted = ghostty_input_mods_e(rawValue: click.mods.rawValue | GHOSTTY_MODS_SHIFT.rawValue)
        // Leaving first makes the engine look again at a cell it has checked.
        func move(_ mods: ghostty_input_mods_e) {
            ghostty_surface_mouse_pos(surface, -1, -1, mods)
            ghostty_surface_mouse_pos(surface, point.x, frame.height - point.y, mods)
        }

        move(shifted)
        defer { move(click.mods) }
        guard pointerStyle == .link else { return false }
        // The press clears an earlier drag, which would stop the release from
        // opening.
        ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT, shifted)
        ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, shifted)
        return true
    }
}
