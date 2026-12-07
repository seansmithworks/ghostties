import Foundation
import GhosttiesCore

// The composer's top-level verbs: words that mean a command, not a project.
// `theme` already completed through `ComposerThemeCommand`; `browser` joins
// it here so both ride the one ghost-text / Tab path
// (`ComposerThemePickerModel.ghostFullPath` -> `ComposerGhostTextField`).
// Tab accepts the ghost plus a space, per `decision_composer-tab-inserts-space`.

/// One verb the composer can complete.
struct ComposerVerb: Equatable {
    let word: String
    /// Shortest bare (unslashed) prefix that ghosts the verb. `theme` keeps
    /// its shipped 3 (`the`); `browser` starts at `b`.
    let minimumPrefix: Int

    static let theme = ComposerVerb(word: ComposerThemeCommand.word, minimumPrefix: 3)
    static let browser = ComposerVerb(word: "browser", minimumPrefix: 1)

    /// Every top-level verb, in tie-break order (first listed wins).
    static let all: [ComposerVerb] = [.theme, .browser]

    /// What VoiceOver reads for this verb's row in the list.
    var accessibilityLabel: String { "\(word), \(self == .browser ? "open a browser" : "change the theme")" }

    /// The id of this verb's row in the composer's match list.
    var optionId: UUID {
        word == Self.browser.word
            ? UUID(uuidString: "B20A5E00-0000-4000-8000-0000000B0001")!
            : UUID(uuidString: "B20A5E00-0000-4000-8000-0000000B0002")!
    }
}

enum ComposerVerbs {
    /// The ghost text to append to `text` (the rest of the verb plus a
    /// space), or nil. Collision rule, one for every verb: a project whose
    /// name starts with what is typed owns the prefix, so the verb yields
    /// and the project's own ghost shows; a leading `/` forces the verb.
    /// (Same rule `ComposerThemeCommand.parse` has always applied, so
    /// existing project names are never hijacked.)
    static func completion(text: String, projectNames: [String]) -> String? {
        guard case .some(let found) = matches(text: text, projectNames: projectNames),
              !found.projectOwnsPrefix, let verb = found.verbs.first else { return nil }
        return String(verb.word.dropFirst(found.typed.count)) + " "
    }

    /// Verbs that sit BEHIND a project in the match list: the typed prefix
    /// belongs to a project (so its ghost wins) but also starts a verb.
    /// The composer's down-arrow cycles to these after the projects, and
    /// Tab accepts whichever ghost is showing.
    static func verbsBehindProjects(text: String, projectNames: [String]) -> [ComposerVerb] {
        guard let found = matches(text: text, projectNames: projectNames), found.projectOwnsPrefix else { return [] }
        return found.verbs
    }

    private static func matches(
        text: String, projectNames: [String]
    ) -> (typed: String, verbs: [ComposerVerb], projectOwnsPrefix: Bool)? {
        var rest = Substring(text).drop(while: \.isWhitespace)
        let slashed = rest.first == "/"
        if slashed { rest = rest.dropFirst() }
        let token = rest.prefix(while: { !$0.isWhitespace })
        guard rest.dropFirst(token.count).isEmpty else { return nil }
        let typed = token.lowercased()
        guard !typed.isEmpty else { return nil }
        let owned = !slashed && projectNames.contains(where: { $0.lowercased().hasPrefix(typed) })
        let verbs = ComposerVerb.all.filter {
            $0.word.hasPrefix(typed) && $0.word != typed && typed.count >= (slashed ? 1 : $0.minimumPrefix)
        }
        guard !verbs.isEmpty else { return nil }
        return (String(token), verbs, owned)
    }
}

/// `browser <target>` in the composer: open a standalone browser.
enum ComposerBrowserCommand: Equatable {
    /// `browser` or `browser seansmith.works`. `argument` is nil when blank.
    case open(argument: String?)
    case none

    /// Same grammar and project-owns-the-prefix rule as the theme verb.
    static func parse(_ text: String, projectNames: [String] = []) -> ComposerBrowserCommand {
        var rest = Substring(text).drop(while: \.isWhitespace)
        let slashed = rest.first == "/"
        if slashed { rest = rest.dropFirst() }
        let token = rest.prefix(while: { !$0.isWhitespace })
        guard token.lowercased() == ComposerVerb.browser.word else { return .none }
        if !slashed, projectNames.contains(where: { $0.lowercased().hasPrefix(ComposerVerb.browser.word) }) {
            return .none
        }
        let tail = rest.dropFirst(token.count).trimmingCharacters(in: .whitespacesAndNewlines)
        return .open(argument: tail.isEmpty ? nil : tail)
    }

    /// What to load: nil for a blank browser. Resolution is `gt browser
    /// open`'s own (`BrowserControl.resolve`): URLs, bare domains (https;
    /// localhost and IPs http) and existing paths, relative to `directory`.
    static func target(argument: String?, directory: String) throws -> BrowserControl.Target? {
        guard let argument else { return nil }
        return try BrowserControl.resolve(argument, currentDirectory: directory)
    }
}

extension ComposerGhostTextField.KeyboardEvent {
    /// Return, with or without a highlighted row.
    var isSubmit: Bool {
        switch self {
        case .submit, .submitNoMatch: return true
        default: return false
        }
    }
}
