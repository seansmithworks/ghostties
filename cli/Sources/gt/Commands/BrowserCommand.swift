import ArgumentParser
import Foundation
import GhosttiesCore

struct BrowserCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "browser",
        abstract: "Open pages in the browser inside Ghostties.",
        subcommands: [OpenSubcommand.self],
        defaultSubcommand: OpenSubcommand.self,
        aliases: ["b"]
    )

    struct OpenSubcommand: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "open",
            abstract: "Open a URL, file or folder in a browser beside this terminal.",
            discussion: """
            An http, https or about: URL opens as is. A file opens from its folder and a
            folder opens its index.html (or a listing), both served over loopback so
            scripts and styles load. Relative paths resolve against the current folder.
            Asking again navigates the same browser. The user's selection and focus are
            not touched.

            Outside a Ghostties terminal this opens your default browser instead (a
            folder needs an index.html). --no-fallback fails there instead.

            Debug builds of the app print {"endpoint","targetId","wsUrl"}: point
            Playwright's connectOverCDP at "endpoint", or a raw CDP client at "wsUrl".
            """
        )

        @Argument(help: "An http, https or about: URL, or the path to a file or folder.")
        var target: String

        @Flag(name: .customLong("no-fallback"), help: "Fail outside a Ghostties terminal instead of opening the default browser.")
        var noFallback = false

        func run() throws {
            let outcome = try BrowserControl.open(argument: target, noFallback: noFallback)
            if let note = outcome.stderr {
                FileHandle.standardError.write(Data((note + "\n").utf8))
            }
            print(outcome.stdout)
        }
    }
}
