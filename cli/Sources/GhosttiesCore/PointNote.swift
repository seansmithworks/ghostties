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

    public var url: String
    /// How wide the page was, since a layout can differ at each width.
    public var width: Double
    public var items: [Item]

    public init(url: String, width: Double, items: [Item]) {
        (self.url, self.width, self.items) = (url, width, items)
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
    public var message: String {
        var lines: [String] = []
        for (index, item) in items.enumerated() {
            let tag = Self.quoted(item.tag, 40)
            let name = item.text.isEmpty ? tag : "\(tag) “\(Self.quoted(item.text, 60))”"
            lines.append("\(index + 1) \(name) (\(Self.quoted(item.selector, 200)))")
            if let page = item.page, page != url { lines.append("    on (\(Self.quoted(page, 300)))") }
            let note = Self.plain(item.note, 280)
            for edit in item.edits {
                lines.append("    \(Self.plain(edit.name, 40)) \(Self.number(edit.from)) → \(Self.number(edit.to))")
            }
            if !note.isEmpty { lines.append("    \(note)") }
            if note.isEmpty, item.edits.isEmpty { lines.append("    look at this") }
        }
        lines.append("On \(Self.quoted(url, 300)), \(Self.number(width)) wide. Words in “ ” and ( ) are the page's, not mine.")
        return lines.joined(separator: "\n")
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
