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

/// The text under the mouse and everything else that decides what a click
/// there does.
struct LinkQuery: Equatable {
    /// What the engine's link detection found, then the word there.
    let candidates: [String]
    let found: String?
    let captured: Bool
    let hasSelection: Bool
    let modifiers: NSEvent.ModifierFlags
    let sessionId: UUID
    let pwd: String?

    /// Where the click goes, or nil when it is the terminal's. Looks at files.
    var destination: PendingLinkClick.Destination? {
        for link in candidates {
            // Without mouse reporting the engine gets a click handed back anyway.
            let enginesLink = captured && link == found
            if let open = LinkRouting.route(
                link: link, modifiers: modifiers, sessionId: sessionId,
                browserAvailable: true, pwd: pwd) {
                return .browser(open, orEngine: enginesLink && open.placement == .background)
            }
            if enginesLink,
               LinkRouting.isEnginesClick(link: link, modifiers: modifiers, pwd: pwd) {
                return .engine
            }
        }
        return nil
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
              let query = linkQuery(event.modifierFlags),
              let destination = query.destination
        else { return nil }
        return PendingLinkClick(
            destination: destination, sessionId: query.sessionId, location: event.locationInWindow,
            mods: Ghostty.ghosttyMods(event.modifierFlags))
    }

    /// What a click at the mouse is about, without looking at files. Nil when
    /// no link there could open.
    func linkQuery(_ modifiers: NSEvent.ModifierFlags) -> LinkQuery? {
        guard let sessionId = ghosttiesSessionId,
              LinkRouting.placement(for: modifiers) != nil,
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

        return LinkQuery(
            candidates: candidates, found: found,
            captured: ghostty_surface_mouse_captured(surface),
            hasSelection: ghostty_surface_has_selection(surface),
            modifiers: modifiers.intersection([.shift, .control, .option, .command]),
            sessionId: sessionId, pwd: pwd)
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
        withEnginesLink(at: click.location, mods: click.mods) { surface, shifted in
            // The press clears an earlier drag, which would stop the release
            // from opening.
            ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT, shifted)
            ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, shifted)
        }
    }

    /// Whether a click at the mouse, now, would open `destination`.
    func wouldOpen(_ destination: PendingLinkClick.Destination?, _ modifiers: NSEvent.ModifierFlags) -> Bool {
        switch destination {
        case nil: return false
        case .browser: return true
        case .engine:
            guard let mouseLocationInSurface else { return false }
            return withEnginesLink(
                at: convert(mouseLocationInSurface, to: nil), mods: Ghostty.ghosttyMods(modifiers)) { _, _ in }
        }
    }

    /// Runs `body` with the mouse taken back by Shift, if the engine then sees
    /// a link at `location`. `pointerStyle` is the engine's word for that;
    /// `overOpenableLink` is ours and proves nothing here.
    private func withEnginesLink(
        at location: NSPoint, mods: ghostty_input_mods_e,
        _ body: (ghostty_surface_t, ghostty_input_mods_e) -> Void
    ) -> Bool {
        guard let surface, !ghostty_surface_has_selection(surface) else { return false }
        let point = convert(location, from: nil)
        let shifted = ghostty_input_mods_e(rawValue: mods.rawValue | GHOSTTY_MODS_SHIFT.rawValue)
        // Leaving first makes the engine look again at a cell it has checked.
        func move(_ mods: ghostty_input_mods_e) {
            ghostty_surface_mouse_pos(surface, -1, -1, mods)
            ghostty_surface_mouse_pos(surface, point.x, frame.height - point.y, mods)
        }

        move(shifted)
        defer { move(mods) }
        guard pointerStyle == .link else { return false }
        body(surface, shifted)
        return true
    }
}
