import AppKit
import GhosttyKit

/// A Command-click or Shift+Command-click held on a link in a thread terminal. Its press has not been
/// sent to the terminal, so neither the shell nor a full-screen app with
/// mouse reporting on (Claude Code) sees it. Release opens the link; a drag
/// hands the press back so a selection starts where it began.
struct PendingLinkClick {
    enum Destination: Equatable {
        /// `orEngine`: the engine gets the click if the browser won't serve
        /// the file.
        case browser(AgentBrowserTarget, orEngine: Bool)
        /// The engine's own link click, though the program has the mouse.
        case engine
        /// The default browser, through the app's untrusted-URL policy.
        case defaultBrowser(String)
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
        if let found, LinkRouting.isDefaultBrowserClick(link: found, modifiers: modifiers, captured: captured) {
            return .defaultBrowser(found)
        }
        for link in candidates {
            // Without mouse reporting the engine gets a click handed back anyway.
            let enginesLink = captured && link == found
            if let target = LinkRouting.route(
                link: link, modifiers: modifiers, sessionId: sessionId,
                browserAvailable: true, pwd: pwd) {
                return .browser(target, orEngine: enginesLink)
            }
            if enginesLink,
               LinkRouting.isEnginesClick(link: link, modifiers: modifiers, pwd: pwd) {
                return .engine
            }
        }
        return nil
    }

    /// Where a click that opens something goes, for the pointer: `destination`
    /// less what the browser then refuses (`plan(for:)`), which goes on to the
    /// engine or opens nothing. A cloud-only file counts as nothing, since
    /// looking inside it would download it.
    var openingDestination: PendingLinkClick.Destination? {
        guard !candidates.contains(where: isCloudOnly), let destination else { return nil }
        guard case .browser(let target, let orEngine) = destination, case .path(let path) = target,
              case .failure = LocalContentServer.plan(for: path)
        else { return destination }
        return orEngine ? .engine : nil
    }

    private func isCloudOnly(_ link: String) -> Bool {
        guard case .path(let path) = LinkRouting.target(for: link, pwd: pwd) else { return false }
        var info = stat()
        return stat(path, &info) == 0 && info.st_flags & UInt32(SF_DATALESS) != 0
    }
}

extension Ghostty.SurfaceView {
    /// The link click a left press at the mouse starts, or nil when the press
    /// is the terminal's: not Command (alone or with Shift), not a thread, no
    /// browser for it, or nothing openable under the pointer. The link is what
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
              LinkRouting.isLinkClick(modifiers.subtracting(.shift)),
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
        case .browser(let target, let orEngine):
            if BrowserAgentControl.openClickedLink(target, sessionId: click.sessionId) { return true }
            return orEngine && clickEngineLink(click)
        case .engine:
            return clickEngineLink(click)
        case .defaultBrowser(let link):
            return Ghostty.App.openUntrustedURL(link)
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
        case .browser, .defaultBrowser: return true
        case .engine:
            guard let mouseLocationInSurface else { return false }
            return withEnginesLink(
                at: convert(mouseLocationInSurface, to: nil), mods: Ghostty.ghosttyMods(modifiers)) { _, _ in }
        }
    }

    /// Runs `body` with the mouse taken back by Shift, if the engine then sees
    /// a link at `location`. `pointerStyle` is the engine's word for that;
    /// `overOpenableLink` is ours and proves nothing here. The program is told
    /// of none of the asking.
    private func withEnginesLink(
        at location: NSPoint, mods: ghostty_input_mods_e,
        _ body: (ghostty_surface_t, ghostty_input_mods_e) -> Void
    ) -> Bool {
        guard let surface, !ghostty_surface_has_selection(surface) else { return false }
        let point = convert(location, from: nil)
        let shifted = ghostty_input_mods_e(rawValue: mods.rawValue | GHOSTTY_MODS_SHIFT.rawValue)
        var found = false
        quietly(surface, mods) {
            // Leaving first makes the engine look again at a cell it has checked.
            func move(_ mods: ghostty_input_mods_e) {
                ghostty_surface_mouse_pos(surface, -1, -1, mods)
                ghostty_surface_mouse_pos(surface, point.x, frame.height - point.y, mods)
            }

            move(shifted)
            found = pointerStyle == .link
            if found { body(surface, shifted) }
            move(mods)
        }
        return found
    }

    /// Moves the engine's mouse to `location` without telling the program.
    /// False, and not moved, with text selected, which that could clear.
    func placeEnginesMouse(at location: NSPoint, mods: ghostty_input_mods_e) -> Bool {
        guard let surface, !ghostty_surface_has_selection(surface) else { return false }
        quietly(surface, mods) {
            ghostty_surface_mouse_pos(surface, location.x, frame.height - location.y, mods)
        }
        return true
    }

    /// Moves in `body` are not reported to the program. The engine reports a
    /// move as the held button's, and has no code to send for button eleven
    /// (`buttonCode` in src/input/mouse_encode.zig, which we changed for this).
    /// Not with text selected: under mouse reporting any button clears it.
    private func quietly(_ surface: ghostty_surface_t, _ mods: ghostty_input_mods_e, _ body: () -> Void) {
        ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_ELEVEN, mods)
        body()
        ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_ELEVEN, mods)
    }
}
