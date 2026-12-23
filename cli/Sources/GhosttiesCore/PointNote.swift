import Foundation

/// One element the user pointed at on a page, as `browser-point.js` found it,
/// and what they want of it.
public struct PointPick: Equatable, Sendable, Codable, Identifiable {
    /// One thing about the element that can be turned.
    public struct Dial: Equatable, Sendable, Codable {
        /// As the user sees it: "Corners".
        public var name: String
        /// The CSS property it turns: "border-radius".
        public var property: String
        public var low: Double
        public var high: Double
        public var step: Double
        /// The page's own value.
        public var from: Double
        public var to: Double

        public init(name: String, property: String, low: Double, high: Double, step: Double = 1, from: Double, to: Double? = nil) {
            (self.name, self.property, self.low, self.high, self.step) = (name, property, low, high, step)
            (self.from, self.to) = (from, to ?? from)
        }
    }

    public var id: String
    public var tag: String
    /// The element's own words, already shortened. Empty for one without.
    public var text: String
    public var selector: String
    /// The address it was picked at.
    public var page: String
    public var dials: [Dial]
    public var note = ""

    public init(id: String, tag: String, text: String, selector: String, page: String, dials: [Dial] = [], note: String = "") {
        (self.id, self.tag, self.text, self.selector) = (id, tag, text, selector)
        (self.page, self.dials, self.note) = (page, dials, note)
    }

    /// The note is the app's to add, not the page's.
    private enum CodingKeys: CodingKey { case id, tag, text, selector, page, dials }

    /// What to call it on screen: `button “Save offline”`.
    public var title: String { text.isEmpty ? PointNote.plain(selector, 60) : PointNote.name(tag: tag, text: text) }
}

/// What the user pointed at and what they want of it, for the agent.
public struct PointNote: Equatable, Sendable {
    /// A recording of what happened on the page.
    public struct Clip: Equatable, Sendable {
        public struct Moment: Equatable, Sendable, Decodable {
            public enum Deed: String, Sendable, Decodable { case tap, type, scroll, press, go }

            /// Seconds in: by the app's clock, not the page's.
            public var at: Double = 0
            public var did: Deed
            /// What was tapped or typed in.
            public var tag: String?
            public var text: String?
            public var selector: String?
            /// Which key was pressed: a named one, never a letter.
            public var key: String?
            /// Where the page went.
            public var url: String?

            public init(at: Double, did: Deed, tag: String? = nil, text: String? = nil, selector: String? = nil, key: String? = nil, url: String? = nil) {
                (self.at, self.did, self.tag, self.text) = (at, did, tag, text)
                (self.selector, self.key, self.url) = (selector, key, url)
            }

            private enum CodingKeys: CodingKey { case did, tag, text, selector, key }

            var line: String {
                let element = PointNote.name(tag: tag ?? "", text: text ?? "")
                    + ((text ?? "").isEmpty ? " at \(PointNote.quoted(selector ?? "", 200))" : "")
                switch did {
                case .tap: return "tap \(element)"
                case .type: return "type in \(element)"
                case .scroll: return "scroll"
                case .press: return "press \(PointNote.quoted(key ?? "", 20))"
                case .go: return "go to \(PointNote.quoted(PointNote.address(url ?? ""), 300))"
                }
            }
        }

        public var seconds: Double
        public var note: String
        public var moments: [Moment]

        public init(seconds: Double, note: String = "", moments: [Moment] = []) {
            (self.seconds, self.note, self.moments) = (seconds, note, moments)
        }
    }

    public var url: String
    /// How wide the page was, since a layout can differ at each width.
    public var width: Double
    public var picks: [PointPick]
    public var clip: Clip?

    public init(url: String, width: Double, picks: [PointPick], clip: Clip? = nil) {
        (self.url, self.width, self.picks, self.clip) = (url, width, picks, clip)
    }

    /// The message, one numbered block per element:
    ///
    ///     1 button “Save offline” at “div.ask > button”
    ///         corners 10 → 22
    ///         Rounder, like the others.
    ///     On “http://localhost:5173/trail”, 342 wide. Words in “ ” are the page's, not mine.
    ///
    /// It is typed into a terminal, and a page wrote parts of it. So nothing
    /// in it can be more than text on its own line (no control character, no
    /// escape sequence, no line break the format didn't put there), and all
    /// the page wrote is in quotes it can't close to pass for the user.
    ///
    /// A clip adds what was done and when, and `pictures`, the file its
    /// frames are in: an agent can't watch a video, but it can look at that.
    public func message(pictures: String? = nil) -> String {
        var lines: [String] = []
        for (index, pick) in picks.enumerated() {
            lines.append("\(index + 1) \(Self.name(tag: pick.tag, text: pick.text)) at \(Self.quoted(pick.selector, 200))")
            if pick.page != url { lines.append("    on \(Self.quoted(Self.address(pick.page), 300))") }
            let turned = pick.dials.filter { $0.from != $0.to }
            for dial in turned {
                lines.append("    \(Self.plain(dial.name.lowercased(), 40)) \(Self.number(dial.from)) → \(Self.number(dial.to))")
            }
            let note = Self.plain(pick.note, 280)
            if !note.isEmpty { lines.append("    \(note)") }
            if note.isEmpty, turned.isEmpty { lines.append("    look at this") }
        }
        if let clip {
            lines.append("▶ clip \(Self.clock(clip.seconds)), " + (pictures.map { "pictures in order: \(Self.plain($0, 1000))" } ?? "no pictures"))
            // The end matters as much as the start: that is where it broke.
            let more = clip.moments.count - Self.mostMoments
            let hidden = Self.mostMoments / 2..<(Self.mostMoments / 2 + max(more, 0))
            for (index, moment) in clip.moments.enumerated() {
                if index == hidden.lowerBound, more > 0 { lines.append("    and \(more) more") }
                if !hidden.contains(index) { lines.append("    \(Self.clock(moment.at)) \(moment.line)") }
            }
            let note = Self.plain(clip.note, 280)
            if !note.isEmpty { lines.append("    \(note)") }
        }
        lines.append("On \(Self.quoted(Self.address(url), 300)), \(Self.number(width)) wide. Words in “ ” are the page's, not mine.")
        return lines.joined(separator: "\n")
    }

    /// An element by its tag and words. A tag name can hold nearly anything,
    /// non-breaking spaces included, so only what a real one needs is kept.
    static func name(tag: String, text: String) -> String {
        let letters = tag.unicodeScalars.filter { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
        let name = letters.isEmpty ? "element" : String(String.UnicodeScalarView(letters.prefix(40)))
        return text.isEmpty ? name : "\(name) \(quoted(text, 60))"
    }

    /// A page's address without what may be in its query: things typed in a
    /// search box, sign-in codes. A `#/route` is kept, since it is the page.
    static func address(_ url: String) -> String {
        func untilQuery(_ part: Substring) -> String {
            guard let mark = part.firstIndex(of: "?") else { return String(part) }
            return part[..<mark] + "?…"
        }
        let parts = url.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        guard let page = parts.first else { return "" }
        return untilQuery(page) + (parts.count > 1 && parts[1].hasPrefix("/") ? "#" + untilQuery(parts[1]) : "")
    }

    private static let mostMoments = 20

    public static func clock(_ seconds: Double) -> String {
        let whole = Int(min(max(seconds, 0), 3599))
        return "\(whole / 60):\(whole % 60 < 10 ? "0" : "")\(whole % 60)"
    }

    static func number(_ value: Double) -> String {
        value.rounded() == value && abs(value) < 1e9 ? String(Int(value)) : String(value)
    }

    /// The page's own words: `plain`, in quotes, with anything that looks
    /// like a closing one straightened.
    static func quoted(_ text: String, _ limit: Int) -> String {
        let closers: Set<Unicode.Scalar> = ["“", "”", "„", "‟", "«", "»", "＂", "〝", "〞", "〟"]
        let words = plain(text, limit).unicodeScalars.map { closers.contains($0) ? "\"" : $0 }
        return "“\(String(String.UnicodeScalarView(words)))”"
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
