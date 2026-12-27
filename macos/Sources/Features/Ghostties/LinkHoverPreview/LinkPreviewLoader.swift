import AppKit
import ImageIO

/// What the hover card shows. `loading` holds the line shown until the real
/// content arrives (a page's host, a file's name).
enum LinkPreviewContent: Equatable {
    case loading(label: String)
    case image(LinkPreviewImage)
    case page(title: String?, host: String)
    case file(name: String, icon: NSImage)

    /// An image's own size in pixels; nil for anything else.
    var pixelSize: CGSize? {
        if case let .image(preview) = self { return preview.pixelSize }
        return nil
    }
}

struct LinkPreviewImage: Equatable {
    /// Decoded at the size the card draws it.
    let image: NSImage
    /// The file's own size, upright, whatever `image` was decoded at.
    let pixelSize: CGSize
    /// A web image as it arrived, for Quick Look. Nil for a local file.
    let data: Data?

    static func == (a: Self, b: Self) -> Bool { a.image === b.image }
}

/// Builds what the card shows. A page's title is remembered; a failed fetch
/// is not, so the next hover retries. Images live only as long as the card:
/// local files are read, and web images fetched, every time.
@MainActor
final class LinkPreviewLoader {
    static let shared = LinkPreviewLoader()

    /// Remote fetches: 3s end to end, no cookies or cache on disk.
    private let session: URLSession

    init(configuration config: URLSessionConfiguration = .ephemeral) {
        config.timeoutIntervalForRequest = 3
        config.timeoutIntervalForResource = 3
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.urlCache = nil
        session = URLSession(configuration: config)
    }

    /// Page titles, oldest first.
    private var pages: [(url: URL, content: LinkPreviewContent)] = []
    static let pageCap = 100

    /// Bytes read from a page before giving up on finding its `<title>`.
    nonisolated static let htmlByteCap = 64 * 1024
    /// Bytes read from a remote image before giving up.
    nonisolated static let imageByteCap = 16 * 1024 * 1024
    /// The card's largest picture, and a tall one's width, at 2x.
    private nonisolated static let cardPixels = CGSize(
        width: LinkHoverPreviewLayout.maxImageSize.width * 2,
        height: LinkHoverPreviewLayout.maxImageSize.height * 2)
    private nonisolated static let tallCardPixels = LinkHoverPreviewLayout.tallImageWidth * 2
    /// No more memory than this, the most any one picture takes.
    nonisolated static let decodedByteCap: CGFloat = 96 * 1024 * 1024
    /// A layer can't draw an edge longer than this.
    private nonisolated static let longestEdge: CGFloat = 16384

    func cached(_ url: URL) -> LinkPreviewContent? {
        pages.first { $0.url == url }?.content
    }

    /// The line shown until a web preview arrives.
    static func placeholder(_ url: URL) -> LinkPreviewContent {
        .loading(label: url.host ?? url.absoluteString)
    }

    /// An http(s) image or page.
    func load(_ target: LinkPreviewTarget) async -> LinkPreviewContent {
        let url = target.url
        if let hit = cached(url) { return hit }
        let (content, cacheable) = await Self.fetch(target, session: session)
        if cacheable, cached(url) == nil {
            pages.append((url, content))
            if pages.count > Self.pageCap { pages.removeFirst() }
        }
        return content
    }

    // MARK: Local files (blocking; never call on the main thread)

    /// The preview of a local file, or nil when it doesn't exist.
    nonisolated static func local(_ target: LinkPreviewTarget) -> LinkPreviewContent? {
        let url = target.url
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        if case .image = target, isRegularFile(url),
           let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let image = decode(source) {
            return .image(image)
        }
        return fileCard(url)
    }

    /// Follows symlinks. Opening a pipe or a device can wait forever, and
    /// every other card with it.
    private nonisolated static func isRegularFile(_ url: URL) -> Bool {
        var info = stat()
        return stat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    // MARK: Fetching (off the main actor)

    /// Returns the content and whether it may be cached.
    private nonisolated static func fetch(
        _ target: LinkPreviewTarget,
        session: URLSession
    ) async -> (LinkPreviewContent, Bool) {
        let url = target.url
        let host = url.host ?? url.absoluteString
        if case .image = target {
            guard let (data, complete) = await read(url, cap: imageByteCap, session: session), complete,
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = decode(source, data: data)
            else { return (.page(title: nil, host: host), false) }
            return (.image(image), false)
        }
        guard let (data, _) = await read(url, cap: htmlByteCap, session: session, stopAt: "</title>") else {
            return (.page(title: nil, host: host), false)
        }
        let html = String(decoding: data, as: UTF8.self)
        return (.page(title: HTMLTitle.extract(from: html), host: host), true)
    }

    private nonisolated static func fileCard(_ url: URL) -> LinkPreviewContent {
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        return .file(name: url.lastPathComponent, icon: icon)
    }

    private nonisolated static func decode(_ source: CGImageSource, data: Data? = nil) -> LinkPreviewImage? {
        guard let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              var width = info[kCGImagePropertyPixelWidth] as? CGFloat,
              var height = info[kCGImagePropertyPixelHeight] as? CGFloat,
              width > 0, height > 0
        else { return nil }
        // EXIF orientations 5 to 8 are turned on their side.
        if let turn = info[kCGImagePropertyOrientation] as? Int, turn >= 5 { swap(&width, &height) }
        let size = CGSize(width: width, height: height)

        let depth = info[kCGImagePropertyDepth] as? Int ?? 8
        let scale = scale(for: size, bytesPerPixel: depth > 8 ? 8 : 4)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int(max(width, height) * scale)),
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return LinkPreviewImage(
            image: NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)),
            pixelSize: size, data: data)
    }

    /// How much of its own size a picture is decoded at.
    nonisolated static func scale(for size: CGSize, bytesPerPixel: CGFloat) -> CGFloat {
        let fits = min(
            1, longestEdge / max(size.width, size.height),
            (decodedByteCap / (size.width * size.height * bytesPerPixel)).squareRoot())
        if LinkPreviewPlacement.isTall(size) { return min(fits, tallCardPixels / size.width) }
        return min(fits, cardPixels.width / size.width, cardPixels.height / size.height)
    }

    /// Reads up to `cap` bytes of a 2xx response, stopping early once
    /// `stopAt` (ASCII, case-insensitive) has been seen. Returns the bytes
    /// and whether the whole body was read; nil on any failure.
    private nonisolated static func read(
        _ url: URL,
        cap: Int,
        session: URLSession,
        stopAt marker: String? = nil
    ) async -> (Data, Bool)? {
        do {
            let (bytes, response) = try await session.bytes(from: url)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
            let needle = marker.map { Array($0.lowercased().utf8) }
            var data = Data()
            data.reserveCapacity(min(cap, Int(max(http.expectedContentLength, 0))))
            var matched = 0
            for try await byte in bytes {
                data.append(byte)
                if let needle {
                    let lower = (byte >= 65 && byte <= 90) ? byte + 32 : byte
                    matched = lower == needle[matched] ? matched + 1 : (lower == needle[0] ? 1 : 0)
                    if matched == needle.count { return (data, false) }
                }
                if data.count >= cap { return (data, false) }
            }
            return (data, true)
        } catch {
            return nil
        }
    }
}
