import SwiftUI

/// The overlay hung on every terminal surface. Draws nothing, and takes no
/// events, until the pointer rests on a link; then only the card does.
struct LinkHoverPreviewOverlay: View {
    @ObservedObject var model: LinkHoverPreviewModel
    let cellHeight: CGFloat
    var expand: () -> Void = {}
    let open: (LinkHoverPreviewModel.Hit) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            Color.clear
                .allowsHitTesting(false)
                .overlay(alignment: .topLeading) {
                    if let shown = model.presentation, let place = LinkPreviewPlacement.card(
                        image: shown.content.pixelSize, anchor: shown.anchor,
                        surface: geo.size, cellHeight: cellHeight) {
                        card(shown, place)
                    }
                }
        }
        .onDisappear { model.dismiss() }
    }

    private func card(_ shown: LinkHoverPreviewModel.Presentation, _ place: LinkPreviewPlacement) -> some View {
        LinkHoverPreviewCard(
            name: shown.hit.target.url.lastPathComponent,
            content: shown.content,
            place: place,
            open: {
                open(shown.hit)
                model.dismiss()
            },
            expand: expand
        )
        .background(LinkPreviewShield(model: model))
        .background(LinkHoverPreviewSurface())
        .id(shown.id)
        .transition(transition(anchor: place.growsUp ? .bottom : .top))
        .alignmentGuide(.top) { place.growsUp ? $0[.bottom] : $0[.top] }
        .offset(x: place.origin.x, y: place.origin.y)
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

/// What the card holds: a picture under its name and buttons, as Quick Look
/// has them, or a page's title and host, or a file's icon and name, beside
/// Open.
struct LinkHoverPreviewCard: View {
    let name: String
    let content: LinkPreviewContent
    let place: LinkPreviewPlacement
    let open: () -> Void
    let expand: () -> Void

    @ChromeScheme private var colorScheme

    private typealias L = LinkHoverPreviewLayout
    private var primaryText: Color { Color(nsColor: .labelColor) }
    private var secondaryText: Color { ChromeTheme.active(colorScheme).inkSecondaryColor }

    var body: some View {
        inner
            .padding([.horizontal, .bottom], L.contentPad)
            .padding(.top, place.viewport.height > 0 ? L.headerPad : L.contentPad)
            .frame(width: place.width, height: place.height)
            .fixedSize()
            .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var inner: some View {
        if case let .image(preview) = content {
            VStack(spacing: L.rowGap) {
                // The key hints go before the name is cut short.
                ViewThatFits(in: .horizontal) {
                    header(hints: true)
                    header(hints: false)
                }
                if place.viewport.height > 0 { picture(preview) }
            }
        } else {
            HStack(spacing: L.rowGap) {
                details
                button("Open", name, .open)
            }
        }
    }

    private func header(hints: Bool) -> some View {
        HStack(spacing: L.lineGap) {
            text(name, .label, primaryText)
            button("Expand", "preview", .expand, hint: hints)
            button("Open", name, .open, hint: hints)
        }
        // The last word, not its button's edge, lines up with the picture.
        .padding(.trailing, -LinkPreviewButtonStyle.sidePad)
    }

    // MARK: Picture

    private func picture(_ preview: LinkPreviewImage) -> some View {
        let shape = RoundedRectangle(cornerRadius: L.imageRadius, style: .continuous)
        return Image(nsImage: preview.image)
            .resizable()
            .interpolation(.high)
            .frame(width: place.imageSize.width, height: place.imageSize.height)
            .accessibilityLabel(name)
            .allowsHitTesting(false)
            .frame(width: place.viewport.width, height: place.viewport.height, alignment: .top)
            .clipShape(shape)
            // A white screenshot on the light card has no edge of its own.
            .overlay(shape.strokeBorder(ChromeTheme.active(colorScheme).ink(.composerRow)).allowsHitTesting(false))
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

    private func button(
        _ title: String, _ what: String, _ shortcut: LinkHoverPreviewModel.Shortcut, hint: Bool = false
    ) -> some View {
        Button(action: shortcut == .open ? open : expand) {
            HStack(spacing: L.lineGap) {
                Text(title).typeRamp(.label, .medium)
                if hint { Text(shortcut.keys).typeRamp(.monoCaption) }
            }
        }
        .buttonStyle(LinkPreviewButtonStyle())
        .help("\(title) (\(shortcut.keys))")
        .accessibilityLabel(what.isEmpty ? title : "\(title) \(what)")
    }
}

/// Quiet text until the pointer is on it.
private struct LinkPreviewButtonStyle: ButtonStyle {
    @ChromeScheme private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    static let sidePad = Space.s8

    func makeBody(configuration: Configuration) -> some View {
        let theme = ChromeTheme.active(colorScheme)
        let shape = RoundedRectangle(cornerRadius: Radius.r6, style: .continuous)
        return configuration.label
            .foregroundStyle(hovered ? Color(nsColor: .labelColor) : theme.inkSecondaryColor)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, Self.sidePad)
            .frame(height: LinkHoverPreviewLayout.buttonHeight)
            .background(shape.fill(
                configuration.isPressed ? theme.ink(.composerRow) : hovered ? theme.ink(.row) : .clear))
            .contentShape(shape)
            .animation(reduceMotion ? nil : LinkHoverPreviewLayout.openAnimation, value: hovered)
            .onHover { hovered = $0 }
    }
}

/// Lies under everything in the card and takes the mouse events its buttons
/// don't. They stop here: the terminal underneath is a sibling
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
