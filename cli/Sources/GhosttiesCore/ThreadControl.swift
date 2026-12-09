import Foundation

/// `gt thread` (`gt t`): asks the Ghostties app to open a dispatcher's thread
/// as a real tab. The app opens a Claude session in the calling terminal's
/// project running `claude --name <name> [--worktree <slug>] -- <brief>`, nests
/// it under the caller's dispatcher in the sidebar (the caller, when it is
/// not itself a thread), and answers with the new session's id.
///
/// It reaches the app through the same loopback door and token as
/// `gt browser open` (`BrowserControl.connection`): the Debug app's gateway,
/// or the Release app's open endpoint. Both serve `route`.
public enum ThreadControl {
    /// The app's route.
    public static let route = "/ghostties/session/open"

    /// How long the app gets to open the tab and answer.
    public static let timeout: TimeInterval = 20

    /// The longest brief the app accepts, in bytes: a brief is a page of
    /// instructions, not a document.
    public static let maxBriefBytes = 256 * 1024

    /// The longest thread name the app accepts, in characters.
    public static let maxNameLength = 200

    /// The message when there is no Ghostties terminal to ask.
    public static let notInTerminalMessage =
        "gt thread needs a Ghostties terminal (GHOSTTIES_SESSION_ID or the app's endpoint is not set); run it inside Ghostties"

    /// One open request, as `gt` sends it and the app parses it.
    public struct Request: Equatable, Sendable {
        /// The calling terminal's `GHOSTTIES_SESSION_ID`.
        public var callerSessionId: UUID
        public var name: String
        /// The brief's text. `gt thread --brief-file` reads the file itself;
        /// the app never opens a path for a brief.
        public var brief: String
        /// `claude --worktree <slug>`; nil runs in `cwd` itself.
        public var worktree: String?
        /// Absolute; nil is the caller's project folder.
        public var cwd: String?

        public init(callerSessionId: UUID, name: String, brief: String, worktree: String? = nil, cwd: String? = nil) {
            self.callerSessionId = callerSessionId
            self.name = name
            self.brief = brief
            self.worktree = worktree
            self.cwd = cwd
        }

        /// `{"sessionId", "name", "brief", "worktree"?, "cwd"?}`.
        public func body() throws -> Data {
            var object: [String: String] = ["sessionId": callerSessionId.uuidString, "name": name, "brief": brief]
            if let worktree { object["worktree"] = worktree }
            if let cwd { object["cwd"] = cwd }
            return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        }

        /// The request in `body`, or what is wrong with it.
        public static func parse(body: Data) -> Result<Request, CLIError> {
            guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
                return .failure(.usage("body must be a JSON object"))
            }
            guard let caller = (object["sessionId"] as? String).flatMap(UUID.init(uuidString:)) else {
                return .failure(.usage("sessionId must be the calling terminal's GHOSTTIES_SESSION_ID"))
            }
            guard object["briefFile"] == nil else {
                return .failure(.usage("briefFile is not accepted: send the brief as text (gt thread --brief-file reads the file itself)"))
            }
            guard let brief = object["brief"] as? String else {
                return .failure(.usage("a thread needs a brief"))
            }
            let request = Request(
                callerSessionId: caller,
                name: (object["name"] as? String) ?? "",
                brief: brief,
                worktree: object["worktree"] as? String,
                cwd: object["cwd"] as? String
            )
            if let problem = request.problem { return .failure(.usage(problem)) }
            return .success(request)
        }

        /// What is wrong with the request's own fields, or nil.
        public var problem: String? {
            if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "a thread needs a name" }
            if name.contains(where: \.isNewline) { return "a thread's name is one line" }
            if name.count > ThreadControl.maxNameLength { return "a thread's name is at most \(ThreadControl.maxNameLength) characters" }
            if brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "a thread needs a brief" }
            if brief.utf8.count > ThreadControl.maxBriefBytes { return "the brief is over \(ThreadControl.maxBriefBytes / 1024) KB" }
            if let worktree, !ThreadControl.isValidWorktreeSlug(worktree) {
                return "worktree must be a slug: letters, digits, '.', '_' or '-', not starting with '.' or '-'"
            }
            if let cwd, !cwd.hasPrefix("/") { return "cwd must be an absolute path" }
            return nil
        }
    }

    /// A git worktree name `claude --worktree` can take safely.
    public static func isValidWorktreeSlug(_ slug: String) -> Bool {
        guard let first = slug.first, first != ".", first != "-", slug.count <= 100 else { return false }
        return slug.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
    }

    // MARK: - CLI side

    /// The request `gt thread` sends, from its arguments: `briefWords`
    /// (trailing text) or `briefFile`, never both; relative paths resolve
    /// against `currentDirectory`. A brief file is read here, in the caller's
    /// own process, and sent as text.
    public static func request(
        callerSessionId: UUID,
        name: String,
        briefWords: [String],
        briefFile: String?,
        worktree: String?,
        cwd: String?,
        currentDirectory: String,
        fileManager: FileManager = .default
    ) throws -> Request {
        func absolute(_ path: String) -> String {
            var expanded = (path as NSString).expandingTildeInPath
            if !expanded.hasPrefix("/") { expanded = (currentDirectory as NSString).appendingPathComponent(expanded) }
            return (expanded as NSString).standardizingPath
        }
        let text = briefWords.joined(separator: " ")
        let brief: String
        switch (text.isEmpty, briefFile) {
        case (false, nil): brief = text
        case (true, let file?): brief = try readBrief(at: absolute(file))
        case (false, _?): throw CLIError.usage("give the brief as text or --brief-file, not both")
        case (true, nil): throw CLIError.usage("a thread needs a brief: trailing text or --brief-file <path>")
        }
        let folder = absolute(cwd ?? currentDirectory)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: folder, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw CLIError.notFound("no such folder: \(folder)")
        }
        let request = Request(callerSessionId: callerSessionId, name: name, brief: brief, worktree: worktree, cwd: folder)
        if let problem = request.problem { throw CLIError.usage(problem) }
        return request
    }

    /// The text of the brief file at `path`: a regular file (symlinks
    /// followed), no larger than `maxBriefBytes`, UTF-8, not blank.
    static func readBrief(at path: String) throws -> String {
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true else {
            throw CLIError.notFound("no such brief file: \(path)")
        }
        guard (values.fileSize ?? 0) <= maxBriefBytes else {
            throw CLIError.usage("the brief file is over \(maxBriefBytes / 1024) KB")
        }
        guard let text = try? String(contentsOf: url, encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CLIError.usage("the brief file is empty or not UTF-8 text")
        }
        return text
    }

    /// The HTTP request for `request` over `connection`.
    public static func urlRequest(for connection: BrowserControl.Connection, request: Request) throws -> URLRequest {
        guard var components = URLComponents(string: connection.endpoint) else {
            throw CLIError.usage("the app's endpoint is not a URL: \(connection.endpoint)")
        }
        components.path = route
        guard let url = components.url else {
            throw CLIError.usage("the app's endpoint is not a URL: \(connection.endpoint)")
        }
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = timeout
        urlRequest.setValue("Bearer \(connection.token)", forHTTPHeaderField: "Authorization")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try request.body()
        return urlRequest
    }

    /// The new session's id from the app's answer, or the app's error.
    public static func interpret(status: Int, body: Data) throws -> String {
        let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        guard status == 200 else {
            throw CLIError.io((object?["error"] as? String) ?? "the app answered HTTP \(status)")
        }
        guard let id = object?["sessionId"] as? String, UUID(uuidString: id) != nil else {
            throw CLIError.io("the app did not say which session it opened")
        }
        return id
    }

    /// `gt thread` end to end; prints nothing itself. `transport` is
    /// swappable for tests.
    public static func open(
        name: String,
        briefWords: [String],
        briefFile: String?,
        worktree: String?,
        cwd: String?,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        currentDirectory: String = FileManager.default.currentDirectoryPath,
        fileManager: FileManager = .default,
        transport: (URLRequest) throws -> (status: Int, body: Data) = BrowserControl.send
    ) throws -> String {
        guard let connection = BrowserControl.connection(from: environment),
              let caller = UUID(uuidString: connection.sessionId) else {
            throw CLIError.usage(notInTerminalMessage)
        }
        let request = try request(
            callerSessionId: caller, name: name, briefWords: briefWords, briefFile: briefFile,
            worktree: worktree, cwd: cwd, currentDirectory: currentDirectory, fileManager: fileManager
        )
        let (status, body) = try transport(try urlRequest(for: connection, request: request))
        return try interpret(status: status, body: body)
    }
}
