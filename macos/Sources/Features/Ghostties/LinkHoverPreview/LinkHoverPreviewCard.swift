import SwiftUI

/// The overlay hung on every terminal surface. Draws nothing, and takes no
/// events, until the pointer rests on a link; then only the card does.
struct LinkHoverPreviewOverlay: View {
    @ObservedObject var model: LinkHoverPreviewModel
    let cellHeight: CGFloat
    let open: (LinkHoverPreviewModel.Hit) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            Color.clear
                .allowsHitTesting(false)
                .overlay(alignment: .topLeading) {
                    if let shown = model.presentation, let place = placement(shown, in: geo.size) {
                        card(shown, place)
                    }
                }
        }
        .onDisappear { model.dismiss() }
    }

    private func placement(
        _ shown: LinkHoverPreviewModel.Presentation, in size: CGSize
    ) -> LinkPreviewPlacement? {
        let image = shown.content.pixelSize
        if shown.expanded, let image { return .expanded(image: image, surface: size) }
        return .card(image: image, anchor: shown.anchor, surface: size, cellHeight: cellHeight)
    }

    private func card(_ shown: LinkHoverPreviewModel.Presentation, _ place: LinkPreviewPlacement) -> some View {
        LinkHoverPreviewCard(
            name: shown.hit.target.url.lastPathComponent,
            content: shown.content,
            place: place,
            expanded: shown.expanded,
            open: {
                open(shown.hit)
                model.dismiss()
            },
            setExpanded: { model.setExpanded($0, animated: !reduceMotion) }
        )
        .background(LinkPreviewShield(model: model))
        .background(LinkHoverPreviewSurface())
        .id(shown.id)
        .transition(transition(anchor: place.growsUp ? .bottom : .top))
        // A picture's card knows its height, so its top edge is what moves
        // when it expands. A text card above the link hangs from its bottom.
        .alignmentGuide(.top) { place.growsUp && place.height == nil ? $0[.bottom] : $0[.top] }
        .offset(x: place.origin.x, y: place.origin.y - (place.growsUp ? place.height ?? 0 : 0))
    }

    private func transition(anchor: UnitPoint) -> AnyTransition {
        let removal = AnyTransition.opacity
        guard !reduceMotion else { return .asymmetric(insertion: .opacity, removal: removal) }
        return .asymmetric(
            insertion: .opacity.combined(with: .scale(scale: LinkHoverPreviewLayout.openScale, anchor: anchor)),
            removal: removal
        )
    }
}

/// The card's fill and shadow. Floating free of the sidebar, it is lifted by
/// the composer card's shadow alone, no border (DESIGN.md §1, §6).
private struct LinkHoverPreviewSurface: View {
    @ChromeScheme private var colorScheme

    var body: some View {
        RoundedRectangle(cornerRadius: LinkHoverPreviewLayout.cornerRadius, style: .continuous)
            .fill(Color(ChromeTheme.active(colorScheme).lifted(.container)))
            .shadow(
                color: .black.opacity(WorkspaceLayout.composerModalShadowOpacity),
                radius: WorkspaceLayout.composerModalShadowRadius,
                y: WorkspaceLayout.composerModalShadowYOffset
            )
            .allowsHitTesting(false)
    }
}

/// What the card holds: a picture over its name and buttons, or a page's
/// title and host, or a file's icon and name, beside Open.
struct LinkHoverPreviewCard: View {
    let name: String
    let content: LinkPreviewContent
    let place: LinkPreviewPlacement
    let expanded: Bool
    let open: () -> Void
    let setExpanded: (Bool) -> Void

    @ChromeScheme private var colorScheme

    private typealias L = LinkHoverPreviewLayout
    private var primaryText: Color { Color(nsColor: .labelColor) }
    private var secondaryText: Color { ChromeTheme.active(colorScheme).inkSecondaryColor }

    var body: some View {
        inner
            .padding(L.contentPad)
            .frame(width: place.width, height: place.height)
            .fixedSize()
            .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var inner: some View {
        if case let .image(preview) = content {
            VStack(spacing: L.rowGap) {
                if place.viewport.height > 0 { picture(preview) }
                HStack(spacing: L.lineGap) {
                    text(name, .label, primaryText)
                    if expanded || place.cutsDown(preview.pixelSize) {
                        button(expanded ? "Collapse" : "Expand", "preview") { setExpanded(!expanded) }
                    }
                    openButton
                }
            }
        } else {
            HStack(spacing: L.rowGap) {
                details
                openButton
            }
        }
    }

    // MARK: Picture

    @ViewBuilder
    private func picture(_ preview: LinkPreviewImage) -> some View {
        let drawn = Image(nsImage: preview.image)
            .resizable()
            .interpolation(.high)
            .frame(width: place.imageSize.width, height: place.imageSize.height)
            .accessibilityLabel(name)
        let shown = CGSize(
            width: min(place.imageSize.width, place.viewport.width),
            height: min(place.imageSize.height, place.viewport.height))
        let shape = RoundedRectangle(cornerRadius: L.imageRadius, style: .continuous)
        Group {
            if LinkPreviewPlacement.isTall(preview.pixelSize) {
                // One scroll view for both sizes, so expanding moves the
                // picture instead of swapping it.
                ScrollViewReader { scroller in
                    ScrollView(.vertical, showsIndicators: expanded) {
                        drawn.id(name)
                    }
                    .scrollDisabled(!expanded)
                    .allowsHitTesting(expanded)
                    .onChange(of: expanded) { if !$0 { scroller.scrollTo(name, anchor: .top) } }
                }
            } else {
                drawn.allowsHitTesting(false)
            }
        }
        .frame(width: shown.width, height: shown.height)
        .clipShape(shape)
        // A white screenshot on the light card has no edge of its own.
        .overlay(shape.strokeBorder(ChromeTheme.active(colorScheme).ink(.composerRow)).allowsHitTesting(false))
        .frame(width: place.viewport.width, height: place.viewport.height)
    }

    // MARK: Text

    @ViewBuilder
    private var details: some View {
        switch content {
        case let .loading(label):
            text(label, .label, secondaryText)
        case let .page(title, host):
            VStack(alignment: .leading, spacing: L.lineGap) {
                if let title {
                    heading(title)
                }
                text(host, .label, secondaryText)
            }
        case let .file(name, icon):
            Image(nsImage: icon)
                .resizable()
                .frame(width: L.fileIconSize, height: L.fileIconSize)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            heading(name).truncationMode(.middle)
        case .image:
            EmptyView()
        }
    }

    private func text(_ string: String, _ role: TypeRole, _ color: Color) -> some View {
        Text(string)
            .typeRamp(role)
            .foregroundStyle(color)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
            .allowsHitTesting(false)
    }

    private func heading(_ string: String) -> some View {
        Text(string)
            .typeRamp(.body, .medium)
            .foregroundStyle(primaryText)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .allowsHitTesting(false)
    }

    // MARK: Buttons

    private var openButton: some View { button("Open", name, action: open) }

    private func button(_ title: String, _ what: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(LinkPreviewButtonStyle())
            .accessibilityLabel(what.isEmpty ? title : "\(title) \(what)")
    }
}

/// Quiet text until the pointer is on it.
private struct LinkPreviewButtonStyle: ButtonStyle {
    @ChromeScheme private var colorScheme
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let theme = ChromeTheme.active(colorScheme)
        let shape = RoundedRectangle(cornerRadius: Radius.r6, style: .continuous)
        return configuration.label
            .typeRamp(.label, .medium)
            .foregroundStyle(hovered ? Color(nsColor: .labelColor) : theme.inkSecondaryColor)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, Space.s8)
            .frame(height: LinkHoverPreviewLayout.buttonHeight)
            .background(shape.fill(
                configuration.isPressed ? theme.ink(.composerRow) : hovered ? theme.ink(.row) : .clear))
            .contentShape(shape)
            .onHover { hovered = $0 }
    }
}

/// Lies under everything in the card and takes the mouse events its buttons
/// and scroller don't. They stop here: the terminal underneath is a sibling
/// view, and nothing goes on to the views around them.
private struct LinkPreviewShield: NSViewRepresentable {
    let model: LinkHoverPreviewModel

    func makeNSView(context: Context) -> ShieldView {
        let view = ShieldView()
        model.cardFrame = { [weak view] in
            guard let view, view.window != nil else { return nil }
            return view.convert(view.bounds, to: nil)
        }
        view.pointerEntered = { [weak model] in _ = model?.pointerEntersCard(at: $0) }
        return view
    }

    func updateNSView(_ view: ShieldView, context: Context) {}

    final class ShieldView: NSView {
        var pointerEntered: ((NSPoint) -> Void)?

        /// The terminal's own tracking area reaches under the card, but the
        /// card staying open doesn't hang on that.
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            guard trackingAreas.isEmpty else { return }
            addTrackingArea(NSTrackingArea(
                rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        }

        override func mouseEntered(with event: NSEvent) { pointerEntered?(event.locationInWindow) }
        override func mouseExited(with event: NSEvent) {}
        override var mouseDownCanMoveWindow: Bool { false }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
        override func mouseDown(with event: NSEvent) {}
        override func mouseDragged(with event: NSEvent) {}
        override func mouseUp(with event: NSEvent) {}
        override func rightMouseDown(with event: NSEvent) {}
        override func rightMouseDragged(with event: NSEvent) {}
        override func rightMouseUp(with event: NSEvent) {}
        override func otherMouseDown(with event: NSEvent) {}
        override func otherMouseDragged(with event: NSEvent) {}
        override func otherMouseUp(with event: NSEvent) {}
        override func scrollWheel(with event: NSEvent) {}
    }
}
