import Foundation

/// What the user pointed at on a page and what they want of it, as
/// `browser-point.js` reports it.
public struct PointNote: Equatable, Sendable, Decodable {
    public struct Edit: Equatable, Sendable, Decodable {
        /// The dial as the user saw it: "corners".
        public var name: String
        /// The CSS property it turned: "border-radius".
        public var property: String
        public var from: Double
        public var to: Double

        public init(name: String, property: String, from: Double, to: Double) {
            (self.name, self.property, self.from, self.to) = (name, property, from, to)
        }
    }

    public struct Item: Equatable, Sendable, Decodable {
        public var tag: String
        /// The element's own words, already shortened. Empty for one without.
        public var text: String
        public var selector: String
        public var note: String
        public var edits: [Edit]
        /// The address it was picked at.
        public var page: String?

        public init(tag: String, text: String, selector: String, note: String = "", edits: [Edit] = [], page: String? = nil) {
            (self.tag, self.text, self.selector, self.note, self.edits, self.page) = (tag, text, selector, note, edits, page)
        }
    }

    /// A recording of what happened on the page.
    public struct Clip: Equatable, Sendable, Decodable {
        public struct Moment: Equatable, Sendable, Decodable {
            public enum Deed: String, Sendable, Decodable { case tap, type, scroll, press, go }

            /// Seconds in.
            public var at: Double
            public var did: Deed
            /// What was tapped or typed in.
            public var tag: String?
            public var text: String?
            public var selector: String?
            /// Which key was pressed: a named one, never a letter.
            public var key: String?
            /// Where the page went.
            public var path: String?

            public init(at: Double, did: Deed, tag: String? = nil, text: String? = nil, selector: String? = nil, key: String? = nil, path: String? = nil) {
                (self.at, self.did, self.tag, self.text) = (at, did, tag, text)
                (self.selector, self.key, self.path) = (selector, key, path)
            }

            var line: String {
                let element = PointNote.name(tag: tag ?? "", text: text ?? "", selector: selector ?? "", brief: true)
                switch did {
                case .tap: return "tap \(element)"
                case .type: return "type in \(element)"
                case .scroll: return "scroll"
                case .press: return "press \(PointNote.quoted(key ?? "", 20))"
                case .go: return "go to (\(PointNote.quoted(path ?? "", 200)))"
                }
            }
        }

        public var seconds: Double
        public var note: String
        /// Collected by `PointSession` while the clip runs, so a page that
        /// goes away mid-recording takes nothing with it.
        public var moments: [Moment] = []

        public init(seconds: Double, note: String = "", moments: [Moment] = []) {
            (self.seconds, self.note, self.moments) = (seconds, note, moments)
        }

        private enum CodingKeys: CodingKey { case seconds, note }
    }

    public var url: String
    /// How wide the page was, since a layout can differ at each width.
    public var width: Double
    public var items: [Item]
    public var clip: Clip?

    public init(url: String, width: Double, items: [Item], clip: Clip? = nil) {
        (self.url, self.width, self.items, self.clip) = (url, width, items, clip)
    }

    /// The message for the agent, one numbered block per element:
    ///
    ///     1 button “Save offline” (div.ask > button)
    ///         corners 10 → 22
    ///         Rounder, like the others.
    ///     On http://localhost:5173/trail, 342 wide. Words in “ ” and ( ) are the page's, not mine.
    ///
    /// It is typed into a terminal, and a page wrote parts of it. So nothing
    /// in it can be more than text on its own line (no control character, no
    /// escape sequence, no line break the format didn't put there), and what
    /// the page wrote can't close its own quotes to pass for the user.
    ///
    /// A clip adds what was done and when, and `pictures`, the file its
    /// frames are in: an agent can't watch a video, but it can look at that.
    public func message(pictures: String? = nil) -> String {
        var lines: [String] = []
        for (index, item) in items.enumerated() {
            lines.append("\(index + 1) \(Self.name(tag: item.tag, text: item.text, selector: item.selector))")
            if let page = item.page, page != url { lines.append("    on (\(Self.quoted(page, 300)))") }
            let note = Self.plain(item.note, 280)
            for edit in item.edits {
                lines.append("    \(Self.plain(edit.name, 40)) \(Self.number(edit.from)) → \(Self.number(edit.to))")
            }
            if !note.isEmpty { lines.append("    \(note)") }
            if note.isEmpty, item.edits.isEmpty { lines.append("    look at this") }
        }
        if let clip {
            lines.append("▶ clip \(Self.clock(clip.seconds)), " + (pictures.map { "pictures in order: \(Self.plain($0, 1000))" } ?? "no pictures"))
            // The end matters as much as the start: that is where it broke.
            let more = clip.moments.count - Self.mostMoments
            for (index, moment) in clip.moments.enumerated() {
                if more > 0, index == Self.mostMoments / 2 { lines.append("    and \(more) more") }
                if more > 0, (Self.mostMoments / 2..<Self.mostMoments / 2 + more).contains(index) { continue }
                lines.append("    \(Self.clock(moment.at)) \(moment.line)")
            }
            let note = Self.plain(clip.note, 280)
            if !note.isEmpty { lines.append("    \(note)") }
        }
        lines.append("On \(Self.quoted(url, 300)), \(Self.number(width)) wide. Words in “ ” and ( ) are the page's, not mine.")
        return lines.joined(separator: "\n")
    }

    private static let mostMoments = 20

    /// An element as the agent is told of it, all of it the page's words.
    /// `brief` leaves out the way to it when it has words to go by.
    fileprivate static func name(tag: String, text: String, selector: String, brief: Bool = false) -> String {
        let place = "(\(quoted(selector, 200)))"
        if text.isEmpty { return "\(quoted(tag, 40)) \(place)" }
        let named = "\(quoted(tag, 40)) “\(quoted(text, 60))”"
        return brief ? named : "\(named) \(place)"
    }

    static func clock(_ seconds: Double) -> String {
        let whole = Int(min(max(seconds, 0), 3599))
        return "\(whole / 60):\(whole % 60 < 10 ? "0" : "")\(whole % 60)"
    }

    private static func number(_ value: Double) -> String {
        value.rounded() == value && abs(value) < 1e9 ? String(Int(value)) : String(value)
    }

    /// The page's own words: `plain`, and unable to end the quotes around
    /// them.
    fileprivate static func quoted(_ text: String, _ limit: Int) -> String {
        plain(text, limit).replacingOccurrences(of: "“", with: "\"").replacingOccurrences(of: "”", with: "\"")
    }

    /// `text` on one line with every control and invisible character gone, at
    /// most `limit` scalars (not characters: one letter can carry thousands
    /// of accents).
    static func plain(_ text: String, _ limit: Int) -> String {
        var kept = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: kept.append(" ")
            case .format, .surrogate, .privateUse, .unassigned: continue
            default: if !scalar.properties.isDefaultIgnorableCodePoint { kept.append(scalar) }
            }
        }
        let flat = String(kept).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard flat.unicodeScalars.count > limit else { return flat }
        return String(String.UnicodeScalarView(flat.unicodeScalars.prefix(limit - 1))) + "…"
    }
}
