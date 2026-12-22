import AppKit
import Foundation

#if DEBUG

/// Action channel for the composer test harness. Interface fixed in
/// `capture-script-schema.md`; `GHOSTTIES_CAPTURE_SCRIPT=<json path>` is read
/// once, when the workspace window is key. Active only when
/// `CaptureFixture.isActive`. Every op calls an existing product seam and
/// every key event goes through `NSWindow.sendEvent` in-process; there is no
/// CGEvent or AX anywhere.
enum CaptureScript {

    struct Failure: Error, Equatable {
        let message: String
        init(_ message: String) { self.message = message }
    }

    struct KeySpec: Equatable {
        let key: String
        let modifiers: NSEvent.ModifierFlags
    }

    enum Step: Equatable {
        case composerOpen
        case rowPlus(project: String, option: Bool)
        case newSession
        case newSessionInstant
        case type(String)
        case key(KeySpec)
        case mark(String)
        case wait(TimeInterval)
        case pref(Bool?)
        /// Sidebar ops (Projects-tab shots). Project and session names resolve
        /// at run time against the live store; an unknown name is an error.
        case foldAll
        case fold(project: String)
        case unfold(project: String)
        case select(session: String)
        case pin(project: String)
        case unpin(project: String)
        /// Opens a browser the way `route` does, with no input.
        case browser(BrowserRoute)
        /// Browser tab and focus ops, each the call its click or key makes.
        /// `browserShortcut` runs what the Cmd-key monitor runs for `key`;
        /// `browserProbe` appends where keyboard focus is to `browser.jsonl`.
        case browserShortcut(key: String)
        case browserOpenTab(url: String)
        case browserSelectTab(index: Int)
        case browserCloseTab(index: Int)
        case browserFocusURL
        case browserCommitURL
        case browserProbe(name: String)
        /// The terminal card takes the keys back, as a click on it does.
        case terminalFocus
    }

    /// The product path the `browser` op takes: the composer's launch of the
    /// browser template, an instant create of it (a project row's
    /// Option-click "+", the tray), "Toggle Browser" (Cmd+B), or
    /// `gt browser open` from the selected terminal.
    enum BrowserRoute: String, Equatable {
        case composer, quick, toggle, agent
    }

    static let namedKeys: Set<String> = ["return", "escape", "tab", "up", "down", "left", "right", "delete"]
    static let prefKey = "newSessionOpensComposer"

    /// How long a step that opens the composer waits for its field (seconds).
    /// The contract says about 2; a test on a loaded machine may widen it.
    static var composerFocusTimeout: TimeInterval = 2

    // MARK: - Parsing

    /// Parses the whole script up front, so a bad step 7 fails before step 1
    /// runs. Throws a one-line `Failure`.
    static func parse(_ data: Data) throws -> [Step] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw Failure("script is not a JSON object")
        }
        guard let raw = root["steps"] as? [Any] else { throw Failure("missing steps array") }
        var markNames: Set<String> = []
        return try raw.enumerated().map { index, item in
            guard let dict = item as? [String: Any] else { throw Failure("step \(index): not an object") }
            do {
                let step = try parseStep(dict)
                if case .mark(let name) = step, !markNames.insert(name).inserted {
                    throw Failure("duplicate mark '\(name)'")
                }
                return step
            } catch let f as Failure { throw Failure("step \(index): \(f.message)") }
        }
    }

    /// Fields each op accepts; anything else is a typo and an error.
    private static let allowedFields: [String: Set<String>] = [
        "composer.open": ["op"], "newSession": ["op"], "newSessionInstant": ["op"],
        "rowPlus": ["op", "project", "option"], "type": ["op", "text"], "key": ["op", "key", "modifiers"],
        "mark": ["op", "name"], "wait": ["op", "seconds"], "pref": ["op", "key", "value"],
        "foldAll": ["op"], "fold": ["op", "project"], "unfold": ["op", "project"],
        "select": ["op", "session"], "pin": ["op", "project"], "unpin": ["op", "project"],
        "browser": ["op", "route"],
        "browserShortcut": ["op", "key"], "browserOpenTab": ["op", "url"],
        "browserSelectTab": ["op", "index"], "browserCloseTab": ["op", "index"],
        "browserFocusURL": ["op"], "browserCommitURL": ["op"], "browserProbe": ["op", "name"],
        "terminalFocus": ["op"],
    ]

    private static func parseStep(_ d: [String: Any]) throws -> Step {
        guard let op = d["op"] as? String else { throw Failure("missing op") }
        if let allowed = allowedFields[op], let extra = d.keys.filter({ !allowed.contains($0) }).sorted().first {
            throw Failure("unknown field '\(extra)' for op '\(op)'")
        }
        switch op {
        case "composer.open": return .composerOpen
        case "newSession": return .newSession
        case "newSessionInstant": return .newSessionInstant
        case "rowPlus":
            guard let project = d["project"] as? String, !project.isEmpty else {
                throw Failure("rowPlus needs a project string")
            }
            return .rowPlus(project: project, option: try optionalBool(d["option"], field: "option") ?? false)
        case "type":
            guard let text = d["text"] as? String else { throw Failure("type needs a text string") }
            return .type(text)
        case "key":
            guard let key = d["key"] as? String else { throw Failure("key needs a key string") }
            guard namedKeys.contains(key) || key.count == 1 else { throw Failure("unknown key '\(key)'") }
            return .key(KeySpec(key: key, modifiers: try parseModifiers(d["modifiers"])))
        case "mark":
            guard let name = d["name"] as? String, !name.isEmpty,
                  name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }),
                  !name.hasPrefix(".")
            else { throw Failure("mark needs a name of letters, digits, - _ .") }
            return .mark(name)
        case "wait":
            guard let seconds = (d["seconds"] as? NSNumber)?.doubleValue, seconds.isFinite, seconds >= 0 else {
                throw Failure("wait needs seconds >= 0")
            }
            return .wait(seconds)
        case "pref":
            guard d["key"] as? String == prefKey else { throw Failure("pref key must be \(prefKey)") }
            guard let value = d["value"] else { throw Failure("pref needs a value (true, false or null)") }
            if value is NSNull { return .pref(nil) }
            guard let bool = try optionalBool(value, field: "value") else { throw Failure("pref value must be true, false or null") }
            return .pref(bool)
        case "foldAll": return .foldAll
        case "fold": return .fold(project: try name(d, "project", op: op))
        case "unfold": return .unfold(project: try name(d, "project", op: op))
        case "pin": return .pin(project: try name(d, "project", op: op))
        case "unpin": return .unpin(project: try name(d, "project", op: op))
        case "select": return .select(session: try name(d, "session", op: op))
        case "browser":
            guard let route = (d["route"] as? String).flatMap(BrowserRoute.init(rawValue:)) else {
                throw Failure("browser needs a route: composer, quick, toggle or agent")
            }
            return .browser(route)
        case "browserShortcut": return .browserShortcut(key: try name(d, "key", op: op))
        case "browserOpenTab": return .browserOpenTab(url: try name(d, "url", op: op))
        case "browserSelectTab", "browserCloseTab":
            guard let index = (d["index"] as? NSNumber)?.intValue, index >= 0 else { throw Failure("\(op) needs an index >= 0") }
            return op == "browserSelectTab" ? .browserSelectTab(index: index) : .browserCloseTab(index: index)
        case "browserFocusURL": return .browserFocusURL
        case "browserCommitURL": return .browserCommitURL
        case "browserProbe": return .browserProbe(name: try name(d, "name", op: op))
        case "terminalFocus": return .terminalFocus
        default:
            throw Failure("unknown op '\(op)'")
        }
    }

    private static func name(_ d: [String: Any], _ field: String, op: String) throws -> String {
        guard let value = d[field] as? String, !value.isEmpty else { throw Failure("\(op) needs a \(field) string") }
        return value
    }

    private static func optionalBool(_ value: Any?, field: String) throws -> Bool? {
        guard let value else { return nil }
        // NSNumber also matches 0/1; only real JSON booleans are accepted.
        guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else {
            throw Failure("\(field) must be a boolean")
        }
        return n.boolValue
    }

    private static func parseModifiers(_ value: Any?) throws -> NSEvent.ModifierFlags {
        guard let value else { return [] }
        guard let names = value as? [String] else { throw Failure("modifiers must be an array of strings") }
        var flags: NSEvent.ModifierFlags = []
        for name in names {
            switch name {
            case "cmd": flags.insert(.command)
            case "shift": flags.insert(.shift)
            case "option": flags.insert(.option)
            case "ctrl": flags.insert(.control)
            default: throw Failure("unknown modifier '\(name)'")
            }
        }
        return flags
    }

    // MARK: - Name resolution

    /// Case-insensitive, and exactly one match: a typo or a duplicate name
    /// stops the script rather than acting on the wrong row.
    static func resolveProject(_ name: String, in projects: [Project], op: String) throws -> Project {
        let matches = projects.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        guard let project = matches.first else {
            throw Failure("\(op): no project named '\(name)' (have: \(projects.map(\.name).joined(separator: ", ")))")
        }
        guard matches.count == 1 else { throw Failure("\(op): \(matches.count) projects named '\(name)'") }
        return project
    }

    static func resolveSession(_ name: String, in sessions: [AgentSession]) throws -> AgentSession {
        let matches = sessions.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        guard let session = matches.first else { throw Failure("select: no session named '\(name)'") }
        guard matches.count == 1 else { throw Failure("select: \(matches.count) sessions named '\(name)'") }
        return session
    }

    // MARK: - Pref

    /// The only preference the script may touch. Writes the capture suite
    /// only; `nil` removes the key.
    static func applyPref(_ value: Bool?) {
        WorkspaceViewContainer.setNewSessionOpensComposerForCapture(
            value, in: CaptureFixture.defaults(fixtureActive: true))
    }

    // MARK: - Key events

    private static let keyCodes: [String: (code: UInt16, chars: String)] = [
        "return": (36, "\r"), "escape": (53, "\u{1b}"), "tab": (48, "\t"), "delete": (51, "\u{7f}"),
        "up": (126, String(UnicodeScalar(NSUpArrowFunctionKey)!)),
        "down": (125, String(UnicodeScalar(NSDownArrowFunctionKey)!)),
        "left": (123, String(UnicodeScalar(NSLeftArrowFunctionKey)!)),
        "right": (124, String(UnicodeScalar(NSRightArrowFunctionKey)!)),
    ]

    /// Sends keyDown + keyUp to `window` through `NSWindow.sendEvent`.
    @MainActor
    static func send(_ spec: KeySpec, to window: NSWindow) {
        let (code, chars) = keyCodes[spec.key] ?? (0, spec.key)
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: spec.modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: chars, charactersIgnoringModifiers: chars,
                isARepeat: false, keyCode: code
            ) else { continue }
            window.sendEvent(event)
        }
    }

    @MainActor
    static func type(_ text: String, to window: NSWindow) {
        for character in text { send(KeySpec(key: String(character), modifiers: []), to: window) }
    }

    // MARK: - Running

    @MainActor
    protocol Host: AnyObject {
        var isReady: Bool { get }
        /// These three return true when the composer is opening, so the
        /// runner can wait for its field before the next step types into it.
        func composerOpen() -> Bool
        func rowPlus(project: String, option: Bool) throws -> Bool
        func newSession() -> Bool
        func newSessionInstant()
        /// Polls (about 2s) until the composer's field is first responder.
        func waitForComposerFocus() async -> Bool
        func type(_ text: String)
        func key(_ spec: KeySpec)
        func setPref(_ value: Bool?)
        /// Sidebar ops. Each throws `Failure` for a name that matches nothing
        /// (or more than one thing), so a typo stops the script loudly.
        func foldAll()
        func setFolded(project: String, folded: Bool) throws
        func select(session: String) throws
        func setPinned(project: String, pinned: Bool) throws
        /// Opens a browser by `route`'s own product call; returns once it is
        /// asked for, not once the page has loaded.
        func openBrowser(route: BrowserRoute) async throws
        /// Browser tab and focus ops (see `Step`). `browserProbe` returns one
        /// JSON-ready record of where keyboard focus is.
        func browserStep(_ step: Step) throws -> [String: Any]?
    }

    /// Runs steps against a host and reports through files in `stateDir`:
    /// `marks.jsonl` + `marks/<name>.done` (handshake), `script.done`,
    /// `script.error`.
    @MainActor
    final class Runner {
        let host: Host
        let stateDir: URL
        let markTimeout: TimeInterval
        let pollInterval: TimeInterval

        init(host: Host, stateDir: URL, markTimeout: TimeInterval = 10, pollInterval: TimeInterval = 0.05) {
            self.host = host
            self.stateDir = stateDir
            self.markTimeout = markTimeout
            self.pollInterval = pollInterval
        }

        func writeError(_ message: String) {
            let oneLine = message.replacingOccurrences(of: "\n", with: " ")
            try? FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
            try? (oneLine + "\n").write(to: stateDir.appendingPathComponent("script.error"), atomically: true, encoding: .utf8)
        }

        /// Loads the script at `path`, parses it fully, then runs it.
        func run(scriptAt path: String) async {
            guard let data = FileManager.default.contents(atPath: path) else {
                return writeError("cannot read script at \(path)")
            }
            do { await run(try CaptureScript.parse(data)) } catch let f as Failure { writeError(f.message) } catch {}
        }

        func run(_ steps: [Step]) async {
            try? FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
            for (index, step) in steps.enumerated() {
                do { try await perform(step) } catch let f as Failure {
                    return writeError("step \(index): \(f.message)")
                } catch { return writeError("step \(index): \(error)") }
            }
            try? Data().write(to: stateDir.appendingPathComponent("script.done"))
        }

        private func perform(_ step: Step) async throws {
            switch step {
            case .composerOpen: try await awaitComposer(host.composerOpen())
            case .rowPlus(let project, let option): try await awaitComposer(try host.rowPlus(project: project, option: option))
            case .newSession: try await awaitComposer(host.newSession())
            case .newSessionInstant: host.newSessionInstant()
            case .type(let text): host.type(text)
            case .key(let spec): host.key(spec)
            case .pref(let value): host.setPref(value)
            case .foldAll: host.foldAll()
            case .fold(let project): try host.setFolded(project: project, folded: true)
            case .unfold(let project): try host.setFolded(project: project, folded: false)
            case .select(let session): try host.select(session: session)
            case .pin(let project): try host.setPinned(project: project, pinned: true)
            case .unpin(let project): try host.setPinned(project: project, pinned: false)
            case .browser(let route): try await host.openBrowser(route: route)
            case .browserShortcut, .browserOpenTab, .browserSelectTab, .browserCloseTab,
                 .browserFocusURL, .browserCommitURL, .browserProbe, .terminalFocus:
                if var record = try host.browserStep(step) {
                    record["t"] = Date().timeIntervalSince1970
                    CaptureFixture.appendLine(CaptureFixture.jsonLine(record), to: stateDir.appendingPathComponent("browser.jsonl"))
                }
            case .wait(let seconds): try await Task.sleep(for: .seconds(seconds))
            case .mark(let name): try await mark(name)
            }
        }

        private func awaitComposer(_ opening: Bool) async throws {
            guard opening else { return }
            guard await host.waitForComposerFocus() else {
                throw Failure("composer field never became first responder")
            }
        }

        private func mark(_ name: String) async throws {
            let fm = FileManager.default
            try? fm.createDirectory(at: stateDir.appendingPathComponent("marks"), withIntermediateDirectories: true)
            CaptureFixture.appendLine(
                CaptureFixture.jsonLine(["name": name, "t": Date().timeIntervalSince1970]),
                to: stateDir.appendingPathComponent("marks.jsonl"))
            let done = stateDir.appendingPathComponent("marks/\(name).done").path
            let deadline = Date().addingTimeInterval(markTimeout)
            while !fm.fileExists(atPath: done) {
                guard Date() < deadline else { throw Failure("mark '\(name)' timed out waiting for .done") }
                try await Task.sleep(for: .seconds(pollInterval))
            }
        }
    }

    /// Waits for the workspace window to be key, lets the sidebar load, then runs.
    @MainActor
    static func launch(scriptAt path: String, host: Host, stateDir: URL) async {
        let runner = Runner(host: host, stateDir: stateDir)
        let deadline = Date().addingTimeInterval(30)
        while !host.isReady {
            guard Date() < deadline else { return runner.writeError("workspace window never became key") }
            try? await Task.sleep(for: .milliseconds(100))
        }
        try? await Task.sleep(for: .seconds(1))
        await runner.run(scriptAt: path)
    }
}

extension CaptureScript.Host {
    func browserStep(_ step: CaptureScript.Step) throws -> [String: Any]? {
        throw CaptureScript.Failure("this host has no browser")
    }
}

extension Notification.Name {
    /// Posted by the script's fold ops; the sidebar views that own the fold
    /// state animate it. `object` is the window. userInfo: `projectIds`
    /// ([UUID]; every project for `foldAll`), `fold` (Bool), `selectProject`
    /// (Bool: a header click also selects the project).
    static let captureProjectFold = Notification.Name("com.seansmithdesign.ghostties.capture.projectFold")
}

extension CaptureFixture {
    /// `GHOSTTIES_CAPTURE_SCRIPT`: absolute path to the script JSON.
    static var scriptPath: String? {
        guard isActive, let raw = ProcessInfo.processInfo.environment["GHOSTTIES_CAPTURE_SCRIPT"], !raw.isEmpty else { return nil }
        return raw
    }
}

#endif
