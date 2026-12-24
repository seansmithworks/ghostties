import Foundation
import Testing
@testable import Ghostty

/// Spacing lives in one place: `SpaceRamp.swift` (DESIGN.md §5). The scan
/// covers every file in `Features/Ghostties` and fails on:
///
/// - a number in a spacing call (`.padding(`, `spacing:`,
///   `Spacer(minLength:`, `EdgeInsets(`, `.offset(`) other than a hairline (0, 0.5,
///   1). Spacing takes a token: `.padding(.horizontal, Space.s8)`.
/// - a spacing constant (a number, typed or inferred, whose name says
///   padding, inset, gap, spacing, margin, gutter or clearance) set to a
///   number other than a
///   hairline. It takes a token too: `static let gap = Space.s8`.
/// - a literal size in `.frame(` that is off the 4pt grid. Sizes aren't
///   tokens (a sheet is 420 wide), but they land on multiples of 4, or a
///   hairline or 2pt bar (0, 0.5, 1, 2).
///
/// Comments don't count (`FontSizeLintTests.withoutComments`); a call
/// split across lines still matches.
struct SpacingLintTests {
    /// Files allowed to write spacing as numbers: the ramp itself, and the
    /// type ramp, whose `leading / 2` padding is half a line height (type
    /// geometry, not a spacing choice).
    static let exempt: Set<String> = ["SpaceRamp.swift", "TypeRamp.swift"]

    /// Hairlines: allowed as a bare number anywhere.
    static let hairlines: Set<Double> = [0, 0.5, 1]

    /// Named constants that read like spacing but aren't layout. Each
    /// carries its reason.
    /// Named constants that read like spacing but aren't layout, as
    /// `File.swift:name`. Each carries its reason.
    static let constantAllowlist: Set<String> = [
        // Extra room drawn around the ghost-text glyphs so antialiasing
        // isn't clipped; a render margin, never visible as space.
        "ComposerGhostTextField.swift:glyphAntialiasMargin",
        // A contrast-ratio margin (0.02 of luminance), not points.
        "ChromeTheme.swift:margin",
        // Sean's hand-tuned Witness gap (5 -> 6 in DialKit); his eye wins
        // over the grid here. The dial still tunes it.
        "ComposerSingleLineStyle.swift:defaultGap",
    ]

    private static let featureRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/Features/Ghostties")

    private static let number = NSRegularExpression.known(pattern: #"(?<![\w.])\d+(?:\.\d+)?(?![\w.])"#)
    private static let spacingCall = NSRegularExpression.known(pattern: #"\.padding\(|\.offset\(|\bspacing:|\bSpacer\(\s*minLength:|\bN?S?EdgeInsets\("#)
    private static let frameCall = NSRegularExpression.known(pattern: #"\.frame\("#)
    private static let frameArg = NSRegularExpression.known(
        pattern: #"\b(?:width|height|minWidth|maxWidth|idealWidth|minHeight|maxHeight|idealHeight):\s*(\d+(?:\.\d+)?)\s*(?=[,)]|$)"#
    )
    private static let spacingConstant = NSRegularExpression.known(
        pattern: #"\b(?:let|var)\s+(\w*(?:[Pp]adding|[Ii]nset|[Gg]ap|[Ss]pacing|[Mm]argin|[Gg]utter|[Cc]learance)\w*)\s*(?::\s*(?:CGFloat|Double|Float|Int)\s*)?=\s*(\d+(?:\.\d+)?)\s*$"#,
        options: [.anchorsMatchLines]
    )

    private struct Source {
        let relative: String
        let code: NSString
        let lines: [String]

        func location(_ offset: Int) -> String {
            let index = code.substring(to: offset).filter { $0 == "\n" }.count
            return "\(relative):\(index + 1): \(lines[index].trimmingCharacters(in: .whitespaces))"
        }

        /// The text after `start` up to the `)`, `,` or line end that closes
        /// it at depth 0 (`spacing: 6) {` gives `6`); for a `(` call, the
        /// whole argument list, without its closing `)`.
        func argument(from start: Int, wholeCall: Bool) -> String {
            var depth = 0
            var index = start
            while index < code.length {
                let c = code.character(at: index)
                if c == 0x28 { depth += 1 }
                if c == 0x29 {
                    if depth == 0 { break }
                    depth -= 1
                }
                if (c == 0x2C || c == 0x0A) && depth == 0 && !wholeCall { break }
                if c == 0x7B && depth == 0 { break }
                index += 1
            }
            return code.substring(with: NSRange(location: start, length: index - start))
        }
    }

    private static func sources() throws -> [Source] {
        let root = featureRoot
        let enumerator = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        var found: [Source] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            let relative = String(url.path.dropFirst(root.path.count + 1))
            guard !exempt.contains(relative) else { continue }
            let code = FontSizeLintTests.withoutComments(try String(contentsOf: url, encoding: .utf8))
            found.append(Source(relative: relative, code: code as NSString, lines: code.components(separatedBy: "\n")))
        }
        return found
    }

    private static func numbers(in text: String) -> [Double] {
        let ns = text as NSString
        return number.matches(in: text, range: NSRange(location: 0, length: ns.length))
            .compactMap { Double(ns.substring(with: $0.range)) }
    }

    static func rawSpacingHits() throws -> [String] {
        var found: [String] = []
        for source in try sources() {
            let range = NSRange(location: 0, length: source.code.length)
            for match in spacingCall.matches(in: source.code as String, range: range) {
                let token = source.code.substring(with: match.range)
                let start = match.range.location + match.range.length
                let argument = source.argument(from: start, wholeCall: token.hasSuffix("("))
                let raw = numbers(in: argument).filter { !hairlines.contains($0) }
                if !raw.isEmpty { found.append(source.location(match.range.location)) }
            }
        }
        return found.sorted()
    }

    static func offGridFrameHits() throws -> [String] {
        var found: [String] = []
        for source in try sources() {
            let range = NSRange(location: 0, length: source.code.length)
            for match in frameCall.matches(in: source.code as String, range: range) {
                let args = source.argument(from: match.range.location + match.range.length, wholeCall: true)
                let ns = args as NSString
                let offGrid = frameArg.matches(in: args, range: NSRange(location: 0, length: ns.length))
                    .compactMap { Double(ns.substring(with: $0.range(at: 1))) }
                    .filter { !hairlines.contains($0) && $0 != 2 && $0.truncatingRemainder(dividingBy: 4) != 0 }
                if !offGrid.isEmpty { found.append(source.location(match.range.location)) }
            }
        }
        return found.sorted()
    }

    static func rawSpacingConstantHits() throws -> [String] {
        var found: [String] = []
        for source in try sources() {
            let range = NSRange(location: 0, length: source.code.length)
            for match in spacingConstant.matches(in: source.code as String, range: range) {
                let name = source.code.substring(with: match.range(at: 1))
                guard !constantAllowlist.contains("\(source.relative):\(name)"),
                      let value = Double(source.code.substring(with: match.range(at: 2))),
                      !hairlines.contains(value) else { continue }
                found.append(source.location(match.range.location))
            }
        }
        return found.sorted()
    }

    @Test func spaceRampFileExists() {
        #expect(FileManager.default.fileExists(atPath: Self.featureRoot.appendingPathComponent("SpaceRamp.swift").path),
                "Spacing tokens live in Features/Ghostties/SpaceRamp.swift")
    }

    @Test func noRawSpacingLiterals() throws {
        let found = try Self.rawSpacingHits()
        #expect(found.isEmpty, "Spacing takes a token from SpaceRamp.swift (`Space.s8`); only hairlines (0, 0.5, 1) may be numbers:\n\(found.joined(separator: "\n"))")
    }

    @Test func noRawSpacingConstants() throws {
        let found = try Self.rawSpacingConstantHits()
        #expect(found.isEmpty, "A spacing constant takes a token from SpaceRamp.swift (`= Space.s8`):\n\(found.joined(separator: "\n"))")
    }

    @Test func frameSizesSitOnTheGrid() throws {
        let found = try Self.offGridFrameHits()
        #expect(found.isEmpty, "Literal frame sizes land on multiples of 4 (or 0, 0.5, 1, 2):\n\(found.joined(separator: "\n"))")
    }

    /// Every token is a 2pt micro step or on the 4pt grid, and its name is
    /// its value (`s12` is 12). Read from the file, so this needs no symbol.
    @Test func rampSitsOnTheGrid() throws {
        let url = Self.featureRoot.appendingPathComponent("SpaceRamp.swift")
        let text = try String(contentsOf: url, encoding: .utf8)
        let token = try NSRegularExpression(pattern: #"static let s(\d+): CGFloat = (\d+)"#)
        let ns = text as NSString
        let matches = token.matches(in: text, range: NSRange(location: 0, length: ns.length))
        #expect(!matches.isEmpty, "SpaceRamp.swift declares no `static let sN: CGFloat = N` tokens")
        for match in matches {
            let name = Int(ns.substring(with: match.range(at: 1)))
            let value = Int(ns.substring(with: match.range(at: 2)))
            #expect(name == value, "token s\(name ?? -1) is \(value ?? -1)")
            if let value { #expect(value == 2 || value % 4 == 0, "token \(value) is off the 4pt grid") }
        }
    }
}
