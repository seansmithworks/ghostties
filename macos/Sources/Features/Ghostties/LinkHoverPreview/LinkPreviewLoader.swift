import AppKit
import ImageIO

/// What the hover card shows. `loading` holds the line shown until the real
/// content arrives (a page's host, a file's name).
enum LinkPreviewContent: Equatable {
    case loading(label: String)
    case image(NSImage)
    case page(title: String?, host: String)
    case file(name: String, icon: NSImage)
}

/// Builds what the card shows. Web previews are fetched and cached per URL
/// for the app session; a failed fetch is shown but not cached, so the next
/// hover retries. Local files are read fresh every time.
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
        session = URLSession(configuration: config)
    }

    private var cache: [URL: LinkPreviewContent] = [:]

    /// Bytes read from a page before giving up on finding its `<title>`.
    nonisolated static let htmlByteCap = 64 * 1024
    /// Bytes read from a remote image before giving up.
    nonisolated static let imageByteCap = 16 * 1024 * 1024
    /// Thumbnail pixels on the long edge: 240pt at 2x.
    nonisolated static let thumbnailPixels = 480

    func cached(_ url: URL) -> LinkPreviewContent? {
        cache[url]
    }

    /// The line shown until a web preview arrives.
    static func placeholder(_ url: URL) -> LinkPreviewContent {
        .loading(label: url.host ?? url.absoluteString)
    }

    /// An http(s) image or page.
    func load(_ target: LinkPreviewTarget) async -> LinkPreviewContent {
        let url = target.url
        if let hit = cache[url] { return hit }
        let (content, cacheable) = await Self.fetch(target, session: session)
        if cacheable { cache[url] = content }
        return content
    }

    // MARK: Local files (blocking; never call on the main thread)

    /// The preview of a local file, or nil when it doesn't exist.
    nonisolated static func local(_ target: LinkPreviewTarget) -> LinkPreviewContent? {
        let url = target.url
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        if case .image = target,
           let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let image = thumbnail(source) {
            return .image(image)
        }
        return fileCard(url)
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
                  let image = thumbnail(source)
            else { return (.page(title: nil, host: host), false) }
            return (.image(image), true)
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

    private nonisolated static func thumbnail(_ source: CGImageSource) -> NSImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: thumbnailPixels,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        // Points are half the pixels, so a 480px thumbnail draws at 240pt.
        return NSImage(cgImage: cg, size: NSSize(width: cg.width / 2, height: cg.height / 2))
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
