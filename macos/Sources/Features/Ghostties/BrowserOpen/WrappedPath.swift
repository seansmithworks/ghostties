import Foundation

/// A path a program broke over several rows itself, as Claude Code does in a
/// narrow terminal: each break is a newline and an indent, so to the engine
/// every piece is a line of its own.
struct WrappedPath: Equatable {
    /// The pieces put back together. Nothing here has checked that it exists.
    let text: String
    /// Whether every break came where the row had run out of room, as a wrap
    /// does. A folder with its contents listed under it doesn't.
    let fillsRows: Bool

    /// Rows one path may cover.
    static let maxRows = 8
    /// Columns a program may leave empty at the right of a row it wrapped.
    private static let spareColumns = 8

    /// Every path the text at `column` of `row` could be a piece of, the most
    /// rows first. `line` is a row's text, nil off the screen; `column`
    /// counts characters.
    static func candidates(row: Int, column: Int, columns: Int, line: (Int) -> String?) -> [WrappedPath] {
        guard let here = line(row).flatMap({ Piece($0, .column(column)) }) else { return [] }
        var pieces = [here]
        var top = row
        while pieces[0].continues, pieces.count < maxRows,
              let above = line(top - 1).flatMap({ Piece($0, .last) }) {
            pieces.insert(above, at: 0)
            top -= 1
        }
        let at = row - top
        while let last = pieces.last, last.breaks, pieces.count < maxRows,
              let below = line(top + pieces.count).flatMap({ Piece($0, .first) }), below.continues {
            pieces.append(below)
        }

        var found: [WrappedPath] = []
        for count in stride(from: pieces.count, to: 1, by: -1) {
            for start in max(0, at - count + 1)...at where start + count <= pieces.count {
                let run = pieces[start..<start + count]
                let text = withoutPunctuation(run.map(\.text).joined())
                guard text.contains("/"), !text.contains("://") else { continue }
                found.append(WrappedPath(
                    text: text,
                    fillsRows: zip(run, run.dropFirst()).allSatisfy {
                        $0.rowLength + $1.text.count > columns - spareColumns
                    }))
            }
        }
        return found
    }

    /// One row's run of text without spaces.
    private struct Piece {
        let text: String
        let rowLength: Int
        /// It is the first thing on an indented row, so it may carry on from
        /// the row above;
        let continues: Bool
        /// it is the last thing on its row, so the row below may carry it on.
        let breaks: Bool

        enum Run {
            case first, last
            /// The one around this character.
            case column(Int)
        }

        init?(_ line: String, _ run: Run) {
            var row = Array(line)
            while row.last?.isWhitespace == true { row.removeLast() }
            guard let first = row.firstIndex(where: { !$0.isWhitespace }) else { return nil }
            let inside = switch run {
            case .first: first
            case .last: row.count - 1
            case let .column(column): column
            }
            guard row.indices.contains(inside), !row[inside].isWhitespace else { return nil }
            let start = row[..<inside].lastIndex(where: \.isWhitespace).map { $0 + 1 } ?? 0
            let end = row[inside...].firstIndex(where: \.isWhitespace) ?? row.count
            text = String(row[start..<end])
            rowLength = row.count
            continues = start == first && first > 0
            breaks = end == row.count
        }
    }

    /// `text` out of the brackets, quotes and sentence around it:
    /// `Read(/a/b.png).` is `/a/b.png`. A bracket after the first slash is
    /// part of the path.
    private static func withoutPunctuation(_ text: String) -> String {
        let slash = text.firstIndex(of: "/") ?? text.endIndex
        let open = text[..<slash].lastIndex { "([{<\"'`".contains($0) }
        var path = open.map { text[text.index(after: $0)...] } ?? text[...]
        while let last = path.last, ".,:;!?)]}>\"'`".contains(last) { path.removeLast() }
        return String(path)
    }
}
