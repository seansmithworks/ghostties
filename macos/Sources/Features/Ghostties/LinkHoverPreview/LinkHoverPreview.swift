import GhosttyKit
import SwiftUI

/// The hover card's values. Sizes land on the 4pt grid; spacing and radius
/// come from the ramps.
enum LinkHoverPreviewLayout {
    /// The pointer has to rest on one link this long before the card opens.
    static let dwell: TimeInterval = 0.4
    /// Widest the card's content gets; images also fit inside this square.
    static let contentWidth: CGFloat = 240
    static let fileIconSize: CGFloat = 32
    static let cornerRadius = Radius.r12
    static let thumbnailRadius = Radius.r6
    static let contentPad = Space.s12
    static let rowGap = Space.s8
    static let lineGap = Space.s4
    /// Room between the link's line and the card.
    static let linkGap = Space.s4
    /// Keep the card this far inside the surface.
    static let edgeMargin = Space.s8

    /// Open: 150ms, strong ease-out cubic-bezier(0.23, 1, 0.32, 1).
    static let openAnimation = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.15)
    /// Close: opacity only, 50ms.
    static let closeAnimation = Animation.linear(duration: 0.05)
    static let openScale: CGFloat = 0.98

    static var cardWidth: CGFloat { contentWidth + contentPad * 2 }
    /// Tallest each card gets, for choosing above or below the link:
    /// padding + thumbnail + gap + footer, and padding + two title lines +
    /// host + gap + footer.
    static let imageCardHeight: CGFloat = 288
    static let textCardHeight: CGFloat = 112
    /// Line height to clear when the surface hasn't reported its cell size.
    static let fallbackLineHeight: CGFloat = 16
}

/// What the terminal reports under the pointer. Reading it takes no
/// filesystem access, so it is safe on the main thread.
struct LinkPreviewQuery: Equatable {
    /// The engine's link: an OSC 8 target or matched text.
    var link: String?
    /// The word there, where a click would open one that names a file.
    var word: String?
    var pwd: String?
    var commandHeld: Bool
    var opensOnClick: Bool
    var mouseCaptured: Bool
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
            let footer = LinkHoverPreviewModel.Hit.footer(
                for: link, target: target,
                opensOnClick: query.opensOnClick, mouseCaptured: query.mouseCaptured)
            return .init(hit: .init(link: link, target: target, footer: footer), content: content)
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
@MainActor
final class LinkHoverPreviewModel: ObservableObject {
    /// A previewable link under the pointer.
    struct Hit: Equatable {
        let link: String
        let target: LinkPreviewTarget
        /// How to open it from this terminal; the card's last line. Empty
        /// when this terminal can't open it.
        let footer: String

        /// A thread terminal opens links on a plain click. Elsewhere the
        /// engine needs Command, plus Shift when the app has the mouse, and
        /// it opens `file.png:12` as a file literally so named, which fails.
        static func footer(
            for link: String,
            target: LinkPreviewTarget,
            opensOnClick: Bool,
            mouseCaptured: Bool
        ) -> String {
            if opensOnClick { return "Click to open · ⌘-click in background" }
            let numbered = #"(?::\d+){1,2}$"#
            if target.url.isFileURL,
               link.range(of: numbered, options: .regularExpression) != nil,
               target.url.path.range(of: numbered, options: .regularExpression) == nil {
                return ""
            }
            return mouseCaptured ? "⇧⌘-click to open" : "⌘-click to open"
        }
    }

    struct Presentation: Equatable {
        let hit: Hit
        /// What the terminal reported when the card opened.
        let query: LinkPreviewQuery
        /// The pointer when the card opened, in the surface's AppKit
        /// coordinates (origin bottom left). The card stays put after that.
        let anchor: CGPoint
        var content: LinkPreviewContent

        /// Whether the pointer is still on what this card shows.
        func stillShows(_ now: LinkPreviewQuery?) -> Bool {
            guard let now,
                  now.link == query.link, now.pwd == query.pwd,
                  now.opensOnClick == query.opensOnClick, now.mouseCaptured == query.mouseCaptured,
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

    private let dwell: TimeInterval
    private let loader: LinkPreviewLoader
    private let checks: LinkPreviewCheckQueue
    private let resolve: (LinkPreviewQuery) -> LinkPreviewResolution?
    private var spot: Spot?
    private var point = CGPoint.zero
    private var lookup: ((_ commandHeld: Bool) -> LinkPreviewQuery?)?
    private var pending: Task<Void, Never>?
    private var watch: Task<Void, Never>?

    init(
        dwell: TimeInterval = LinkHoverPreviewLayout.dwell,
        loader: LinkPreviewLoader? = nil,
        checks: LinkPreviewCheckQueue? = nil,
        resolve: @escaping (LinkPreviewQuery) -> LinkPreviewResolution? = LinkPreviewResolution.resolve
    ) {
        self.dwell = dwell
        self.loader = loader ?? .shared
        self.checks = checks ?? .shared
        self.resolve = resolve
    }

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

    /// Scroll, key press, click, the pointer leaving or the window resigning:
    /// the card goes, and nothing is looked up until the pointer moves again.
    func dismiss() {
        spot = nil
        lookup = nil
        pending?.cancel()
        close()
    }

    private func move(to next: Spot) {
        guard next != spot else { return }
        spot = next
        if let shown = presentation {
            if shown.stillShows(lookup?(next.commandHeld)) { return }
            close()
        }
        pending?.cancel()
        pending = Task { [weak self, dwell] in
            try? await Task.sleep(nanoseconds: UInt64(dwell * 1_000_000_000))
            await self?.settle()
        }
    }

    /// The pointer has rested: ask the terminal, check the answer off the
    /// main thread, and open only if nothing moved on meanwhile.
    private func settle() async {
        guard !Task.isCancelled, let held = spot?.commandHeld, let query = lookup?(held) else { return }
        let resolve = self.resolve
        guard let found = await checks.run({ resolve(query) }),
              !Task.isCancelled,
              let now = spot?.commandHeld, lookup?(now) == query
        else { return }

        let hit = found.hit
        let cached = loader.cached(hit.target.url)
        let first = found.content ?? cached ?? LinkPreviewLoader.placeholder(hit.target.url)
        withAnimation(LinkHoverPreviewLayout.openAnimation) {
            presentation = Presentation(hit: hit, query: query, anchor: point, content: first)
        }
        watchContent()
        guard found.content == nil, cached == nil else { return }

        let loaded = await loader.load(hit.target)
        guard !Task.isCancelled, presentation?.hit == hit else { return }
        presentation?.content = loaded
    }

    private func watchContent() {
        watch = Task { [weak self] in
            while true {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled, let self, let shown = self.presentation,
                      let held = self.spot?.commandHeld else { return }
                if !shown.stillShows(self.lookup?(held)) {
                    self.close()
                    return
                }
            }
        }
    }

    private func close() {
        watch?.cancel()
        guard presentation != nil else { return }
        withAnimation(LinkHoverPreviewLayout.closeAnimation) { presentation = nil }
    }
}

/// The overlay hung on every terminal surface. Draws nothing until the
/// pointer rests on a link; never takes the mouse.
struct LinkHoverPreviewOverlay: View {
    let surfaceView: Ghostty.SurfaceView
    @ObservedObject var model: LinkHoverPreviewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            Color.clear
                .overlay(alignment: .topLeading) {
                    if let presentation = model.presentation {
                        let place = Placement(presentation: presentation, size: geo.size, cellHeight: surfaceView.cellSize.height)
                        LinkHoverPreviewCard(content: presentation.content, footer: presentation.hit.footer)
                            .id(presentation.hit.link)
                            .transition(transition(anchor: place.below ? .top : .bottom))
                            // Above the link, the card's bottom edge sits on `edge`.
                            .alignmentGuide(.top) { place.below ? $0[.top] : $0[.bottom] }
                            .offset(x: place.x, y: place.edge)
                    }
                }
        }
        .allowsHitTesting(false)
        .onDisappear { model.dismiss() }
    }

    private typealias Presentation = LinkHoverPreviewModel.Presentation

    private func transition(anchor: UnitPoint) -> AnyTransition {
        let removal = AnyTransition.opacity
        guard !reduceMotion else { return .asymmetric(insertion: .opacity, removal: removal) }
        return .asymmetric(
            insertion: .opacity.combined(with: .scale(scale: LinkHoverPreviewLayout.openScale, anchor: anchor)),
            removal: removal
        )
    }

    /// Where the card goes: under the link's line when it fits, otherwise
    /// over it, left edge at the pointer, kept inside the surface.
    private struct Placement {
        let below: Bool
        let x: CGFloat
        /// Top edge (below) or bottom edge (above), from the surface's top.
        let edge: CGFloat

        init(presentation: Presentation, size: CGSize, cellHeight: CGFloat) {
            typealias L = LinkHoverPreviewLayout
            let pointerY = size.height - presentation.anchor.y
            // A whole line each way: the pointer can sit anywhere in the
            // link's row.
            let line = cellHeight > 0 ? cellHeight : L.fallbackLineHeight
            let belowTop = pointerY + line + L.linkGap
            let aboveBottom = pointerY - line - L.linkGap
            let tallest: CGFloat
            if case .image = presentation.hit.target {
                tallest = L.imageCardHeight
            } else {
                tallest = L.textCardHeight
            }
            let roomBelow = size.height - L.edgeMargin - belowTop
            let roomAbove = aboveBottom - L.edgeMargin
            below = roomBelow >= tallest || roomBelow >= roomAbove
            edge = below ? belowTop : aboveBottom
            let maxX = max(L.edgeMargin, size.width - L.cardWidth - L.edgeMargin)
            x = min(max(presentation.anchor.x - L.contentPad, L.edgeMargin), maxX)
        }
    }
}

/// The card itself: thumbnail, page title + host, or file icon + name, over
/// a line saying how to open it.
struct LinkHoverPreviewCard: View {
    let content: LinkPreviewContent
    let footer: String

    @ChromeScheme private var colorScheme

    private typealias L = LinkHoverPreviewLayout
    private var theme: ChromeTheme { ChromeTheme.active(colorScheme) }
    private var surface: Color { Color(theme.lifted(.container)) }
    private var primaryText: Color { Color(nsColor: .labelColor) }
    private var secondaryText: Color { theme.inkSecondaryColor }
    private var tertiaryText: Color { Color(nsColor: .tertiaryLabelColor) }

    var body: some View {
        VStack(alignment: .leading, spacing: L.rowGap) {
            body(for: content)
            if !footer.isEmpty {
                Text(footer)
                    .typeRamp(.caption)
                    .foregroundStyle(tertiaryText)
            }
        }
        .padding(L.contentPad)
        .frame(width: isImage ? nil : L.cardWidth, alignment: .leading)
        .background(surface)
        .clipShape(RoundedRectangle(cornerRadius: L.cornerRadius, style: .continuous))
        // A surface floating free of the sidebar: lifted by the composer
        // card's shadow alone, no border (DESIGN.md §1, §6).
        .shadow(
            color: .black.opacity(WorkspaceLayout.composerModalShadowOpacity),
            radius: WorkspaceLayout.composerModalShadowRadius,
            y: WorkspaceLayout.composerModalShadowYOffset
        )
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    private var isImage: Bool {
        if case .image = content { return true }
        return false
    }

    @ViewBuilder
    private func body(for content: LinkPreviewContent) -> some View {
        switch content {
        case let .loading(label):
            Text(label)
                .typeRamp(.label)
                .foregroundStyle(secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
        case let .image(image):
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: min(image.size.width, L.contentWidth), maxHeight: min(image.size.height, L.contentWidth))
                .clipShape(RoundedRectangle(cornerRadius: L.thumbnailRadius, style: .continuous))
        case let .page(title, host):
            VStack(alignment: .leading, spacing: L.lineGap) {
                if let title {
                    Text(title)
                        .typeRamp(.body, .medium)
                        .foregroundStyle(primaryText)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(host)
                    .typeRamp(.label)
                    .foregroundStyle(secondaryText)
                    .lineLimit(1)
            }
        case let .file(name, icon):
            HStack(spacing: L.rowGap) {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: L.fileIconSize, height: L.fileIconSize)
                Text(name)
                    .typeRamp(.body, .medium)
                    .foregroundStyle(primaryText)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

extension Ghostty.SurfaceView {
    /// What the engine finds at the pointer position it last saw: its link,
    /// and, where a click would open one, the bare word.
    func linkPreviewQuery(commandHeld: Bool) -> LinkPreviewQuery? {
        guard let surface else { return nil }
        let opensOnClick = ghosttiesSessionId.map(BrowserAgentControl.canOpen) ?? false
        let link = terminalText(ghostty_surface_link_at_cursor)
        let word = opensOnClick ? terminalText(ghostty_surface_quicklook_word) : nil
        guard link != nil || word != nil else { return nil }
        return LinkPreviewQuery(
            link: link, word: word, pwd: pwd, commandHeld: commandHeld,
            opensOnClick: opensOnClick, mouseCaptured: ghostty_surface_mouse_captured(surface))
    }

    /// The pointer is at `point` (this view's coordinates) with no button down.
    func linkPreviewPointerMoved(to point: CGPoint, modifiers: NSEvent.ModifierFlags) {
        linkPreview.pointerMoved(
            to: point, cellSize: cellSize, commandHeld: modifiers.contains(.command)
        ) { [weak self] commandHeld in
            self?.linkPreviewQuery(commandHeld: commandHeld)
        }
    }
}
