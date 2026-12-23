import GhosttyKit
import SwiftUI

/// What the terminal reports under the pointer. Reading it takes no
/// filesystem access, so it is safe on the main thread.
struct LinkPreviewQuery: Equatable {
    /// The engine's link: an OSC 8 target or matched text.
    var link: String?
    /// The word there, where a click would open one that names a file.
    var word: String?
    var pwd: String?
    var commandHeld: Bool
    /// Paths the text there may be a piece of.
    var wrapped: [WrappedPath] = []
}

/// A query checked against the filesystem.
struct LinkPreviewResolution {
    let hit: LinkHoverPreviewModel.Hit
    /// Nil for a web link, which is fetched once the card is up.
    let content: LinkPreviewContent?

    /// Blocks on the filesystem: run it through `LinkPreviewCheckQueue`.
    static func resolve(_ query: LinkPreviewQuery) -> LinkPreviewResolution? {
        guard let found = LinkRouting.find(query),
              let target = LinkPreviewTarget.resolve(found.link, pwd: query.pwd, allowWeb: query.commandHeld)
        else { return nil }
        if found.isWord {
            guard case .image = target else { return nil }
        }
        var content: LinkPreviewContent?
        if target.url.isFileURL {
            content = LinkPreviewLoader.local(target)
            if content == nil { return nil }
        }
        return .init(hit: .init(link: found.link, target: target), content: content)
    }
}

/// Runs filesystem checks off the main thread, one at a time across all
/// surfaces. While one is running only the newest request waits, so a stalled
/// volume holds one thread and nothing piles up behind it.
@MainActor
final class LinkPreviewCheckQueue {
    static let shared = LinkPreviewCheckQueue()

    private let queue = DispatchQueue(label: "com.seansmithdesign.ghostties.link-preview", qos: .userInitiated)
    private var busy = false
    private var waiting: (start: () -> Void, drop: () -> Void)?

    /// Nil when `work` returns nil, or when a newer request replaced this one
    /// before it started.
    func run<T>(_ work: @escaping () -> T?) async -> T? {
        await withCheckedContinuation { continuation in
            let start = {
                self.busy = true
                self.queue.async {
                    let value = work()
                    DispatchQueue.main.async {
                        self.busy = false
                        continuation.resume(returning: value)
                        let next = self.waiting
                        self.waiting = nil
                        next?.start()
                    }
                }
            }
            guard busy else { return start() }
            waiting?.drop()
            waiting = (start, { continuation.resume(returning: nil) })
        }
    }
}

/// Watches the pointer over one surface and decides what card, if any, is up.
///
/// The engine lookup is a regex over the line under the pointer, so it never
/// runs per mouse-move event: with no card up, once the pointer has rested in
/// one cell for `dwell`; with a card up, once per cell crossed and twice a
/// second to catch the content changing under a still pointer. The filesystem
/// is only read when a card is about to open, never on the main thread.
///
/// Off the link the card stays for `grace`, so the pointer can reach it, and
/// it stays while the pointer is in it.
@MainActor
final class LinkHoverPreviewModel: ObservableObject {
    /// A previewable link under the pointer.
    struct Hit: Equatable {
        let link: String
        let target: LinkPreviewTarget

        enum Destination: Equatable {
            case browser(LinkRouting.Open, sessionId: UUID)
            /// The terminal's own open, given `terminalText`.
            case terminal
        }

        /// The link as printed, so the safety check sees what a click shows
        /// it, but naming the real file: `file.png:12` opens `file.png`.
        var terminalText: String {
            let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
            guard target.url.isFileURL else { return text }
            return text.lowercased().hasPrefix("file://") ? LinkRouting.withoutLineNumber(text) : target.url.path
        }

        /// What the card's Open button does: what clicking the link does. In
        /// a thread with a browser that is a tab in it, behind with Command
        /// held. Anywhere else it is the terminal's own open.
        func destination(
            modifiers: NSEvent.ModifierFlags, sessionId: UUID?, canOpen: (UUID) -> Bool
        ) -> Destination {
            guard let sessionId, canOpen(sessionId) else { return .terminal }
            return .browser(
                LinkRouting.Open(
                    target: target.url.isFileURL ? .path(target.url.path) : .url(terminalText),
                    placement: LinkRouting.placement(for: modifiers) ?? .foreground),
                sessionId: sessionId)
        }
    }

    struct Presentation: Equatable {
        /// New each time a card opens, so one reopened while it is still
        /// fading out is a new view and not the old one coming back.
        let id = UUID()
        let hit: Hit
        /// What the terminal reported when the card opened.
        let query: LinkPreviewQuery
        /// The pointer when the card opened, in the surface's AppKit
        /// coordinates (origin bottom left). The card stays put after that.
        let anchor: CGPoint
        var content: LinkPreviewContent

        /// Whether the pointer is still on what this card shows.
        func stillShows(_ now: LinkPreviewQuery?) -> Bool {
            guard let now, now.pwd == query.pwd else { return false }
            func isPiece(_ query: LinkPreviewQuery) -> Bool { query.wrapped.contains { $0.text == hit.link } }
            if isPiece(query) { return isPiece(now) }
            guard now.link == query.link, hit.link == query.link || now.word == query.word else { return false }
            return hit.target.url.isFileURL || now.commandHeld
        }
    }

    /// Finder's keys for a selected file.
    enum Shortcut {
        case expand, open

        init?(_ event: NSEvent) {
            guard event.modifierFlags.intersection([.command, .shift, .control, .option]) == .command else { return nil }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "y": self = .expand
            case "o": self = .open
            default: return nil
            }
        }

        var keys: String { self == .expand ? "\u{2318}Y" : "\u{2318}O" }
    }

    /// What has to change for the pointer to be somewhere new.
    private struct Spot: Equatable {
        let column: Int
        let row: Int
        var commandHeld: Bool
    }

    @Published private(set) var presentation: Presentation?

    /// Where the card is, in window coordinates. The mounted card sets it.
    var cardFrame: () -> CGRect? = { nil }

    private let dwell: TimeInterval
    private let graceDelay: TimeInterval
    private let loader: LinkPreviewLoader
    private let checks: LinkPreviewCheckQueue
    private let resolve: (LinkPreviewQuery) -> LinkPreviewResolution?
    private let sleep: (TimeInterval) async -> Void
    /// The cell the pointer is in; nil when it isn't on the terminal.
    private var spot: Spot?
    private var point = CGPoint.zero
    private var lookup: ((_ commandHeld: Bool) -> LinkPreviewQuery?)?
    private var pending: Task<Void, Never>?
    private var watch: Task<Void, Never>?
    /// Running while the pointer is off both the link and the card.
    private var grace: Task<Void, Never>?
    /// The key of a shortcut the card took, until it is let go.
    private var shortcutKey: UInt16?

    init(
        dwell: TimeInterval = LinkHoverPreviewLayout.dwell,
        grace: TimeInterval = LinkHoverPreviewLayout.grace,
        loader: LinkPreviewLoader? = nil,
        checks: LinkPreviewCheckQueue? = nil,
        resolve: @escaping (LinkPreviewQuery) -> LinkPreviewResolution? = LinkPreviewResolution.resolve,
        sleep: @escaping (TimeInterval) async -> Void = {
            try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000))
        }
    ) {
        self.dwell = dwell
        self.graceDelay = grace
        self.loader = loader ?? .shared
        self.checks = checks ?? .shared
        self.resolve = resolve
        self.sleep = sleep
    }

    // MARK: Pointer

    func pointerMoved(
        to point: CGPoint,
        cellSize: CGSize,
        commandHeld: Bool,
        lookup: @escaping (_ commandHeld: Bool) -> LinkPreviewQuery?
    ) {
        self.point = point
        self.lookup = lookup
        let width = cellSize.width > 0 ? cellSize.width : LinkHoverPreviewLayout.fallbackLineHeight / 2
        let height = cellSize.height > 0 ? cellSize.height : LinkHoverPreviewLayout.fallbackLineHeight
        move(to: Spot(column: Int(point.x / width), row: Int(point.y / height), commandHeld: commandHeld))
    }

    /// Command pressed or released with the pointer still.
    func commandChanged(_ held: Bool) {
        guard var next = spot else { return }
        next.commandHeld = held
        move(to: next)
    }

    /// True when the pointer is in the card: the event is the card's, and the
    /// terminal must not see it.
    func pointerEntersCard(at windowPoint: CGPoint) -> Bool {
        guard covers(windowPoint) else { return false }
        forgetSpot()
        cancelGrace()
        return true
    }

    /// The pointer left the terminal.
    func pointerLeft() {
        forgetSpot()
        startGrace()
    }

    /// Scroll, key press, click outside, the window resigning: the card goes
    /// at once, and nothing is looked up until the pointer moves again.
    func dismiss() {
        forgetSpot()
        close()
    }

    // MARK: Clicks and keys

    /// Sees every press and key in the window before it is dispatched. One
    /// outside the card closes it and goes on to the terminal, but for the
    /// card's own shortcuts: true when `event` was part of one.
    func consumes(_ event: NSEvent, perform: (Shortcut) -> Void) -> Bool {
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            if !covers(event.locationInWindow) { dismiss() }
            return false
        case .keyDown:
            if event.isARepeat, event.keyCode == shortcutKey { return true }
            shortcutKey = nil
            if let shown = presentation, let shortcut = Shortcut(event),
               shortcut == .open || LinkQuickLook.canShow(shown) {
                shortcutKey = event.keyCode
                perform(shortcut)
                return true
            }
            dismiss()
            return false
        case .keyUp:
            guard event.keyCode == shortcutKey else { return false }
            shortcutKey = nil
            return true
        default:
            return false
        }
    }

    // MARK: Private

    private func covers(_ windowPoint: CGPoint) -> Bool {
        presentation != nil && cardFrame()?.contains(windowPoint) == true
    }

    private func forgetSpot() {
        spot = nil
        lookup = nil
        pending?.cancel()
    }

    private func move(to next: Spot) {
        guard next != spot else { return }
        spot = next
        pending?.cancel()
        if let shown = presentation {
            if shown.stillShows(lookup?(next.commandHeld)) {
                cancelGrace()
                return
            }
            startGrace()
        }
        pending = Task { [weak self, sleep, dwell] in
            await sleep(dwell)
            await self?.settle()
        }
    }

    /// The pointer has rested: ask the terminal, check the answer off the
    /// main thread, and open only if nothing moved on meanwhile.
    private func settle() async {
        // A card the pointer left gets its whole grace before the next opens.
        await grace?.value
        guard !Task.isCancelled, let held = spot?.commandHeld, let query = lookup?(held) else { return }
        let resolve = self.resolve
        guard let found = await checks.run({ resolve(query) }),
              !Task.isCancelled,
              let now = spot?.commandHeld, lookup?(now) == query
        else { return }

        let hit = found.hit
        let cached = loader.cached(hit.target.url)
        let first = found.content ?? cached ?? LinkPreviewLoader.placeholder(hit.target.url)
        cardFrame = { nil }
        withAnimation(LinkHoverPreviewLayout.openAnimation) {
            presentation = Presentation(hit: hit, query: query, anchor: point, content: first)
        }
        let id = presentation?.id
        watchContent()
        guard found.content == nil, cached == nil else { return }
        // Its own task: the pointer moving into the card cancels this one.
        Task {
            let loaded = await loader.load(hit.target)
            guard presentation?.id == id else { return }
            presentation?.content = loaded
        }
    }

    /// Runs while the card is up; only looks while the pointer is on the link.
    private func watchContent() {
        watch?.cancel()
        watch = Task { [weak self, sleep] in
            while true {
                await sleep(0.5)
                guard !Task.isCancelled, let self, let shown = self.presentation else { return }
                guard let held = self.spot?.commandHeld, self.grace == nil else { continue }
                if !shown.stillShows(self.lookup?(held)) { self.startGrace() }
            }
        }
    }

    private func startGrace() {
        guard grace == nil, presentation != nil else { return }
        grace = Task { [weak self, sleep, graceDelay] in
            await sleep(graceDelay)
            guard !Task.isCancelled else { return }
            self?.close()
        }
    }

    private func cancelGrace() {
        grace?.cancel()
        grace = nil
    }

    private func close() {
        watch?.cancel()
        cancelGrace()
        guard presentation != nil else { return }
        withAnimation(LinkHoverPreviewLayout.closeAnimation) { presentation = nil }
    }
}

extension Ghostty.SurfaceView {
    /// What the hover card needs to see before the app dispatches it.
    static let linkPreviewEvents: NSEvent.EventTypeMask = [
        .flagsChanged, .keyDown, .keyUp, .leftMouseDown, .rightMouseDown, .otherMouseDown,
    ]

    /// True when the hover card, or the Quick Look panel it opened, used up
    /// `event` and nothing else may see it.
    func linkPreviewConsumes(_ event: NSEvent) -> Bool {
        if let linkQuickLook, linkQuickLook.consumes(event) { return true }
        // Command released over an unfocused split never reaches its
        // `flagsChanged`.
        if event.type == .flagsChanged {
            linkPreview.commandChanged(event.modifierFlags.contains(.command))
            return false
        }
        guard let window, event.window === window else { return false }
        return linkPreview.consumes(event) { shortcut in
            switch shortcut {
            case .expand: expandLinkPreview()
            case .open: openLinkPreview()
            }
        }
    }

    /// What the engine finds at the pointer position it last saw: its link,
    /// the bare word where a click would open one, and the paths wrapped by
    /// the program it could be a piece of. A click and the card both ask this.
    func linkPreviewQuery(commandHeld: Bool) -> LinkPreviewQuery? {
        let link = terminalText(ghostty_surface_link_at_cursor)
        let opensWords = ghosttiesSessionId.map(BrowserAgentControl.canOpen) ?? false
        let word = opensWords ? terminalText(ghostty_surface_quicklook_word) : nil
        let wrapped = wrappedPaths()
        guard link != nil || word != nil || !wrapped.isEmpty else { return nil }
        return LinkPreviewQuery(link: link, word: word, pwd: pwd, commandHeld: commandHeld, wrapped: wrapped)
    }

    /// The pointer is at `point` (this view's coordinates) with no button down.
    func linkPreviewPointerMoved(to point: CGPoint, modifiers: NSEvent.ModifierFlags) {
        linkPreview.pointerMoved(
            to: point, cellSize: cellSize, commandHeld: modifiers.contains(.command)
        ) { [weak self] commandHeld in
            self?.linkPreviewQuery(commandHeld: commandHeld)
        }
    }

    /// Command-O: what the card's Open button does without a key held.
    private func openLinkPreview() {
        guard let hit = linkPreview.presentation?.hit else { return }
        linkPreview.dismiss()
        openLinkPreview(hit, modifiers: [])
    }

    /// The card's Open button.
    func openLinkPreview(_ hit: LinkHoverPreviewModel.Hit) {
        openLinkPreview(hit, modifiers: NSApp.currentEvent?.modifierFlags ?? [])
    }

    private func openLinkPreview(_ hit: LinkHoverPreviewModel.Hit, modifiers: NSEvent.ModifierFlags) {
        let destination = hit.destination(
            modifiers: modifiers, sessionId: ghosttiesSessionId, canOpen: BrowserAgentControl.canOpen)
        if case let .browser(open, sessionId) = destination,
           BrowserAgentControl.openClickedLink(open, sessionId: sessionId) {
            return
        }
        _ = Ghostty.App.openUnknownURL(hit.terminalText)
    }
}
