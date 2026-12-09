import ArgumentParser
import Foundation
import GhosttiesCore

struct ThreadCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "thread",
        abstract: "Open a thread as a new Claude tab, nested under this one in the sidebar.",
        discussion: """
        Runs `claude --name <name> [--worktree <slug>] -- <brief>` in a new Ghostties tab in
        this terminal's project, interactive, and nests it under this session in the
        sidebar (under this session's dispatcher, when this is itself a thread). The
        brief is the trailing text, or --brief-file. Prints the new session's id.

        The new tab gets its own GHOSTTIES_SESSION_ID, so its status never lands on
        this one. It also gets GHOSTTIES_PARENT_SESSION_ID (the dispatcher) and
        GHOSTTIES_THREAD_REPORT, the file to write its report to.
        """,
        aliases: ["t"]
    )

    @Option(name: .long, help: "The thread's name: its tab, its sidebar row and its Claude session name.")
    var name: String

    @Option(name: .long, help: "Run in a new git worktree with this name (claude --worktree).")
    var worktree: String?

    @Option(name: .customLong("brief-file"), help: "Read the brief from this file instead of the trailing text.")
    var briefFile: String?

    @Option(name: .long, help: "Folder the thread starts in. Default: the current folder.")
    var cwd: String?

    @Argument(help: "The brief, as text. Put it after `--` if it starts with a dash.")
    var brief: [String] = []

    func run() throws {
        print(try ThreadControl.open(name: name, briefWords: brief, briefFile: briefFile, worktree: worktree, cwd: cwd))
    }
}
