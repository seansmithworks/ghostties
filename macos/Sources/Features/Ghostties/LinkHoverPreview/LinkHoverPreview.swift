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

/// Watches the pointer over one surface and decides what card, if any, is up.
///
/// The link lookup is a regex over the line under the pointer, so it never
/// runs per mouse-move event: with no card up, once the pointer has rested in
/// one cell for `dwell`; with a card up, once per cell crossed and twice a
/// second to catch the content changing under a still pointer.
@MainActor
final class LinkHoverPreviewModel: ObservableObject {
    /// A previewable link under the pointer.
    struct Hit: Equatable {
        let link: String
        let target: LinkPreviewTarget
        /// How to open it from this terminal; the card's last line.
        let footer: String

        /// A thread terminal opens links on a plain click. Elsewhere the
        /// engine needs Command, plus Shift when the app has the mouse.
        static func footer(opensOnClick: Bool, mouseCaptured: Bool) -> String {
            if opensOnClick { return "Click to open · ⌘-click in background" }
            return mouseCaptured ? "⇧⌘-click to open" : "⌘-click to open"
        }
    }

    struct Presentation: Equatable {
        let hit: Hit
        /// The pointer when the card opened, in the surface's AppKit
        /// coordinates (origin bottom left). The card stays put after that.
        let anchor: CGPoint
        var content: LinkPreviewContent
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
    private var spot: Spot?
    private var point = CGPoint.zero
    private var lookup: ((_ commandHeld: Bool) -> Hit?)?
    private var pending: Task<Void, Never>?
    private var watch: Task<Void, Never>?

    init(dwell: TimeInterval = LinkHoverPreviewLayout.dwell, loader: LinkPreviewLoader? = nil) {
        self.dwell = dwell
        self.loader = loader ?? .shared
    }

    func pointerMoved(
        to point: CGPoint,
        cellSize: CGSize,
        commandHeld: Bool,
        lookup: @escaping (_ commandHeld: Bool) -> Hit?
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

    /// Scroll, key press, click or the pointer leaving: the card goes, and
    /// nothing is looked up until the pointer moves again.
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
            if lookup?(next.commandHeld) == shown.hit { return }
            close()
        }
        pending?.cancel()
        pending = Task { [weak self, dwell] in
            try? await Task.sleep(nanoseconds: UInt64(dwell * 1_000_000_000))
            guard !Task.isCancelled, let self, let held = self.spot?.commandHeld,
                  let hit = self.lookup?(held) else { return }
            await self.open(hit)
        }
    }

    private func open(_ hit: Hit) async {
        let first = loader.cached(hit.target) ?? LinkPreviewLoader.placeholder(hit.target)
        withAnimation(LinkHoverPreviewLayout.openAnimation) {
            presentation = Presentation(hit: hit, anchor: point, content: first)
        }
        watchContent(of: hit)
        if case .loading = first {} else { return }

        let loaded = await loader.load(hit.target)
        guard !Task.isCancelled, presentation?.hit == hit else { return }
        if let loaded {
            presentation?.content = loaded
        } else {
            close()
        }
    }

    private func watchContent(of hit: Hit) {
        watch = Task { [weak self] in
            while true {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled, let self, let held = self.spot?.commandHeld else { return }
                if self.lookup?(held) != hit {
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
            Text(footer)
                .typeRamp(.caption)
                .foregroundStyle(tertiaryText)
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
    /// The previewable link at the pointer position the terminal last saw:
    /// what the engine's link detection finds there (OSC 8 target or matched
    /// text), else, where a click would open it, a bare image name.
    func linkPreviewHit(commandHeld: Bool) -> LinkHoverPreviewModel.Hit? {
        guard let surface else { return nil }
        let opensOnClick = ghosttiesSessionId.map(BrowserAgentControl.canOpen) ?? false
        func hit(_ link: String) -> LinkHoverPreviewModel.Hit? {
            guard let target = LinkPreviewTarget.resolve(link, pwd: pwd, allowWeb: commandHeld) else { return nil }
            return .init(link: link, target: target, footer: LinkHoverPreviewModel.Hit.footer(
                opensOnClick: opensOnClick, mouseCaptured: ghostty_surface_mouse_captured(surface)))
        }
        if let link = terminalText(ghostty_surface_link_at_cursor), let found = hit(link) { return found }
        if opensOnClick, let word = terminalText(ghostty_surface_quicklook_word),
           let found = hit(word), case .image = found.target {
            return found
        }
        return nil
    }

    /// The pointer is at `point` (this view's coordinates) with no button down.
    func linkPreviewPointerMoved(to point: CGPoint, modifiers: NSEvent.ModifierFlags) {
        linkPreview.pointerMoved(
            to: point, cellSize: cellSize, commandHeld: modifiers.contains(.command)
        ) { [weak self] commandHeld in
            self?.linkPreviewHit(commandHeld: commandHeld)
        }
    }
}
