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
    /// than Command, or nothing openable under the pointer.
    func linkClick(for event: NSEvent) -> PendingLinkClick? {
        let modifiers = event.modifierFlags
        guard event.clickCount == 1,
              let sessionId = ghosttiesSessionId,
              LinkRouting.placement(for: modifiers) != nil,
              BrowserAgentControl.canOpen(sessionId: sessionId),
              let query = linkPreviewQuery(commandHeld: modifiers.contains(.command)),
              let found = LinkRouting.find(query),
              let open = LinkRouting.route(
                link: found.link, modifiers: modifiers, sessionId: sessionId, browserAvailable: true, pwd: query.pwd)
        else { return nil }
        return PendingLinkClick(
            open: open, sessionId: sessionId, location: event.locationInWindow, mods: Ghostty.ghosttyMods(modifiers))
    }

    /// Text the engine reports for the pointer position it last saw.
    func terminalText(
        _ read: (ghostty_surface_t, UnsafeMutablePointer<ghostty_text_s>) -> Bool
    ) -> String? {
        readTerminal(read)?.text
    }

    /// The paths the text under the pointer may be a piece of, when the
    /// program in the terminal wrapped them itself.
    func wrappedPaths() -> [WrappedPath] {
        guard let surface, let word = readTerminal(ghostty_surface_quicklook_word) else { return [] }
        let columns = Int(ghostty_surface_size(surface).columns)
        let (row, column) = word.start.quotientAndRemainder(dividingBy: max(columns, 1))
        // A wide character takes two columns, so count what comes before.
        guard let before = terminalRow(row, through: column) else { return [] }
        return WrappedPath.candidates(row: row, column: before.count - 1, columns: columns) {
            self.terminalRow($0, through: columns - 1)
        }
    }

    /// The text of a row on screen, up to and including `column`.
    private func terminalRow(_ row: Int, through column: Int) -> String? {
        guard let surface, row >= 0, row < Int(ghostty_surface_size(surface).rows) else { return nil }
        func point(_ x: Int) -> ghostty_point_s {
            ghostty_point_s(
                tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_EXACT, x: UInt32(x), y: UInt32(row))
        }
        let line = ghostty_selection_s(top_left: point(0), bottom_right: point(column), rectangle: false)
        return readTerminal { ghostty_surface_read_text($0, line, $1) }?.text
    }

    /// Text the engine hands over, and the cell on screen it starts at.
    private func readTerminal(
        _ read: (ghostty_surface_t, UnsafeMutablePointer<ghostty_text_s>) -> Bool
    ) -> (text: String, start: Int)? {
        guard let surface else { return nil }
        var text = ghostty_text_s()
        guard read(surface, &text) else { return nil }
        defer { ghostty_surface_free_text(surface, &text) }
        return (String(cString: text.text), Int(text.offset_start))
    }
}
