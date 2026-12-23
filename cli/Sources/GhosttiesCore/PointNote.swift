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
    public var url: String
    /// How wide the page was, since a layout can differ at each width.
    public var width: Double
    public var picks: [PointPick]

    public init(url: String, width: Double, picks: [PointPick]) {
        (self.url, self.width, self.picks) = (url, width, picks)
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
    public var message: String {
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
