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

/// Watches one surface's `hoverUrl` and decides what card, if any, is up.
/// Any change to the hovered link closes the open card at once; a link held
/// for `dwell` opens a new one at the pointer.
@MainActor
final class LinkHoverPreviewModel: ObservableObject {
    struct Presentation: Equatable {
        let link: String
        let target: LinkPreviewTarget
        /// The pointer when the card opened, in the surface's AppKit
        /// coordinates (origin bottom left). The card stays put after that.
        let anchor: CGPoint
        var content: LinkPreviewContent
    }

    @Published private(set) var presentation: Presentation?

    private var hovered: String?
    private var pending: Task<Void, Never>?

    func hoverChanged(to link: String?, cwd: String?, pointer: @escaping () -> CGPoint?) {
        guard link != hovered else { return }
        hovered = link
        pending?.cancel()
        pending = nil

        if presentation != nil {
            withAnimation(LinkHoverPreviewLayout.closeAnimation) { presentation = nil }
        }

        guard let link, let target = LinkPreviewTarget.classify(link, cwd: cwd) else { return }

        pending = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(LinkHoverPreviewLayout.dwell * 1_000_000_000))
            guard !Task.isCancelled, let self, self.hovered == link, let anchor = pointer() else { return }
            await self.open(link: link, target: target, anchor: anchor)
        }
    }

    private func open(link: String, target: LinkPreviewTarget, anchor: CGPoint) async {
        let loader = LinkPreviewLoader.shared
        let first = loader.cached(target) ?? LinkPreviewLoader.placeholder(target)
        withAnimation(LinkHoverPreviewLayout.openAnimation) {
            presentation = Presentation(link: link, target: target, anchor: anchor, content: first)
        }
        if case .loading = first {} else { return }

        let loaded = await loader.load(target)
        guard !Task.isCancelled, presentation?.link == link else { return }
        if let loaded {
            presentation?.content = loaded
        } else {
            // A path that doesn't exist has nothing to show.
            withAnimation(LinkHoverPreviewLayout.closeAnimation) { presentation = nil }
        }
    }
}

/// The overlay hung on every terminal surface. Draws nothing until a link
/// is held; never takes the mouse.
struct LinkHoverPreviewOverlay: View {
    @ObservedObject var surfaceView: Ghostty.SurfaceView
    @StateObject private var model = LinkHoverPreviewModel()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            Color.clear
                .overlay(alignment: .topLeading) {
                    if let presentation = model.presentation {
                        let place = Placement(presentation: presentation, size: geo.size, cellHeight: surfaceView.cellSize.height)
                        LinkHoverPreviewCard(content: presentation.content)
                            .id(presentation.link)
                            .transition(transition(anchor: place.below ? .top : .bottom))
                            // Above the link, the card's bottom edge sits on `edge`.
                            .alignmentGuide(.top) { place.below ? $0[.top] : $0[.bottom] }
                            .offset(x: place.x, y: place.edge)
                    }
                }
        }
        .allowsHitTesting(false)
        .onAppear { update(surfaceView.hoverUrl) }
        .onChange(of: surfaceView.hoverUrl) { update($0) }
    }

    private func update(_ link: String?) {
        let view = surfaceView
        model.hoverChanged(to: link, cwd: view.pwd) { [weak view] in view?.mouseLocationInSurface }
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
            let halfLine = (cellHeight > 0 ? cellHeight : L.fallbackLineHeight) / 2
            let belowTop = pointerY + halfLine + L.linkGap
            let aboveBottom = pointerY - halfLine - L.linkGap
            let tallest: CGFloat
            if case .image = presentation.target {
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
/// a "⌘-click to open" footer.
struct LinkHoverPreviewCard: View {
    let content: LinkPreviewContent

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
            Text("⌘-click to open")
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
