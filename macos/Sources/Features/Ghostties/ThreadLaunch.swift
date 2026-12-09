import Foundation
import GhosttiesCore

/// The app side of `gt thread` (`ThreadControl`): a dispatcher's thread
/// opens as a real tab, a Claude session in the caller's project, nested
/// under the caller's dispatcher (`ThreadOutline`).
///
/// Served on the same loopback door and token as `gt browser open`: the
/// Debug gateway (`BrowserAgentGateway`) and the Release open endpoint
/// (`BrowserOpenEndpoint`) each route `ThreadControl.route` here after their
/// own Host, Origin and token checks.
enum ThreadLaunch {
    /// Answers a parsed open request. Set by `BrowserAgentControl.register`.
    typealias Handler = @Sendable (ThreadControl.Request) async -> BrowserAgentHTTP.Response

    /// The answer to an authorised request's `body`.
    static func respond(body: Data, handler: Handler?) async -> BrowserAgentHTTP.Response {
        let request: ThreadControl.Request
        switch ThreadControl.Request.parse(body: body) {
        case .success(let parsed): request = parsed
        case .failure(let error): return .json(400, ["error": message(error)])
        }
        guard let handler else { return .json(503, ["error": "thread launch is not ready"]) }
        return await handler(request)
    }

    static func message(_ error: CLIError) -> String {
        let text = error.errorDescription ?? "bad request"
        return text.hasPrefix("error: ") ? String(text.dropFirst("error: ".count)) : text
    }

    /// A thread ready to open: its session, already in the store and nested
    /// under its dispatcher, and what its tab runs.
    struct Prepared {
        let session: AgentSession
        let project: Project
        /// Claude Code, started in the request's `cwd` when it gave one.
        let template: AgentTemplate
        let dispatcherId: UUID
        let brief: String
    }

    enum Preparation {
        case ready(Prepared)
        case refused(BrowserAgentHTTP.Response)
    }

    /// Adds the thread's session to `store`, in the caller's project, with
    /// `parentSessionId` = the caller's dispatcher, or the caller itself
    /// (`ThreadOutline.parentId(forChildOpenedBy:)`): a thread's own thread
    /// lands beside it, never a third level.
    @MainActor
    static func prepare(_ request: ThreadControl.Request, store: WorkspaceStore) -> Preparation {
        guard let caller = store.sessions.first(where: { $0.id == request.callerSessionId }),
              let project = store.projects.first(where: { $0.id == caller.projectId }) else {
            return .refused(.json(404, ["error": "no such terminal session"]))
        }
        let brief: String
        switch briefText(request.brief) {
        case .success(let text): brief = text
        case .failure(let error): return .refused(.json(400, ["error": message(error)]))
        }
        var template = store.templates.first(where: { $0.id == AgentTemplate.claudeCode.id }) ?? AgentTemplate.claudeCode
        if let cwd = request.cwd {
            guard let folder = homeFolder(cwd) else {
                return .refused(.json(400, ["error": "cwd must be an existing folder inside your home folder: \(cwd)"]))
            }
            template.workingDirectory = folder
        }
        let dispatcherId = ThreadOutline.parentId(forChildOpenedBy: caller)
        let session = store.addSession(name: request.name, templateId: template.id, projectId: project.id, parentSessionId: dispatcherId)
        return .ready(Prepared(session: session, project: project, template: template, dispatcherId: dispatcherId, brief: brief))
    }

    /// `path` with symlinks resolved, when that is an existing folder at or
    /// under the user's home folder; nil otherwise.
    static func homeFolder(_ path: String, home: String = NSHomeDirectory()) -> String? {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
        let base = URL(fileURLWithPath: home).resolvingSymlinksInPath().standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDirectory), isDirectory.boolValue,
              LocalContentServer.isContained(resolved, in: base) else { return nil }
        return resolved.path
    }

    // MARK: - The tab

    /// `<claude> --name '<name>' [--worktree '<slug>'] -- '<brief>'`, every
    /// value single-quoted for the launcher script's shell. The `--` ends
    /// option parsing, so a brief that starts with "-" is the prompt, never a flag.
    static func command(claudePath: String, name: String, worktree: String?, brief: String) -> String {
        var parts = [shellQuote(claudePath), "--name", shellQuote(name)]
        if let worktree { parts += ["--worktree", shellQuote(worktree)] }
        parts += ["--", shellQuote(brief)]
        return parts.joined(separator: " ")
    }

    /// `value` as one POSIX shell word.
    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Where a thread writes its report for its dispatcher:
    /// `~/.ghostties/threads/<dispatcher id>/<thread id>.md`. The dispatcher
    /// knows both ids (its own `GHOSTTIES_SESSION_ID`, and what `gt t`
    /// printed), so it can find the file without asking.
    static func reportPath(dispatcher: UUID, thread: UUID, home: String = NSHomeDirectory()) -> String {
        (home as NSString).appendingPathComponent(".ghostties/threads/\(dispatcher.uuidString)/\(thread.uuidString).md")
    }

    /// What a thread's tab adds to its environment. Its own
    /// `GHOSTTIES_SESSION_ID` is stamped by `SessionCoordinator.spawnEnvironment`
    /// from the new session, never inherited from the caller, so the
    /// thread's hook status never lands on the dispatcher's state file.
    static func environment(dispatcher: UUID, thread: UUID, home: String = NSHomeDirectory()) -> [String: String] {
        [
            "GHOSTTIES_PARENT_SESSION_ID": dispatcher.uuidString,
            "GHOSTTIES_THREAD_REPORT": reportPath(dispatcher: dispatcher, thread: thread, home: home),
        ]
    }

    /// The brief's text: as given, or read from its file (a regular file,
    /// no larger than `ThreadControl.maxBriefBytes`).
    static func briefText(_ brief: ThreadControl.Brief, fileManager: FileManager = .default) -> Result<String, CLIError> {
        switch brief {
        case .text(let text):
            return .success(text)
        case .file(let path):
            let url = URL(fileURLWithPath: path)
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true else {
                return .failure(.notFound("no such brief file: \(path)"))
            }
            guard (values.fileSize ?? 0) <= ThreadControl.maxBriefBytes else {
                return .failure(.usage("the brief file is over \(ThreadControl.maxBriefBytes / 1024) KB"))
            }
            guard let text = try? String(contentsOf: url, encoding: .utf8),
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .failure(.usage("the brief file is empty or not UTF-8 text"))
            }
            return .success(text)
        }
    }
}
