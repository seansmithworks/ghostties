import SwiftUI

/// The hover card's values. Sizes land on the 4pt grid; spacing and radius
/// come from the ramps.
enum LinkHoverPreviewLayout {
    /// The pointer has to rest on one link this long before the card opens.
    static let dwell: TimeInterval = 0.4
    /// How long the card waits for the pointer to come back, or to reach it.
    static let grace: TimeInterval = 0.3

    /// An image takes up to this much of the terminal, each way,
    static let imageShare: CGFloat = 0.6
    /// and never more than this.
    static let maxImageSize = CGSize(width: 720, height: 540)
    /// A narrow split gives an image this width (if it has it) over its share.
    static let minImageWidth: CGFloat = 320
    /// With less room than this the card is its name and buttons alone.
    static let minImageHeight: CGFloat = 64
    /// Taller than this many times its width, an image is fitted to
    /// `tallImageWidth` and cropped at the bottom rather than shrunk whole.
    static let tallRatio: CGFloat = 1.6
    static let tallImageWidth: CGFloat = 480

    /// Narrowest an image card's content gets, so its name and buttons fit.
    static let minContentWidth: CGFloat = 240
    /// A page's or a file's card.
    static let textContentWidth: CGFloat = 320
    /// Tallest a text card gets: padding, two title lines, gap, host.
    static let textCardHeight: CGFloat = 84
    static let fileIconSize: CGFloat = 32
    static let buttonHeight: CGFloat = 24

    static let cornerRadius = Radius.r12
    static let imageRadius = Radius.r6
    static let contentPad = Space.s12
    static let rowGap = Space.s8
    static let lineGap = Space.s4
    /// Room between the link's line and the card.
    static let linkGap = Space.s4
    /// Keep the card this far inside the surface.
    static let edgeMargin = Space.s8
    /// Expanded, the card fills the terminal but for this,
    static let expandedMargin = Space.s24
    /// or `edgeMargin` in a terminal smaller than this either way.
    static let smallSurface: CGFloat = 400

    /// Open: 150ms, strong ease-out cubic-bezier(0.23, 1, 0.32, 1).
    static let openAnimation = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.15)
    /// Expand and collapse: the same curve, longer for the longer distance.
    static let expandAnimation = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.22)
    /// Close: opacity only, 50ms.
    static let closeAnimation = Animation.linear(duration: 0.05)
    static let openScale: CGFloat = 0.98

    /// Line height to clear when the surface hasn't reported its cell size.
    static let fallbackLineHeight: CGFloat = 16
}

/// Where the card goes in a surface and how big its picture is. Coordinates
/// run from the surface's top left.
struct LinkPreviewPlacement: Equatable {
    /// The card's top edge, or its bottom edge when `growsUp`.
    var origin: CGPoint
    var growsUp = false
    var width: CGFloat
    /// Nil for a text card, which is as tall as its text.
    var height: CGFloat?
    /// The picture at the size it is drawn; zero when there is no room for it.
    var imageSize = CGSize.zero
    /// The part of the card the picture shows through.
    var viewport = CGSize.zero

    private typealias L = LinkHoverPreviewLayout
    /// An image card's height without its picture.
    private static let chrome = L.contentPad * 2 + L.rowGap + L.buttonHeight
    private static let bareHeight = L.contentPad * 2 + L.buttonHeight

    static func isTall(_ size: CGSize) -> Bool { size.height > size.width * L.tallRatio }

    /// Beside the link, on the side of its line with more room. `image` is
    /// the picture's pixel size, nil for a text card; a pixel is never drawn
    /// larger than a point. Nil when neither side has room for a card.
    static func card(image: CGSize?, anchor: CGPoint, surface: CGSize, cellHeight: CGFloat) -> Self? {
        let pointerY = surface.height - anchor.y
        // A whole line each way: the pointer can sit anywhere in the link's row.
        let line = cellHeight > 0 ? cellHeight : L.fallbackLineHeight
        let belowTop = pointerY + line + L.linkGap
        let aboveBottom = pointerY - line - L.linkGap
        let roomBelow = surface.height - L.edgeMargin - belowTop
        let roomAbove = aboveBottom - L.edgeMargin
        let growsUp = roomAbove > roomBelow
        let room = max(roomAbove, roomBelow)
        let widest = surface.width - (L.edgeMargin + L.contentPad) * 2

        var place = Self(origin: .zero, growsUp: growsUp, width: 0)
        if let image {
            guard room >= bareHeight, widest > 0 else { return nil }
            let limit = CGSize(
                width: min(L.maxImageSize.width, max(surface.width * L.imageShare, L.minImageWidth), widest),
                height: min(L.maxImageSize.height, surface.height * L.imageShare, room - chrome))
            if limit.height >= min(L.minImageHeight, image.height) {
                place.fit(image, in: limit, tallWidth: L.tallImageWidth)
                place.viewport = CGSize(
                    width: place.imageSize.width, height: min(place.imageSize.height, limit.height))
            }
            place.width = max(place.viewport.width, min(L.minContentWidth, widest)) + L.contentPad * 2
            place.height = place.viewport.height > 0 ? chrome + place.viewport.height : bareHeight
        } else {
            guard room >= L.textCardHeight, widest > 0 else { return nil }
            place.width = min(L.textContentWidth, widest) + L.contentPad * 2
        }
        let maxX = surface.width - place.width - L.edgeMargin
        place.origin = CGPoint(
            x: max(L.edgeMargin, min(anchor.x - L.contentPad, maxX)),
            y: growsUp ? aboveBottom : belowTop)
        return place
    }

    /// Filling the surface. A tall picture takes the width and scrolls.
    static func expanded(image: CGSize, surface: CGSize) -> Self {
        let small = min(surface.width, surface.height) < L.smallSurface
        let margin = small ? L.edgeMargin : L.expandedMargin
        var place = Self(
            origin: CGPoint(x: margin, y: margin),
            width: max(0, surface.width - margin * 2),
            height: max(0, surface.height - margin * 2))
        place.viewport = CGSize(
            width: max(0, surface.width - (margin + L.contentPad) * 2),
            height: max(0, surface.height - margin * 2 - chrome))
        place.fit(image, in: place.viewport, tallWidth: place.viewport.width)
        return place
    }

    private mutating func fit(_ image: CGSize, in limit: CGSize, tallWidth: CGFloat) {
        guard image.width > 0, image.height > 0 else { return }
        var scale = min(1, limit.width / image.width)
        if Self.isTall(image) {
            scale = min(scale, tallWidth / image.width)
        } else {
            scale = min(scale, limit.height / image.height)
        }
        imageSize = CGSize(width: image.width * scale, height: image.height * scale)
    }

    /// Whether expanding has anything more to show.
    func cutsDown(_ image: CGSize) -> Bool {
        viewport.width < image.width || viewport.height < image.height
    }
}
