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

/// Loads previews off the main thread and caches them per URL string for the
/// app session. A failed network fetch is shown but not cached, so the next
/// hover retries.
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

    private var cache: [String: LinkPreviewContent] = [:]
    private var inFlight: [String: Task<(LinkPreviewContent?, Bool), Never>] = [:]

    /// Bytes read from a page before giving up on finding its `<title>`.
    nonisolated static let htmlByteCap = 64 * 1024
    /// Bytes read from a remote image before giving up.
    nonisolated static let imageByteCap = 16 * 1024 * 1024
    /// Thumbnail pixels on the long edge: 240pt at 2x.
    nonisolated static let thumbnailPixels = 480

    func cached(_ target: LinkPreviewTarget) -> LinkPreviewContent? {
        cache[Self.key(target)]
    }

    /// The first thing to show for `target` before loading finishes.
    static func placeholder(_ target: LinkPreviewTarget) -> LinkPreviewContent {
        switch target {
        case let .web(url):
            return .loading(label: url.host ?? url.absoluteString)
        case let .image(url) where !url.isFileURL:
            return .loading(label: url.host ?? url.absoluteString)
        case let .image(url), let .file(url):
            return .loading(label: url.lastPathComponent)
        }
    }

    /// The loaded preview, or nil when there's nothing to show (a local path
    /// that doesn't exist).
    func load(_ target: LinkPreviewTarget) async -> LinkPreviewContent? {
        let key = Self.key(target)
        if let hit = cache[key] { return hit }
        let task: Task<(LinkPreviewContent?, Bool), Never>
        if let running = inFlight[key] {
            task = running
        } else {
            let session = self.session
            task = Task.detached(priority: .userInitiated) {
                await Self.fetch(target, session: session)
            }
            inFlight[key] = task
        }
        let (content, cacheable) = await task.value
        inFlight[key] = nil
        if let content, cacheable { cache[key] = content }
        return content
    }

    private static func key(_ target: LinkPreviewTarget) -> String {
        switch target {
        case let .image(url), let .web(url), let .file(url): return url.absoluteString
        }
    }

    // MARK: Fetching (off the main actor)

    /// Returns the content and whether it may be cached.
    private nonisolated static func fetch(
        _ target: LinkPreviewTarget,
        session: URLSession
    ) async -> (LinkPreviewContent?, Bool) {
        switch target {
        case let .file(url):
            let card = fileCard(url)
            return (card, card != nil)

        case let .image(url) where url.isFileURL:
            guard FileManager.default.fileExists(atPath: url.path) else { return (nil, false) }
            if let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = thumbnail(source) {
                return (.image(image), true)
            }
            return (fileCard(url), true)

        case let .image(url):
            let host = url.host ?? url.absoluteString
            guard let (data, complete) = await read(url, cap: imageByteCap, session: session), complete,
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = thumbnail(source)
            else { return (.page(title: nil, host: host), false) }
            return (.image(image), true)

        case let .web(url):
            let host = url.host ?? url.absoluteString
            guard let (data, _) = await read(url, cap: htmlByteCap, session: session, stopAt: "</title>") else {
                return (.page(title: nil, host: host), false)
            }
            let html = String(decoding: data, as: UTF8.self)
            return (.page(title: HTMLTitle.extract(from: html), host: host), true)
        }
    }

    private nonisolated static func fileCard(_ url: URL) -> LinkPreviewContent? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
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
