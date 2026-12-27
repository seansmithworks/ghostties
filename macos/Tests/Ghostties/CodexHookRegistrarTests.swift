import Foundation
import Testing
@testable import Ghostty

/// Coverage for `CodexHookRegistrar.register(hooksJSONPath:scriptPath:)`:
/// append-only, idempotent, and malformed/missing-file safe. Every test
/// works against a temp file and a private defaults suite — never
/// `~/.codex/hooks.json` or a real Ghostties defaults domain.
final class CodexHookRegistrarTests {
    private let suiteName = "ghostties.tests.codex-hook.\(UUID().uuidString)"
    private let defaults: UserDefaults

    init() { defaults = UserDefaults(suiteName: suiteName)! }
    deinit { defaults.removePersistentDomain(forName: suiteName) }

    private func tempPath() -> String {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("CodexHookRegistrarTests-\(UUID().uuidString)")
            .appendingPathComponent("hooks.json")
            .path
    }

    private func readJSON(_ path: String) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    @Test func createsHooksJSONWhenAbsent() {
        let path = tempPath()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }

        let ok = CodexHookRegistrar.register(hooksJSONPath: path, scriptPath: "/scripts/ghostties-status.sh", defaults: defaults)
        #expect(ok)
        #expect(FileManager.default.fileExists(atPath: path))

        let root = readJSON(path)
        let hooks = root?["hooks"] as? [String: Any]
        for event in CodexHookRegistrar.events {
            #expect(hooks?[event] != nil, "missing event \(event)")
        }
    }

    @Test func isIdempotentOnASecondRegister() throws {
        let path = tempPath()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }

        #expect(CodexHookRegistrar.register(hooksJSONPath: path, scriptPath: "/scripts/ghostties-status.sh", defaults: defaults))
        #expect(CodexHookRegistrar.register(hooksJSONPath: path, scriptPath: "/scripts/ghostties-status.sh", defaults: defaults))

        let root = readJSON(path)
        let hooks = try #require(root?["hooks"] as? [String: Any])
        let stopEntries = try #require(hooks["Stop"] as? [[String: Any]])
        #expect(stopEntries.count == 1, "registering twice must not duplicate the entry")
    }

    @Test func appendsAfterExistingEntriesWithoutModifyingThem() throws {
        let path = tempPath()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }

        let dir = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

        let existing = """
        {"hooks":{"Stop":[{"matcher":"","hooks":[{"type":"command","command":["/usr/bin/some-other-hook"],"async":true}]}]}}
        """
        try existing.write(toFile: path, atomically: true, encoding: .utf8)

        #expect(CodexHookRegistrar.register(hooksJSONPath: path, scriptPath: "/scripts/ghostties-status.sh", defaults: defaults))

        let root = readJSON(path)
        let hooks = try #require(root?["hooks"] as? [String: Any])
        let stopEntries = try #require(hooks["Stop"] as? [[String: Any]])

        #expect(stopEntries.count == 2, "the pre-existing entry must survive, with Ghostties' appended")

        let firstCommand = ((stopEntries[0]["hooks"] as? [[String: Any]])?.first?["command"] as? [String])?.first
        #expect(firstCommand == "/usr/bin/some-other-hook", "existing entry must stay at index 0, unreordered")

        #expect(command(stopEntries[1]) as? String == expected, "Ghostties' entry must be appended, not prepended")
    }

    @Test func leavesAMalformedFileUntouched() throws {
        let path = tempPath()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }

        let dir = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let malformed = "{ this is not valid json"
        try malformed.write(toFile: path, atomically: true, encoding: .utf8)

        let ok = CodexHookRegistrar.register(hooksJSONPath: path, scriptPath: "/scripts/ghostties-status.sh", defaults: defaults)

        #expect(!ok)
        let contents = try String(contentsOfFile: path, encoding: .utf8)
        #expect(contents == malformed, "a malformed file must be left byte-for-byte untouched, never overwritten")
    }

    @Test func neverWritesATrustOrBypassKey() throws {
        let path = tempPath()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }

        #expect(CodexHookRegistrar.register(hooksJSONPath: path, scriptPath: "/scripts/ghostties-status.sh", defaults: defaults))

        let contents = try String(contentsOfFile: path, encoding: .utf8)
        #expect(!contents.contains("trusted_hash"))
        #expect(!contents.contains("hooks.state"))
        #expect(!contents.contains("dangerously-bypass"))
    }

    private let script = "/scripts/ghostties-status.sh"

    private func write(_ text: String, to path: String) throws {
        try FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    /// What we write: one shell string. Codex rejects the whole file if any
    /// `command` is an array.
    private let expected = "[ -x '/scripts/ghostties-status.sh' ] && '/scripts/ghostties-status.sh' codex || true"

    /// The array form v1 wrote, which broke every Codex hook.
    private let v1Array = #"["/bin/sh","-c","[ -x \"$1\" ] && \"$1\" codex || true","sh","/scripts/ghostties-status.sh"]"#

    private func command(_ entry: [String: Any]) -> Any? {
        (entry["hooks"] as? [[String: Any]])?.first?["command"]
    }

    private func entries(_ path: String, _ event: String) throws -> [[String: Any]] {
        try #require((readJSON(path)?["hooks"] as? [String: Any])?[event] as? [[String: Any]])
    }

    @Test func everyCommandInAFreshFileIsAString() throws {
        let path = tempPath()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        #expect(CodexHookRegistrar.register(hooksJSONPath: path, scriptPath: script, defaults: defaults))
        for event in CodexHookRegistrar.events {
            let entry = try #require(try entries(path, event).first)
            #expect(command(entry) as? String == expected, "\(event)")
            #expect((entry["hooks"] as? [[String: Any]])?.first?["async"] as? Bool == true)
        }
    }

    @Test func v1ArrayEntryBecomesAStringInPlaceForAnAlreadyFlaggedInstall() throws {
        let path = tempPath()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        try write("""
        {"other":{"keep":1},"hooks":{"Stop":[
          {"matcher":"a","hooks":[{"type":"command","command":"echo a"}]},
          {"matcher":"","hooks":[{"type":"command","command":\(v1Array),"async":true,"timeout":5}]},
          {"matcher":"x","hooks":[{"type":"command","command":["/usr/bin/other","codex"]}]},
          {"matcher":"y","hooks":[{"type":"command","command":["/bin/sh","-c","mine","sh","/scripts/ghostties-status.sh"]}]}
        ],"Custom":[{"hooks":[{"type":"command","command":"echo c"}]}]}}
        """, to: path)
        defaults.set(true, forKey: CodexHookRegistrar.registeredKey)

        #expect(CodexHookRegistrar.register(hooksJSONPath: path, scriptPath: script, defaults: defaults))

        let stop = try entries(path, "Stop")
        #expect(stop.count == 4)
        #expect(command(stop[0]) as? String == "echo a")
        #expect(command(stop[1]) as? String == expected, "rewritten at the same position")
        #expect((stop[1]["hooks"] as? [[String: Any]])?.first?["timeout"] as? Int == 5)
        #expect(command(stop[2]) as? [String] == ["/usr/bin/other", "codex"], "not ours")
        #expect(command(stop[3]) as? [String] == ["/bin/sh", "-c", "mine", "sh", script], "not ours")
        #expect(command(try entries(path, "Custom")[0]) as? String == "echo c")
        #expect((readJSON(path)?["other"] as? [String: Int]) == ["keep": 1])
        #expect((readJSON(path)?["hooks"] as? [String: Any])?["PreToolUse"] == nil, "a removed hook stays removed")
    }

    @Test func aStringAlreadyGuardedOrWithOtherArgumentsIsLeftAlone() throws {
        let path = tempPath()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        let body = #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"[ -x '/o/ghostties-status.sh' ] && '/o/ghostties-status.sh' codex || true"}]},{"hooks":[{"type":"command","command":"/scripts/ghostties-status.sh codex; echo mine"}]}]}}"#
        try write(body, to: path)
        defaults.set(true, forKey: CodexHookRegistrar.registeredKey)
        #expect(CodexHookRegistrar.register(hooksJSONPath: path, scriptPath: script, defaults: defaults))
        #expect(try String(contentsOfFile: path, encoding: .utf8) == body)
    }

    @Test func repairRewritesAndNeverAdds() throws {
        let path = tempPath()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        try write("""
        {"hooks":{"Stop":[{"matcher":"","hooks":[{"type":"command","command":["/scripts/ghostties-status.sh","codex"]}]}]}}
        """, to: path)

        #expect(CodexHookRegistrar.repair(hooksJSONPath: path, scriptPath: script))

        #expect(command(try entries(path, "Stop")[0]) as? String == expected)
        #expect((readJSON(path)?["hooks"] as? [String: Any])?.count == 1)
        #expect(!defaults.bool(forKey: CodexHookRegistrar.registeredKey), "a later Codex launch may still add")
    }

    @Test func repairCreatesNothingWhenThereIsNoFile() {
        let path = tempPath()
        #expect(CodexHookRegistrar.repair(hooksJSONPath: path, scriptPath: script))
        #expect(!FileManager.default.fileExists(atPath: (path as NSString).deletingLastPathComponent))
    }

    @Test func repairWritesThroughASymlinkedFile() throws {
        let path = tempPath()
        let dir = (path as NSString).deletingLastPathComponent
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let target = dir + "/dotfiles/hooks.json"
        try write("""
        {"hooks":{"Stop":[{"hooks":[{"type":"command","command":["/scripts/ghostties-status.sh","codex"]}]}]}}
        """, to: target)
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: target)

        #expect(CodexHookRegistrar.repair(hooksJSONPath: path, scriptPath: script))

        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: path) == target, "still a link")
        #expect(command(try entries(target, "Stop")[0]) as? String == expected)
    }

    @Test func repairRewritesAgainWhenAnOlderBuildBringsTheArrayBack() throws {
        let path = tempPath()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        let old = #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":["/scripts/ghostties-status.sh","codex"]}]}]}}"#
        for pass in 1...2 {
            try write(old, to: path)
            #expect(CodexHookRegistrar.repair(hooksJSONPath: path, scriptPath: script))
            #expect(command(try entries(path, "Stop")[0]) as? String == expected, "pass \(pass)")
        }
    }

    @Test func repairWithNothingToRewriteLeavesTheFileUntouched() throws {
        let path = tempPath()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        // Not how we would serialize it, so any rewrite would change the bytes.
        let body = #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"[ -x '/o/ghostties-status.sh' ] && '/o/ghostties-status.sh' codex || true"}]},{"hooks":[{"type":"command","command":["/usr/bin/other"]}]}]}}"#
        try write(body, to: path)
        let past = Date(timeIntervalSince1970: 1_000_000)
        try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: path)

        #expect(CodexHookRegistrar.repair(hooksJSONPath: path, scriptPath: script))

        #expect(try String(contentsOfFile: path, encoding: .utf8) == body)
        #expect(try FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date == past)
    }

    @Test func theWrittenStringRunsFromAPathWithASpaceAndAQuote() throws {
        let path = tempPath()
        let dir = (path as NSString).deletingLastPathComponent
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let fake = dir + "/it's a dir/ghostties-status.sh"
        try write("#!/bin/sh\nprintf '%s|' \"$1\"; cat\n", to: fake)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake)
        #expect(CodexHookRegistrar.register(hooksJSONPath: path, scriptPath: fake, defaults: defaults))
        let line = try #require(command(try entries(path, "Stop")[0]) as? String)

        func run() throws -> (Int32, String) {
            let p = Process(), input = Pipe(), output = Pipe()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", line]
            p.standardInput = input
            p.standardOutput = output
            p.standardError = output
            try p.run()
            input.fileHandleForWriting.write(Data("payload".utf8))
            try input.fileHandleForWriting.close()
            let out = output.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (p.terminationStatus, String(decoding: out, as: UTF8.self))
        }
        #expect(try run() == (0, "codex|payload"))
        try FileManager.default.removeItem(atPath: fake)
        #expect(try run() == (0, ""), "silent no-op once the script is gone")
    }

    @Test func migratesAnOldUnguardedEntryInPlaceAndLeavesOthersIntact() throws {
        let path = tempPath()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        try write("""
        {"hooks":{"Stop":[{"matcher":"","hooks":[{"type":"command","command":["/scripts/ghostties-status.sh","codex"],"async":true}]},
                          {"matcher":"x","hooks":[{"type":"command","command":["/usr/bin/other"],"async":true}]}]}}
        """, to: path)
        // Registered on an earlier version: only the migration is outstanding.
        defaults.set(true, forKey: CodexHookRegistrar.registeredKey)

        #expect(CodexHookRegistrar.register(hooksJSONPath: path, scriptPath: script, defaults: defaults))

        let hooks = try #require(readJSON(path)?["hooks"] as? [String: Any])
        let stop = try #require(hooks["Stop"] as? [[String: Any]])
        #expect(stop.count == 2)
        #expect(command(stop[0]) as? String == expected, "rewritten at the same position")
        let second = (stop[1]["hooks"] as? [[String: Any]])?.first?["command"] as? [String]
        #expect(second == ["/usr/bin/other"])
        #expect(hooks["PreToolUse"] == nil, "migration must not add entries to other events")
    }

    @Test func migrationIsIdempotent() throws {
        let path = tempPath()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        #expect(CodexHookRegistrar.register(hooksJSONPath: path, scriptPath: script, defaults: defaults))
        let first = try #require(FileManager.default.contents(atPath: path))
        defaults.removeObject(forKey: CodexHookRegistrar.registeredKey)
        #expect(CodexHookRegistrar.register(hooksJSONPath: path, scriptPath: script, defaults: defaults))
        #expect(try #require(FileManager.default.contents(atPath: path)) == first)
    }

    @Test func removedHookIsNotReAddedOnALaterLaunch() throws {
        let path = tempPath()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        #expect(CodexHookRegistrar.register(hooksJSONPath: path, scriptPath: script, defaults: defaults))
        #expect(defaults.bool(forKey: CodexHookRegistrar.registeredKey))

        let removed = #"{"hooks":{}}"#
        try write(removed, to: path)

        #expect(CodexHookRegistrar.register(hooksJSONPath: path, scriptPath: script, defaults: defaults))
        #expect(try String(contentsOfFile: path, encoding: .utf8) == removed)
    }

    @Test func firstLaunchAfterUpgradeRewritesInPlaceTopsUpAndIsThenANoOp() throws {
        let path = tempPath()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        try write("""
        {"hooks":{"Stop":[{"matcher":"","hooks":[{"type":"command","command":["/usr/bin/other"],"async":true}]},
                          {"matcher":"","hooks":[{"type":"command","command":["/scripts/ghostties-status.sh","codex"],"async":true}]}],
                  "SessionStart":[{"matcher":"","hooks":[{"type":"command","command":["/scripts/ghostties-status.sh","codex"],"async":true}]}]}}
        """, to: path)
        // No flags set: an install that predates both.
        #expect(CodexHookRegistrar.register(hooksJSONPath: path, scriptPath: script, defaults: defaults))

        let hooks = try #require(readJSON(path)?["hooks"] as? [String: Any])
        let stop = try #require(hooks["Stop"] as? [[String: Any]])
        #expect(stop.count == 2)
        #expect(command(stop[0]) as? [String] == ["/usr/bin/other"])
        #expect(command(stop[1]) as? String == expected, "rewritten in place")
        for event in CodexHookRegistrar.events {
            let entries = try #require(hooks[event] as? [[String: Any]], "\(event) topped up")
            #expect(entries.contains { command($0) as? String == expected })
        }
        #expect((try #require(hooks["SessionStart"] as? [[String: Any]])).count == 1)
        #expect(defaults.bool(forKey: CodexHookRegistrar.registeredKey))

        let first = try #require(FileManager.default.contents(atPath: path))
        #expect(CodexHookRegistrar.register(hooksJSONPath: path, scriptPath: script, defaults: defaults))
        #expect(try #require(FileManager.default.contents(atPath: path)) == first)
    }

    @Test func unrelatedHookMentioningTheScriptNameIsLeftUntouched() throws {
        let path = tempPath()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        try write(#"{"hooks":{"Stop":[{"matcher":"","hooks":[{"type":"command","command":["tail","/tmp/ghostties-status.sh.log"]}]}]}}"#, to: path)
        defaults.set(true, forKey: CodexHookRegistrar.registeredKey)
        #expect(CodexHookRegistrar.register(hooksJSONPath: path, scriptPath: script, defaults: defaults))
        let stop = try #require((readJSON(path)?["hooks"] as? [String: Any])?["Stop"] as? [[String: Any]])
        #expect((stop[0]["hooks"] as? [[String: Any]])?.first?["command"] as? [String] == ["tail", "/tmp/ghostties-status.sh.log"])
    }

    @Test func malformedFileIsLeftByteIdenticalOnTheRepairPath() throws {
        let path = tempPath()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        let bad = "{ not json"
        try write(bad, to: path)
        defaults.set(true, forKey: CodexHookRegistrar.registeredKey)
        #expect(!CodexHookRegistrar.register(hooksJSONPath: path, scriptPath: script, defaults: defaults))
        #expect(try String(contentsOfFile: path, encoding: .utf8) == bad)
    }

    private func stopFile(_ command: Any) throws -> String {
        let data = try JSONSerialization.data(
            withJSONObject: ["hooks": ["Stop": [["hooks": [["type": "command", "command": command]]]]]])
        return try #require(String(bytes: data, encoding: .utf8))
    }

    @Test(arguments: [
        "/Users/x/dotfiles/ghostties-status.sh",
        "~/fork/ghostties-status.sh codex",
        "\"$HOME\"/.ghostties/hooks/ghostties-status.sh codex",
    ])
    func repairLeavesAStringWeNeverWroteAlone(line: String) throws {
        let path = tempPath()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        try write(try stopFile(line), to: path)
        #expect(CodexHookRegistrar.repair(hooksJSONPath: path, scriptPath: script))
        #expect(command(try entries(path, "Stop")[0]) as? String == line)
    }

    @Test func repairLeavesAOneWordListWeNeverWroteAlone() throws {
        let path = tempPath()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        try write(try stopFile(["/Users/x/dotfiles/ghostties-status.sh"]), to: path)
        #expect(CodexHookRegistrar.repair(hooksJSONPath: path, scriptPath: script))
        #expect(command(try entries(path, "Stop")[0]) as? [String] == ["/Users/x/dotfiles/ghostties-status.sh"])
    }

    /// Hand-made from the old list, and what we write now. Fresh defaults
    /// (another build) must count both as registered.
    @Test(arguments: [
        #"/bin/sh -c '[ -x "$1" ] && "$1" codex || true' sh /Users/x/.ghostties/hooks/ghostties-status.sh"#,
        #"/bin/sh -c '[ -x "$1" ] && "$1" codex || true' sh '/Users/x y/.ghostties/hooks/ghostties-status.sh'"#,
        CodexHookRegistrar.guardedCommand(scriptPath: "/Users/x/it's a dir/ghostties-status.sh"),
    ])
    func aStringOfOursIsNeitherDuplicatedNorRewritten(line: String) throws {
        let path = tempPath()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        try write(try stopFile(line), to: path)

        #expect(CodexHookRegistrar.register(hooksJSONPath: path, scriptPath: script, defaults: defaults))
        #expect(CodexHookRegistrar.repair(hooksJSONPath: path, scriptPath: script))

        let stop = try entries(path, "Stop")
        #expect(stop.count == 1)
        #expect(command(stop[0]) as? String == line)
    }

    @Test(arguments: [
        #"{"hooks":{"Stop":["mine",{"hooks":[{"type":"command","command":"echo a"}]}]}}"#,
        #"{"hooks":"mine"}"#,
        #"{"hooks":["mine"]}"#,
        #"{"hooks":{"Stop":{"mine":true}}}"#,
    ])
    func registerRefusesAShapeItWouldHaveToReplace(body: String) throws {
        let path = tempPath()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        try write(body, to: path)
        #expect(!CodexHookRegistrar.register(hooksJSONPath: path, scriptPath: script, defaults: defaults))
        #expect(try String(contentsOfFile: path, encoding: .utf8) == body)
        #expect(!defaults.bool(forKey: CodexHookRegistrar.registeredKey), "a later launch may still add")
    }

    @Test func slashesAreWrittenUnescaped() throws {
        let path = tempPath()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        try write(#"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"/usr/bin/mine"}]}]}}"#, to: path)
        #expect(CodexHookRegistrar.register(hooksJSONPath: path, scriptPath: script, defaults: defaults))
        let contents = try String(contentsOfFile: path, encoding: .utf8)
        #expect(contents.contains("/usr/bin/mine"))
        #expect(!contents.contains(#"\/"#))
    }
}
