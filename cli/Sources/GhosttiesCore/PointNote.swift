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

        public init(tag: String, text: String, selector: String, note: String = "", edits: [Edit] = []) {
            (self.tag, self.text, self.selector, self.note, self.edits) = (tag, text, selector, note, edits)
        }
    }

    /// A recording of what happened on the page.
    public struct Clip: Equatable, Sendable, Decodable {
        public struct Moment: Equatable, Sendable, Decodable {
            /// Seconds in.
            public var at: Double
            /// "tap button “Save offline”".
            public var what: String

            public init(at: Double, what: String) { (self.at, self.what) = (at, what) }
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
            let tag = Self.quoted(item.tag, 40)
            let name = item.text.isEmpty ? tag : "\(tag) “\(Self.quoted(item.text, 60))”"
            lines.append("\(index + 1) \(name) (\(Self.quoted(item.selector, 200)))")
            let note = Self.plain(item.note, 280)
            for edit in item.edits {
                lines.append("    \(Self.plain(edit.name, 40)) \(Self.number(edit.from)) → \(Self.number(edit.to))")
            }
            if !note.isEmpty { lines.append("    \(note)") }
            if note.isEmpty, item.edits.isEmpty { lines.append("    look at this") }
        }
        if let clip {
            lines.append("▶ clip \(Self.clock(clip.seconds))" + (pictures.map { ", pictures in order: \(Self.plain($0, 1000))" } ?? ""))
            for moment in clip.moments.prefix(Self.mostMoments) {
                lines.append("    \(Self.clock(moment.at)) \(Self.plain(moment.what, 300))")
            }
            if clip.moments.count > Self.mostMoments {
                lines.append("    and \(clip.moments.count - Self.mostMoments) more")
            }
            let note = Self.plain(clip.note, 280)
            if !note.isEmpty { lines.append("    \(note)") }
        }
        lines.append("On \(Self.quoted(url, 300)), \(Self.number(width)) wide. Words in “ ” and ( ) are the page's, not mine.")
        return lines.joined(separator: "\n")
    }

    private static let mostMoments = 20

    static func clock(_ seconds: Double) -> String {
        let whole = Int(min(max(seconds, 0), 3599))
        return "\(whole / 60):\(whole % 60 < 10 ? "0" : "")\(whole % 60)"
    }

    private static func number(_ value: Double) -> String {
        value.rounded() == value && abs(value) < 1e9 ? String(Int(value)) : String(value)
    }

    /// The page's own words: `plain`, and unable to end the quotes around
    /// them.
    static func quoted(_ text: String, _ limit: Int) -> String {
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
