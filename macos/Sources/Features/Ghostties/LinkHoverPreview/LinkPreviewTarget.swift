import Foundation

/// What a hovered link points at, decided from the string Ghostty publishes
/// as `hoverUrl`. Pure: no disk or network access, so it is unit-tested.
enum LinkPreviewTarget: Equatable {
    /// An image, local (`file:` URL) or remote (http/https).
    case image(URL)
    /// An http/https page that isn't an image.
    case web(URL)
    /// Any other local file or folder.
    case file(URL)

    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic"]

    /// Classifies a hovered link. Returns nil for anything with no preview
    /// (mailto:, ssh:, tel: and other schemes, or an empty string).
    ///
    /// Bare paths are what Ghostty's path matcher finds: absolute, `~/`, or
    /// relative to `cwd` (the surface's pwd). A trailing `:line` or
    /// `:line:col` (compiler output) is dropped.
    static func classify(_ raw: String, cwd: String?, home: String = NSHomeDirectory()) -> LinkPreviewTarget? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        if let scheme = schemePrefix(of: text) {
            switch scheme {
            case "http", "https":
                guard let url = URL(string: text), url.host != nil else { return nil }
                return isImage(url) ? .image(url) : .web(url)
            case "file":
                guard let url = URL(string: text), url.isFileURL, !url.path.isEmpty else { return nil }
                return local(URL(fileURLWithPath: url.path))
            default:
                return nil
            }
        }

        let path = stripLineSuffix(text)
        let absolute: String
        if path == "~" {
            absolute = home
        } else if path.hasPrefix("~/") {
            absolute = (home as NSString).appendingPathComponent(String(path.dropFirst(2)))
        } else if path.hasPrefix("/") {
            absolute = path
        } else if let cwd, cwd.hasPrefix("/") {
            absolute = (cwd as NSString).appendingPathComponent(path)
        } else {
            return nil
        }
        return local(URL(fileURLWithPath: (absolute as NSString).standardizingPath))
    }

    private static func local(_ url: URL) -> LinkPreviewTarget {
        isImage(url) ? .image(url) : .file(url)
    }

    private static func isImage(_ url: URL) -> Bool {
        imageExtensions.contains(url.pathExtension.lowercased())
    }

    /// The lowercased scheme if `text` starts with one (`https:`, `mailto:`).
    /// A Windows-style drive letter or a `path:12` suffix is not a scheme.
    private static func schemePrefix(of text: String) -> String? {
        guard let colon = text.firstIndex(of: ":") else { return nil }
        let scheme = text[..<colon]
        guard scheme.count > 1,
              let first = scheme.first, first.isLetter,
              scheme.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == "." }),
              !scheme.contains("/")
        else { return nil }
        // `notes.md:12` is a path with a line number, not a scheme.
        if scheme.contains(".") { return nil }
        return scheme.lowercased()
    }

    /// `src/a.swift:12:4` -> `src/a.swift`.
    static func stripLineSuffix(_ path: String) -> String {
        guard let match = path.range(of: #":\d+(:\d+)?$"#, options: .regularExpression) else { return path }
        return String(path[..<match.lowerBound])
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
