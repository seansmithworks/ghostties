import Foundation
import Testing
import GhosttiesCore
@testable import Ghostty

/// Top-level composer verbs (`browser`, `theme`) share one ghost/Tab path.
/// Collision rule under test: a project whose name starts with what is
/// typed owns the prefix; the verb yields (a leading `/` forces the verb).
@MainActor
struct ComposerVerbsTests {
    private func ghost(_ text: String, projects: [String] = []) -> String? {
        let defaults = UserDefaults(suiteName: "ghostties.tests.verbs.\(UUID().uuidString)")!
        let model = ComposerThemePickerModel(
            defaults: defaults, reload: { _ in }, appearance: { .dark }, appearanceState: { _ in .ghostties }
        )
        model.sync(text: text, projectNames: projects)
        return model.ghostFullPath(typed: text)
    }

    // (a) type-ahead
    @Test(arguments: [("b", "browser "), ("br", "browser "), ("bro", "browser "), ("BRO", "BROwser ")])
    func browserGhosts(text: String, expected: String) {
        #expect(ghost(text) == expected)
        #expect(ghost(text)?.lowercased() == "browser ")
    }

    // Regression guard: theme keeps its shipped behavior.
    @Test func themeStillGhosts() {
        #expect(ghost("the") == "theme ")
        #expect(ghost("THE") == "THEme ")
        #expect(ghost("t") == nil)
        #expect(ghost("th") == nil)
    }

    @Test func nonVerbsDoNotGhost() {
        #expect(ghost("") == nil)
        #expect(ghost("bx") == nil)
        #expect(ghost("browser") == nil)           // already complete
        #expect(ghost("browser foo") == nil)
    }

    // (b) collision: the project owns the prefix; `/` forces the verb.
    @Test func projectOwningThePrefixBeatsTheVerb() {
        #expect(ghost("bro", projects: ["brokerage"]) == nil)
        #expect(ghost("b", projects: ["Brukas"]) == nil)
        #expect(ghost("/bro", projects: ["brokerage"]) == "/browser ")
        #expect(ghost("bro", projects: ["atlas"]) == "browser ")   // unrelated project
        #expect(ghost("the", projects: ["thesis"]) == nil)
        #expect(ghost("bro", projects: ["brokerage"]) == nil)
        #expect(ComposerBrowserCommand.parse("browser x", projectNames: ["browser-kit"]) == .none)
        #expect(ComposerBrowserCommand.parse("/browser x", projectNames: ["browser-kit"]) == .open(argument: "x"))
    }

    // Verbs sit after matching projects in the match list (down-arrow order).
    @Test func verbsBehindProjectsOnlyInACollision() {
        #expect(ComposerVerbs.verbsBehindProjects(text: "b", projectNames: ["brukas"]) == [.browser])
        #expect(ComposerVerbs.verbsBehindProjects(text: "br", projectNames: ["brukas"]) == [.browser])
        #expect(ComposerVerbs.verbsBehindProjects(text: "b", projectNames: ["atlas"]).isEmpty)
        #expect(ComposerVerbs.verbsBehindProjects(text: "t", projectNames: ["tools"]).isEmpty)   // theme needs 3
        #expect(ComposerVerbs.verbsBehindProjects(text: "the", projectNames: ["thesis"]) == [.theme])
    }

    // Tab accepts ghost + space.
    @Test func tabInsertsTheVerbPlusASpace() {
        let full = ghost("bro")!
        let remainder = ComposerGhostTextField.remainderGhost(typed: "bro", fullPath: full)
        #expect("bro" + ComposerGhostTextField.nextSegment(remainder: remainder) == "browser ")
    }

    // (c) parsing
    @Test func parsesTargets() throws {
        let cwd = "/nonexistent-\(UUID().uuidString)"
        func target(_ text: String) throws -> BrowserControlTarget? {
            guard case .open(let arg) = ComposerBrowserCommand.parse(text) else { Issue.record("not browser"); return nil }
            return try ComposerBrowserCommand.target(argument: arg, directory: cwd)
        }
        #expect(try target("browser seansmith.works") == .url("https://seansmith.works"))
        #expect(try target("browser localhost:3000") == .url("http://localhost:3000"))
        #expect(try target("browser https://example.com/a") == .url("https://example.com/a"))
        #expect(try target("browser") == nil)
        #expect(try target("browser   ") == nil)
        #expect(try target("BROWSER seansmith.works") == .url("https://seansmith.works"))
        #expect(throws: (any Error).self) { try target("browser nothere.html") }
    }

    @Test func existingFileResolvesRelativeToProjectFolder() throws {
        let dir = NSTemporaryDirectory() + "verbs-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        FileManager.default.createFile(atPath: dir + "/page.html", contents: Data())
        let resolved = try ComposerBrowserCommand.target(argument: "page.html", directory: dir)
        #expect(resolved == .path((dir + "/page.html" as NSString).standardizingPath))
    }
}

private typealias BrowserControlTarget = BrowserControl.Target
