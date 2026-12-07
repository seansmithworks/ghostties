import Foundation

/// The client side of `gt browser open`: works out what to open, finds the
/// app in the terminal's environment, asks it to open that beside this
/// terminal, and reports the answer.
///
/// Two app builds answer. The Release app opens the browser and says which
/// one; the Debug app also hands back a CDP gateway for driving the page, and
/// `gt` prints that reply as JSON. Outside a Ghostties terminal there is no
/// app to ask, so `gt` opens the default browser instead (unless told not to).
public enum BrowserControl {
    /// Environment variable names the app stamps into every terminal it spawns.
    public enum Variable {
        /// Debug app: the CDP gateway's address and token.
        public static let endpoint = "GHOSTTIES_CDP_ENDPOINT"
        public static let token = "GHOSTTIES_BROWSER_TOKEN"
        /// Release app: the open-only endpoint's address and token.
        public static let openEndpoint = "GHOSTTIES_OPEN_ENDPOINT"
        public static let openToken = "GHOSTTIES_OPEN_TOKEN"
        public static let sessionId = "GHOSTTIES_SESSION_ID"
    }

    public enum Flavor: Equatable {
        /// The Debug app's gateway: replies with how to attach a CDP client.
        case debugGateway
        /// The Release app's open endpoint: replies with the browser's name.
        case release
    }

    public struct Connection: Equatable {
        public let endpoint: String
        public let token: String
        public let sessionId: String
        public let flavor: Flavor
    }

    /// What was asked for: a URL, or an absolute path to a file or folder.
    public enum Target: Equatable {
        case url(String)
        case path(String)
    }

    /// What `gt` prints: `stdout` on success, and an optional note on stderr.
    public struct Outcome: Equatable {
        public var stdout: String
        public var stderr: String?
    }

    /// How long the app gets to open the browser and report back.
    public static let timeout: TimeInterval = 20

    /// The message when there is no Ghostties terminal to talk to.
    public static let notInTerminalMessage =
        "browser control needs a Ghostties terminal (GHOSTTIES_SESSION_ID is not set); run this inside Ghostties, or drop --no-fallback to open your default browser"

    /// The message inside a Ghostties terminal whose app offers no browser control.
    public static let appNotReachableMessage =
        "the Ghostties app's browser control is not reachable from this terminal (no endpoint in the environment); restart the terminal or update Ghostties"

    // MARK: - Environment

    /// Reads the connection from `environment`, or nil when this is not a
    /// Ghostties terminal (or the app it belongs to offers no browser control).
    public static func connection(from environment: [String: String]) -> Connection? {
        func value(_ name: String) -> String? {
            guard let v = environment[name], !v.isEmpty else { return nil }
            return v
        }
        guard let sessionId = value(Variable.sessionId) else { return nil }
        if let endpoint = value(Variable.endpoint), let token = value(Variable.token) {
            return Connection(endpoint: endpoint, token: token, sessionId: sessionId, flavor: .debugGateway)
        }
        if let endpoint = value(Variable.openEndpoint), let token = value(Variable.openToken) {
            return Connection(endpoint: endpoint, token: token, sessionId: sessionId, flavor: .release)
        }
        return nil
    }

    // MARK: - Target

    /// Turns the argument into a URL (`http`, `https`, `about:`) or an
    /// absolute path. Relative paths and `~` resolve against `currentDirectory`
    /// and the home directory; a path that does not exist is an error.
    public static func resolve(
        _ argument: String,
        currentDirectory: String,
        fileManager: FileManager = .default
    ) throws -> Target {
        let lower = argument.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("about:") {
            return .url(argument)
        }
        var path = (argument as NSString).expandingTildeInPath
        if !path.hasPrefix("/") {
            path = (currentDirectory as NSString).appendingPathComponent(path)
        }
        path = (path as NSString).standardizingPath
        guard fileManager.fileExists(atPath: path) else {
            if let url = bareHostURL(argument) { return .url(url) }
            var message = "no such file or directory: \(path)"
            if argument.contains("://") {
                message += " (only http, https and about: URLs, or a local path, can be opened)"
            }
            throw CLIError.notFound(message)
        }
        return .path(path)
    }

    /// `https://` (or `http://` for loopback) in front of an argument that
    /// looks like a host, optionally with port, path or query; nil otherwise.
    /// A host has a dot and an alphabetic TLD of 2+ letters, or is `localhost`
    /// or an IPv4/IPv6 address.
    /// Endings that name a file, not a domain, so `report.html` is a missing
    /// file rather than a site.
    private static let fileExtensions: Set<String> = [
        "html", "htm", "xhtml", "css", "js", "mjs", "json", "xml", "txt", "md", "pdf", "svg",
        "png", "jpg", "jpeg", "gif", "webp", "avif", "ico", "heic", "mp4", "mov", "webm", "mp3",
        "wav", "zip", "swift", "ts", "tsx", "jsx", "py", "rb", "yml", "yaml", "toml", "log", "csv",
    ]

    static func bareHostURL(_ argument: String) -> String? {
        guard let first = argument.first, !"/~.".contains(first),
              !argument.contains(where: { $0.isWhitespace }) else { return nil }
        let authorityEnd = argument.firstIndex(where: { "/?#".contains($0) }) ?? argument.endIndex
        let authority = String(argument[..<authorityEnd])
        var host = authority
        if authority.hasPrefix("[") {
            guard let close = authority.firstIndex(of: "]") else { return nil }
            host = String(authority[...close])
            let rest = authority[authority.index(after: close)...]
            guard rest.isEmpty || (rest.hasPrefix(":") && rest.dropFirst().allSatisfy(\.isNumber) && rest.count > 1) else { return nil }
        } else if let colon = authority.lastIndex(of: ":") {
            let port = authority[authority.index(after: colon)...]
            guard !port.isEmpty, port.allSatisfy(\.isNumber) else { return nil }
            host = String(authority[..<colon])
        }
        let lowerHost = host.lowercased()
        let loopback = ["localhost", "127.0.0.1", "[::1]", "0.0.0.0"].contains(lowerHost)
        if !loopback {
            let labels = lowerHost.split(separator: ".", omittingEmptySubsequences: false)
            let isIPv4 = labels.count == 4 && labels.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
            let isIPv6 = lowerHost.hasPrefix("[") && lowerHost.hasSuffix("]")
            if !isIPv4 && !isIPv6 {
                guard labels.count >= 2, labels.allSatisfy({ !$0.isEmpty }),
                      let tld = labels.last, tld.count >= 2, !fileExtensions.contains(String(tld)), tld.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
            }
        }
        return (loopback ? "http://" : "https://") + argument
    }

    // MARK: - App request

    /// The request that asks the app to open `target` for this terminal.
    public static func openRequest(for connection: Connection, target: Target) throws -> URLRequest {
        let variable = connection.flavor == .debugGateway ? Variable.endpoint : Variable.openEndpoint
        guard var components = URLComponents(string: connection.endpoint) else {
            throw CLIError.usage("\(variable) is not a URL: \(connection.endpoint)")
        }
        components.path = "/ghostties/browser/open"
        guard let url = components.url else {
            throw CLIError.usage("\(variable) is not a URL: \(connection.endpoint)")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("Bearer \(connection.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: String] = ["sessionId": connection.sessionId]
        switch target {
        case .url(let value): body["url"] = value
        case .path(let value): body["path"] = value
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])
        return request
    }

    /// Turns the app's answer into the text `gt` prints, or an error carrying
    /// the app's own message.
    public static func interpret(status: Int, body: Data, flavor: Flavor, target: Target) throws -> String {
        let text = String(decoding: body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard status == 200 else {
            let message = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["error"] as? String
            throw CLIError.io(message ?? "the app answered HTTP \(status)")
        }
        switch flavor {
        case .debugGateway:
            return text
        case .release:
            let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
            let browser = object?["browser"] as? String
            // Absent means shown: older apps always showed it beside the terminal.
            let shown = object?["shown"] as? Bool ?? true
            let opened = "Opened \(label(for: target)) in \(browser ?? "a browser")"
            return shown ? "\(opened) beside this terminal" : "\(opened) \u{2014} it shows beside this terminal when you select it"
        }
    }

    /// What to call the thing that was opened: the URL itself, or a file's or
    /// folder's name.
    static func label(for target: Target) -> String {
        switch target {
        case .url(let value):
            return value
        case .path(let path):
            let name = (path as NSString).lastPathComponent
            var isDirectory: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            return exists && isDirectory.boolValue ? name + "/" : name
        }
    }

    /// Sends `request` and waits for the answer. Synchronous: a CLI has
    /// nothing else to do meanwhile.
    public static func send(_ request: URLRequest) throws -> (status: Int, body: Data) {
        let semaphore = DispatchSemaphore(value: 0)
        var result: Result<(Int, Data), Error> = .failure(CLIError.io("no answer"))
        let task = URLSession.shared.dataTask(with: request) { data, response, error in
            if let error {
                result = .failure(error)
            } else {
                result = .success(((response as? HTTPURLResponse)?.statusCode ?? 0, data ?? Data()))
            }
            semaphore.signal()
        }
        task.resume()
        semaphore.wait()
        switch result {
        case .success(let (status, body)):
            return (status, body)
        case .failure(let error):
            throw CLIError.io("could not reach the app: \(error.localizedDescription)")
        }
    }

    // MARK: - Fallback

    /// Opens `thing` (a URL or a file path) with the system's default handler.
    public static func openWithDefaultBrowser(_ thing: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = [thing]
        do {
            try process.run()
        } catch {
            throw CLIError.io("could not run /usr/bin/open: \(error.localizedDescription)")
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw CLIError.io("/usr/bin/open could not open \(thing)")
        }
    }

    /// What the default browser is asked to open for `target`: the URL, the
    /// file, or a folder's `index.html`. A folder without one cannot be shown.
    static func fallbackThing(for target: Target, fileManager: FileManager = .default) throws -> String {
        switch target {
        case .url(let value):
            return value
        case .path(let path):
            var isDirectory: ObjCBool = false
            _ = fileManager.fileExists(atPath: path, isDirectory: &isDirectory)
            guard isDirectory.boolValue else { return path }
            let index = (path as NSString).appendingPathComponent("index.html")
            guard fileManager.fileExists(atPath: index) else {
                throw CLIError.notFound("\(path) has no index.html to open in your default browser")
            }
            return index
        }
    }

    // MARK: - End to end

    /// `gt browser open <argument>` end to end. `transport` and `opener` are
    /// swappable for tests.
    public static func open(
        argument: String,
        noFallback: Bool = false,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        currentDirectory: String = FileManager.default.currentDirectoryPath,
        fileManager: FileManager = .default,
        opener: (String) throws -> Void = openWithDefaultBrowser,
        transport: (URLRequest) throws -> (status: Int, body: Data) = send
    ) throws -> Outcome {
        let target = try resolve(argument, currentDirectory: currentDirectory, fileManager: fileManager)

        guard let connection = connection(from: environment) else {
            // A session id means this IS a Ghostties terminal; the app just
            // offers nothing to talk to. Opening the default browser there
            // would be wrong, and the message must not claim otherwise.
            if let id = environment[Variable.sessionId], !id.isEmpty {
                throw CLIError.io(appNotReachableMessage)
            }
            if noFallback { throw CLIError.usage(notInTerminalMessage) }
            let thing = try fallbackThing(for: target, fileManager: fileManager)
            try opener(thing)
            return Outcome(
                stdout: "Opened \(label(for: target)) in your default browser",
                stderr: "gt: not in a Ghostties terminal, so this used your default browser"
            )
        }

        let request = try openRequest(for: connection, target: target)
        let (status, body) = try transport(request)
        return Outcome(stdout: try interpret(status: status, body: body, flavor: connection.flavor, target: target), stderr: nil)
    }
}
