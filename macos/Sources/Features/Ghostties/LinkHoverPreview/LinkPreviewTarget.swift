import AppKit

/// What a hovered link points at. Which strings count, and where a path
/// resolves to, is `LinkRouting`'s answer: the card previews exactly what a
/// click would open.
enum LinkPreviewTarget: Equatable {
    /// An image, local (`file:` URL) or remote (http/https).
    case image(URL)
    /// An http/https page that isn't an image.
    case web(URL)
    /// Any other local file or folder.
    case file(URL)

    var url: URL {
        switch self {
        case let .image(url), let .web(url), let .file(url): return url
        }
    }

    enum Destination: Equatable {
        case browser(LinkRouting.Open, sessionId: UUID)
        case terminal(url: String)
    }

    /// What the card's Open button does: what clicking the link does. In a
    /// thread with a browser that is a tab in it, behind with Command held.
    /// Anywhere else it is the terminal's own open, given the resolved file,
    /// so `file.png:12` opens `file.png`.
    func destination(
        modifiers: NSEvent.ModifierFlags, sessionId: UUID?, canOpen: (UUID) -> Bool
    ) -> Destination {
        guard let sessionId, canOpen(sessionId) else { return .terminal(url: url.absoluteString) }
        return .browser(
            LinkRouting.Open(
                target: url.isFileURL ? .path(url.path) : .url(url.absoluteString),
                placement: LinkRouting.placement(for: modifiers) ?? .foreground),
            sessionId: sessionId)
    }

    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic"]

    /// Nil when there is nothing to preview: a path that doesn't exist, a
    /// scheme a click wouldn't open, or a web link without `allowWeb`. A web
    /// preview makes a network request, so it takes Command held.
    ///
    /// Touches the filesystem, so the hover card calls it off the main thread.
    static func resolve(_ link: String, pwd: String?, allowWeb: Bool) -> LinkPreviewTarget? {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        switch LinkRouting.target(for: text, pwd: pwd) {
        case let .path(path):
            let url = URL(fileURLWithPath: path)
            return isImage(url) ? .image(url) : .file(url)
        case let .url(string):
            guard allowWeb, let url = URL(string: string), url.host != nil else { return nil }
            return isImage(url) ? .image(url) : .web(url)
        case nil:
            return nil
        }
    }

    private static func isImage(_ url: URL) -> Bool {
        imageExtensions.contains(url.pathExtension.lowercased())
    }
}

/// Reads a page title out of the first bytes of an HTML document.
enum HTMLTitle {
    private static let titleRegex = try! NSRegularExpression(
        pattern: #"<title\b[^>]*>(.*?)</title\s*>"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators]
    )

    /// The document's `<title>`, entity-decoded and whitespace-collapsed,
    /// or nil when there is none or it is blank.
    static func extract(from html: String) -> String? {
        let range = NSRange(html.startIndex..., in: html)
        guard let match = titleRegex.firstMatch(in: html, range: range),
              let inner = Range(match.range(at: 1), in: html)
        else { return nil }
        let decoded = decodeEntities(String(html[inner]))
        let collapsed = decoded
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return collapsed.isEmpty ? nil : collapsed
    }

    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
        "mdash": "\u{2014}", "ndash": "\u{2013}", "hellip": "\u{2026}", "middot": "\u{00B7}",
        "rsquo": "\u{2019}", "lsquo": "\u{2018}", "rdquo": "\u{201D}", "ldquo": "\u{201C}",
    ]

    private static let entityRegex = try! NSRegularExpression(pattern: #"&(#[xX][0-9a-fA-F]+|#\d+|[a-zA-Z]+);"#)

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        var cursor = text.startIndex
        let matches = entityRegex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        for match in matches {
            guard let whole = Range(match.range, in: text), let body = Range(match.range(at: 1), in: text) else { continue }
            result += text[cursor..<whole.lowerBound]
            let name = String(text[body])
            if let replacement = decode(entity: name) {
                result += replacement
            } else {
                result += text[whole]
            }
            cursor = whole.upperBound
        }
        result += text[cursor...]
        return result
    }

    private static func decode(entity name: String) -> String? {
        if name.hasPrefix("#") {
            let digits = name.dropFirst()
            let value: UInt32?
            if digits.first == "x" || digits.first == "X" {
                value = UInt32(digits.dropFirst(), radix: 16)
            } else {
                value = UInt32(digits)
            }
            guard let value, let scalar = Unicode.Scalar(value) else { return nil }
            return String(Character(scalar))
        }
        return named[name.lowercased()]
    }
}
