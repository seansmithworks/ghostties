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
}

/// A query checked against the filesystem.
struct LinkPreviewResolution {
    let hit: LinkHoverPreviewModel.Hit
    /// Nil for a web link, which is fetched once the card is up.
    let content: LinkPreviewContent?

    /// Blocks on the filesystem: run it through `LinkPreviewCheckQueue`.
    static func resolve(_ query: LinkPreviewQuery) -> LinkPreviewResolution? {
        func found(_ link: String) -> LinkPreviewResolution? {
            guard let target = LinkPreviewTarget.resolve(link, pwd: query.pwd, allowWeb: query.commandHeld)
            else { return nil }
            var content: LinkPreviewContent?
            if target.url.isFileURL {
                content = LinkPreviewLoader.local(target)
                if content == nil { return nil }
            }
            return .init(hit: .init(link: link, target: target), content: content)
        }
        if let link = query.link, let resolution = found(link) { return resolution }
        if let word = query.word, let resolution = found(word), case .image = resolution.hit.target {
            return resolution
        }
        return nil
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
/// it stays while the pointer is in it. Expanded, only the user closes it.
@MainActor
final class LinkHoverPreviewModel: ObservableObject {
    /// A previewable link under the pointer.
    struct Hit: Equatable {
        let link: String
        let target: LinkPreviewTarget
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
        var expanded = false

        /// Whether the pointer is still on what this card shows.
        func stillShows(_ now: LinkPreviewQuery?) -> Bool {
            guard let now,
                  now.link == query.link, now.pwd == query.pwd,
                  hit.link == query.link || now.word == query.word
            else { return false }
            return hit.target.url.isFileURL || now.commandHeld
        }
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
    /// The cell the pointer is in; nil when it isn't on the terminal.
    private var spot: Spot?
    private var point = CGPoint.zero
    private var lookup: ((_ commandHeld: Bool) -> LinkPreviewQuery?)?
    private var pending: Task<Void, Never>?
    private var watch: Task<Void, Never>?
    /// Running while the pointer is off both the link and the card.
    private var grace: Task<Void, Never>?
    /// The rest of a press or an Escape the card has consumed.
    private var consumedPress = false
    private var consumedEscape = false

    init(
        dwell: TimeInterval = LinkHoverPreviewLayout.dwell,
        grace: TimeInterval = LinkHoverPreviewLayout.grace,
        loader: LinkPreviewLoader? = nil,
        checks: LinkPreviewCheckQueue? = nil,
        resolve: @escaping (LinkPreviewQuery) -> LinkPreviewResolution? = LinkPreviewResolution.resolve
    ) {
        self.dwell = dwell
        self.graceDelay = grace
        self.loader = loader ?? .shared
        self.checks = checks ?? .shared
        self.resolve = resolve
    }

    // MARK: Pointer

    func pointerMoved(
        to point: CGPoint,
        cellSize: CGSize,
        commandHeld: Bool,
        lookup: @escaping (_ commandHeld: Bool) -> LinkPreviewQuery?
    ) {
        if presentation?.expanded == true { return }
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

    /// Sees every press and key in the window before it is dispatched. A
    /// press or a key outside the card closes it. True when that was all it
    /// did: Escape, or a press on the terminal, with the card expanded.
    func consumes(_ event: NSEvent, overSurface: Bool) -> Bool {
        let expanded = presentation?.expanded == true
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            consumedPress = false
            if covers(event.locationInWindow) { return false }
            consumedPress = expanded && overSurface
            dismiss()
            return consumedPress
        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            return consumedPress
        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            defer { consumedPress = false }
            return consumedPress
        case .keyDown:
            let escape = event.keyCode == 53
                && event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift])
            consumedEscape = escape && (expanded || (consumedEscape && event.isARepeat))
            dismiss()
            return consumedEscape
        case .keyUp:
            guard consumedEscape, event.keyCode == 53 else { return false }
            consumedEscape = false
            return true
        default:
            return false
        }
    }

    // MARK: Expanding

    func setExpanded(_ expanded: Bool, animated: Bool) {
        guard let shown = presentation, shown.expanded != expanded else { return }
        forgetSpot()
        cancelGrace()
        withAnimation(animated ? LinkHoverPreviewLayout.expandAnimation : nil) {
            presentation?.expanded = expanded
        }
        guard expanded, case let .image(preview) = shown.content else { return }
        Task {
            // Off the main thread; the card shows the smaller picture until then.
            guard let full = await checks.run({ LinkPreviewLoader.full(preview, at: shown.hit.target.url) }),
                  presentation?.hit == shown.hit else { return }
            presentation?.content = .image(full)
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
        pending = Task { [weak self, dwell] in
            try? await Task.sleep(nanoseconds: UInt64(dwell * 1_000_000_000))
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
        watchContent()
        guard found.content == nil, cached == nil else { return }
        // Its own task: the pointer moving into the card cancels this one.
        Task {
            let loaded = await loader.load(hit.target)
            guard presentation?.hit == hit else { return }
            presentation?.content = loaded
        }
    }

    /// Runs while the card is up; only looks while the pointer is on the link.
    private func watchContent() {
        watch?.cancel()
        watch = Task { [weak self] in
            while true {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled, let self, let shown = self.presentation else { return }
                guard let held = self.spot?.commandHeld, self.grace == nil else { continue }
                if !shown.stillShows(self.lookup?(held)) { self.startGrace() }
            }
        }
    }

    private func startGrace() {
        guard grace == nil, let shown = presentation, !shown.expanded else { return }
        grace = Task { [weak self, graceDelay] in
            try? await Task.sleep(nanoseconds: UInt64(graceDelay * 1_000_000_000))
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
        .flagsChanged, .keyDown, .keyUp,
        .leftMouseDown, .rightMouseDown, .otherMouseDown,
        .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
        .leftMouseUp, .rightMouseUp, .otherMouseUp,
    ]

    /// True when the hover card used up `event` and nothing else may see it.
    func linkPreviewConsumes(_ event: NSEvent) -> Bool {
        // Command released over an unfocused split never reaches its
        // `flagsChanged`.
        if event.type == .flagsChanged {
            linkPreview.commandChanged(event.modifierFlags.contains(.command))
            return false
        }
        guard let window, event.window === window else { return false }
        return linkPreview.consumes(
            event, overSurface: bounds.contains(convert(event.locationInWindow, from: nil)))
    }

    /// What the engine finds at the pointer position it last saw: its link,
    /// and, where a click would open one, the bare word.
    func linkPreviewQuery(commandHeld: Bool) -> LinkPreviewQuery? {
        let link = terminalText(ghostty_surface_link_at_cursor)
        let opensWords = ghosttiesSessionId.map(BrowserAgentControl.canOpen) ?? false
        let word = opensWords ? terminalText(ghostty_surface_quicklook_word) : nil
        guard link != nil || word != nil else { return nil }
        return LinkPreviewQuery(link: link, word: word, pwd: pwd, commandHeld: commandHeld)
    }

    /// The pointer is at `point` (this view's coordinates) with no button down.
    func linkPreviewPointerMoved(to point: CGPoint, modifiers: NSEvent.ModifierFlags) {
        linkPreview.pointerMoved(
            to: point, cellSize: cellSize, commandHeld: modifiers.contains(.command)
        ) { [weak self] commandHeld in
            self?.linkPreviewQuery(commandHeld: commandHeld)
        }
    }

    /// The card's Open button.
    func openLinkPreview(_ target: LinkPreviewTarget) {
        let destination = target.destination(
            modifiers: NSApp.currentEvent?.modifierFlags ?? [],
            sessionId: ghosttiesSessionId, canOpen: BrowserAgentControl.canOpen)
        if case let .browser(open, sessionId) = destination,
           BrowserAgentControl.openClickedLink(open, sessionId: sessionId) {
            return
        }
        _ = Ghostty.App.openUntrustedURL(target.url.absoluteString)
    }
}
