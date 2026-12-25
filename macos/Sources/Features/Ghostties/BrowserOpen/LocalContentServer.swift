import Foundation
import Security
import UniformTypeIdentifiers

/// Serves one local folder to the browser Ghostties opened for an agent, over
/// loopback http, so `gt browser open page.html` works without ever allowing
/// `file://` in the browser.
///
/// Every URL lives under an unguessable prefix (`/<32 hex>/...`), so another
/// web page that knows the port still cannot guess a URL; the Host header must
/// be our own loopback name, which stops DNS rebinding. A request that does
/// not resolve to a file or folder strictly inside the root (after `..` and
/// symlinks are resolved) is refused. Nothing is writable.
final class LocalContentServer: @unchecked Sendable {
    /// What `gt browser open <path>` serves: a root folder, and the path
    /// inside it to open ("" is the folder's own listing).
    struct Plan: Equatable {
        let root: URL
        let entry: String
    }

    let root: URL
    let prefix: String
    private let server: BrowserAgentHTTP.Server

    /// Valid after `start`.
    var port: Int { server.port }

    /// - Parameter root: the folder to serve (symlinks resolved here, once).
    init(root: URL, prefix: String = LocalContentServer.randomPrefix()) {
        self.root = root.resolvingSymlinksInPath().standardizedFileURL
        self.prefix = prefix
        // The server's handler needs `self`, which is not usable until every
        // stored property is set, so it reaches us through a box.
        let box = Box()
        server = BrowserAgentHTTP.Server { request, respond in
            guard let owner = box.owner else { respond(Self.refuse(503)); return }
            respond(owner.response(for: request, port: owner.port))
        }
        box.owner = self
    }

    private final class Box: @unchecked Sendable { weak var owner: LocalContentServer? }

    /// Binds a random loopback port. Nil if it could not.
    @discardableResult
    func start() -> Int? { server.start() }

    func stop() { server.stop() }

    var isRunning: Bool { server.isRunning }

    deinit { server.stop() }

    /// The URL that opens `entry`, a path relative to the root ("" is the
    /// root folder itself).
    func url(for entry: String) -> String {
        let tail = entry.split(separator: "/", omittingEmptySubsequences: true).map { Self.encode(String($0)) }.joined(separator: "/")
        return "http://127.0.0.1:\(port)/\(prefix)/\(tail)"
    }

    /// Why `plan(for:)` will not serve a path.
    enum PlanRefusal: Error, Equatable {
        case missing
        /// The folder that would be served (resolved) holds far more than the
        /// page: see `isTooBroad`.
        case tooBroad(root: String)

        var message: String {
            switch self {
            case .missing: return "no such file or directory"
            case .tooBroad(let root):
                return "refusing to serve \(root): too broad. Move the file into its own folder, or open a folder inside it."
            }
        }
    }

    /// What to serve for `path`: a file serves its parent folder and opens the
    /// file; a folder serves itself and opens its `index.html` (or its
    /// listing). Refused when `path` does not exist, or when the folder it
    /// would serve is too broad (`isTooBroad`).
    static func plan(for path: String, home: String = NSHomeDirectory(), fileManager: FileManager = .default) -> Result<Plan, PlanRefusal> {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory) else { return .failure(.missing) }
        let url = URL(fileURLWithPath: path)
        let plan: Plan
        if isDirectory.boolValue {
            let hasIndex = fileManager.fileExists(atPath: url.appendingPathComponent("index.html").path)
            plan = Plan(root: url, entry: hasIndex ? "index.html" : "")
        } else {
            plan = Plan(root: url.deletingLastPathComponent(), entry: url.lastPathComponent)
        }
        if isTooBroad(plan.root, home: home) {
            return .failure(.tooBroad(root: plan.root.resolvingSymlinksInPath().standardizedFileURL.path))
        }
        return .success(plan)
    }

    /// Whether serving `root` would expose far more than one page: `/`,
    /// `/Users`, the home folder, or home's Desktop, Documents, Downloads or
    /// Library. Compared after symlinks resolve, and by file identity too, so
    /// a link to home or a differently cased `~/desktop` is caught.
    static func isTooBroad(_ root: URL, home: String) -> Bool {
        let resolved = root.resolvingSymlinksInPath().standardizedFileURL
        let identity = Self.identity(of: resolved)
        let homeURL = URL(fileURLWithPath: home, isDirectory: true)
        let broad = [URL(fileURLWithPath: "/"), URL(fileURLWithPath: "/Users"), homeURL]
            + ["Desktop", "Documents", "Downloads", "Library"].map { homeURL.appendingPathComponent($0) }
        return broad.contains { candidate in
            let other = candidate.resolvingSymlinksInPath().standardizedFileURL
            if other.path == resolved.path { return true }
            guard let identity, let otherIdentity = Self.identity(of: other) else { return false }
            return identity.isEqual(otherIdentity)
        }
    }

    private static func identity(of url: URL) -> (any NSObjectProtocol)? {
        (try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier
    }

    static func randomPrefix() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            bytes = (0..<16).map { _ in UInt8.random(in: 0...255) }
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Requests

    /// Pure: the answer to `request` for a server listening on `port`.
    func response(for request: BrowserAgentHTTP.Request, port: Int) -> BrowserAgentHTTP.Response {
        guard let host = request.headers["host"], host == "127.0.0.1:\(port)" || host == "localhost:\(port)" else {
            return Self.refuse(403)
        }
        guard request.method == "GET" else { return Self.refuse(405) }

        // The target is `/<prefix>/<path>`; anything else is the same 404, so
        // it does not say whether the prefix or the path was wrong.
        guard let decoded = request.path.removingPercentEncoding, !decoded.contains("\0") else { return Self.refuse(404) }
        let lead = "/\(prefix)"
        guard decoded == lead || decoded.hasPrefix(lead + "/") else { return Self.refuse(404) }
        let relative = String(decoded.dropFirst(lead.count))
        let components = relative.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.contains("..") else { return Self.refuse(404) }
        // Nothing hidden is ever served: opening ~/notes.html must not expose
        // ~/.ssh or ~/.env next to it.
        guard !components.contains(where: { $0.hasPrefix(".") }) else { return Self.refuse(404) }

        let candidate = components.reduce(root) { $0.appendingPathComponent(String($1)) }
        // Resolving symlinks is what makes containment real: a link inside the
        // root that points outside it resolves to somewhere that fails the
        // containment test, and a link to a dotfile inside it fails the
        // hidden test (`isServable`).
        let resolved = candidate.resolvingSymlinksInPath().standardizedFileURL
        guard Self.isServable(resolved, in: root) else { return Self.refuse(404) }

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDirectory) else { return Self.refuse(404) }

        if isDirectory.boolValue {
            // Relative links in a page only work from a path ending in "/".
            if !relative.hasSuffix("/") && !relative.isEmpty {
                var redirect = BrowserAgentHTTP.Response(status: 301, body: Data())
                redirect.headers["Location"] = "/\(prefix)\(relative.split(separator: "/").map { "/" + Self.encode(String($0)) }.joined())/"
                return redirect
            }
            let index = resolved.appendingPathComponent("index.html").resolvingSymlinksInPath().standardizedFileURL
            if Self.isServable(index, in: root),
               (try? index.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
               let data = try? Data(contentsOf: index, options: .mappedIfSafe) {
                return Self.ok(data, contentType: Self.mimeType(forExtension: "html"))
            }
            return Self.ok(Data(listing(of: resolved, relative: relative).utf8), contentType: Self.mimeType(forExtension: "html"))
        }

        // Regular files only: reading a FIFO or device would block or misbehave.
        guard (try? resolved.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
              let data = try? Data(contentsOf: resolved, options: .mappedIfSafe) else { return Self.refuse(404) }
        // Plain text (.txt, .md) and unlisted types say what the bytes are.
        let listed = Self.mimeTypes[resolved.pathExtension.lowercased()]
        var type = listed ?? "application/octet-stream"
        if listed?.hasPrefix("text/plain") ?? true { type = Self.textType(data) ?? type }
        return Self.ok(data, contentType: type)
    }

    /// Whether a resolved path may be served: it is the root or beneath it,
    /// and nothing between the root and it is hidden. The request's own
    /// components are checked before resolving; this checks where they lead.
    private static func isServable(_ resolved: URL, in root: URL) -> Bool {
        guard isContained(resolved, in: root) else { return false }
        return !resolved.path.dropFirst(root.path.count).split(separator: "/").contains { $0.hasPrefix(".") }
    }

    /// Whether `url` is `root` or lies beneath it. Both are already resolved.
    static func isContained(_ url: URL, in root: URL) -> Bool {
        let path = url.path, base = root.path
        return path == base || path.hasPrefix(base.hasSuffix("/") ? base : base + "/")
    }

    private static func refuse(_ status: Int) -> BrowserAgentHTTP.Response {
        BrowserAgentHTTP.Response(status: status, body: Data(), contentType: "text/plain; charset=utf-8")
    }

    private static func ok(_ data: Data, contentType: String) -> BrowserAgentHTTP.Response {
        var response = BrowserAgentHTTP.Response(status: 200, body: data, contentType: contentType)
        response.headers["X-Content-Type-Options"] = "nosniff"
        return response
    }

    private static func encode(_ component: String) -> String {
        component.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? component
    }

    /// A minimal listing for a folder with no `index.html`: names only, links
    /// relative to the folder. Entries that resolve outside the root (a
    /// symlink out) or to something hidden are left out, so the listing
    /// never advertises them.
    private func listing(of directory: URL, relative: String) -> String {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
        var rows: [String] = []
        for name in names where !name.hasPrefix(".") {
            let child = directory.appendingPathComponent(name).resolvingSymlinksInPath().standardizedFileURL
            guard Self.isServable(child, in: root) else { continue }
            var isDirectory: ObjCBool = false
            FileManager.default.fileExists(atPath: child.path, isDirectory: &isDirectory)
            let slash = isDirectory.boolValue ? "/" : ""
            rows.append("<li><a href=\"\(Self.escape(Self.encode(name) + slash))\">\(Self.escape(name + slash))</a></li>")
        }
        let title = Self.escape(relative.isEmpty ? "/" : relative)
        return "<!doctype html><meta charset=\"utf-8\"><title>\(title)</title><h1>\(title)</h1><ul>\(rows.joined())</ul>"
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    // MARK: - What a click may claim

    /// Above this, a text file with no known type is left to the terminal:
    /// the page would render all of it.
    static let maxClickableTextBytes = 10_000_000

    /// How much of a file is read to tell whether it is text.
    private static let sniffLength = 64 * 1024

    /// Whether a click on `path` may open it in the browser.
    ///
    /// A folder always may. A file may not if its name starts with a dot or
    /// the server would refuse it. A type in `mimeTypes` then may if the
    /// browser displays it. Anything else may if it is readable text and not
    /// `isPrivate`, judging the path as named and with symlinks resolved.
    /// This runs on the click, so at most `sniffLength` bytes are read, and
    /// none unless `mayRead` says the file is here; then its name decides.
    static func canShow(
        _ path: String,
        pwd: String? = nil,
        home: String = NSHomeDirectory(),
        mayRead: (URL) -> Bool = LocalContentServer.isOnThisMac
    ) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { return false }

        if isDirectory.boolValue { return true }

        let url = URL(fileURLWithPath: path).standardizedFileURL
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        let root = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        guard !url.lastPathComponent.hasPrefix("."), !resolved.lastPathComponent.hasPrefix("."),
              isServable(resolved, in: root),
              let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true
        else { return false }

        // Fonts and wasm are served for pages to load, not to be looked at.
        if let type = mimeTypes[resolved.pathExtension.lowercased()] {
            return !type.hasPrefix("font/") && type != "application/wasm"
        }
        // Only listed types could be shown before text was; a secret in home
        // (`~/.ssh/id_rsa`) is not newly put on screen.
        let homeURL = URL(fileURLWithPath: home, isDirectory: true).standardizedFileURL
        let folder = { pwd.map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL } }
        guard !isPrivate(url, home: homeURL, pwd: folder),
              !isPrivate(resolved, home: homeURL.resolvingSymlinksInPath().standardizedFileURL,
                         pwd: { folder()?.resolvingSymlinksInPath().standardizedFileURL })
        else { return false }
        // The page renders all of it, so a huge log is left to the terminal.
        guard (values.fileSize ?? 0) <= maxClickableTextBytes else { return false }
        guard mayRead(resolved) else {
            return UTType(filenameExtension: resolved.pathExtension)?.conforms(to: .text) ?? false
        }
        guard let handle = try? FileHandle(forReadingFrom: resolved) else { return false }
        defer { try? handle.close() }
        do {
            return textType(try handle.read(upToCount: sniffLength) ?? Data()) != nil
        } catch {
            return false
        }
    }

    /// On a local volume and, if it is in iCloud, downloaded: reading it will
    /// not wait on a network.
    static func isOnThisMac(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.volumeIsLocalKey, .ubiquitousItemDownloadingStatusKey])
        else { return false }
        return values.volumeIsLocal == true && values.ubiquitousItemDownloadingStatus != .notDownloaded
    }

    /// In a hidden folder directly in `home` (`~/.ssh`, `~/.aws`) that the
    /// thread's folder `pwd` is not also in. `pwd` is only looked at then:
    /// resolving it can hang on a dead network mount.
    private static func isPrivate(_ url: URL, home: URL, pwd: () -> URL?) -> Bool {
        guard isContained(url, in: home),
              let top = url.path.dropFirst(home.path.count).split(separator: "/").first,
              top.hasPrefix(".")
        else { return false }
        guard let pwd = pwd() else { return true }
        return !isContained(pwd, in: home.appendingPathComponent(String(top)))
    }

    /// The plain-text content type for `data`, or nil when it is not text,
    /// judged by its first `sniffLength` bytes. Text in another 8-bit or
    /// multi-byte encoding claims no charset, so the browser picks one.
    private static func textType(_ data: Data) -> String? {
        let head = data.prefix(sniffLength)
        if head.starts(with: [0xFF, 0xFE]) { return "text/plain; charset=utf-16le" }
        if head.starts(with: [0xFE, 0xFF]) { return "text/plain; charset=utf-16be" }
        // UTF-16 without a mark is full of NULs, so it counts as not text.
        guard !head.contains(0) else { return nil }
        // The cut may fall inside a character, which is at most 4 bytes.
        let slack = head.count < data.count ? 3 : 0
        let isUTF8 = (0...slack).contains { String(data: head.dropLast($0), encoding: .utf8) != nil }
        return isUTF8 ? "text/plain; charset=utf-8" : "text/plain"
    }

    // MARK: - MIME

    private static let mimeTypes: [String: String] = [
        "html": "text/html; charset=utf-8", "htm": "text/html; charset=utf-8",
        "css": "text/css; charset=utf-8",
        "js": "text/javascript; charset=utf-8", "mjs": "text/javascript; charset=utf-8",
        "json": "application/json; charset=utf-8", "map": "application/json; charset=utf-8",
        "txt": "text/plain; charset=utf-8", "md": "text/plain; charset=utf-8",
        "svg": "image/svg+xml", "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg",
        "gif": "image/gif", "webp": "image/webp", "avif": "image/avif", "ico": "image/x-icon",
        "woff": "font/woff", "woff2": "font/woff2", "ttf": "font/ttf", "otf": "font/otf",
        "wasm": "application/wasm", "xml": "application/xml", "pdf": "application/pdf",
        "mp4": "video/mp4", "webm": "video/webm", "mp3": "audio/mpeg", "wav": "audio/wav",
    ]

    static func mimeType(forExtension ext: String) -> String {
        mimeTypes[ext.lowercased()] ?? "application/octet-stream"
    }
}
