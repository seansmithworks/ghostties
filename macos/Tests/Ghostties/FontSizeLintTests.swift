import Foundation
import Testing
@testable import Ghostty

/// Font sizes live in one place: `TypeRamp.swift` (DESIGN.md §3). A
/// `.system(size:)`, `ofSize:` or system text style (`.font(.caption)`)
/// anywhere else in the fork's UI (`Features/Ghostties`, and the fork's
/// files in `Features/Settings`) fails here. Text takes a role
/// (`.typeRamp(.label)`, `Font.ramp`, `TypeRole.nsFont`); an SF Symbol or
/// drawn glyph sizes with `Font.icon(_:)`.
///
/// An SF Symbol's size is checked too: a `.icon(` with an odd literal fails
/// (every size on the ramp is even; `Font.icon` rounds derived sizes).
///
/// The scan reads each file whole, so a call split across lines
/// (`.system(\n    size: 12)`) still matches. Comments don't count: `//`
/// to the end of a line and `/* */` blocks are blanked first.
///
/// No legacy allowlist: every hit was moved onto the ramp.
struct FontSizeLintTests {
    /// Files the scan skips, relative to `Sources/Features`: the one file
    /// allowed to build fonts from sizes, and upstream Ghostty's own
    /// Settings files, which the fork doesn't restyle.
    static let exempt: Set<String> = [
        "Ghostties/TypeRamp.swift",
        "Settings/ConfigurationErrorsView.swift",
        "Settings/ConfigurationErrorsController.swift",
    ]

    private static let featuresRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/Features")

    /// The fork's UI directories the scan covers, under `featuresRoot`.
    static let scannedDirectories = ["Ghostties", "Settings"]

    private static var featureRoot: URL { featuresRoot.appendingPathComponent("Ghostties") }

    /// `.system(size:`, `systemFont(ofSize:` and friends, SwiftUI's fixed
    /// text styles used as a font, and `.icon(` with an odd literal. `\s`
    /// spans newlines, so a call split across lines matches.
    private static let pattern = NSRegularExpression.known(
        pattern: #"\.system\(\s*size:|\bofSize:|\.icon\(\s*\d*[13579](?:\.0*)?\s*[,)]|\.font\(\s*\.(?:largeTitle|title|title2|title3|headline|subheadline|body|callout|footnote|caption|caption2)\b|\bFont\.(?:largeTitle|title|title2|title3|headline|subheadline|body|callout|footnote|caption|caption2)\b|\.preferredFont\(|NSFont\(name:"#
    )

    private static func hits() throws -> [String] {
        let root = featuresRoot
        var found: [String] = []
        for directory in scannedDirectories {
            let enumerator = try #require(FileManager.default.enumerator(at: root.appendingPathComponent(directory), includingPropertiesForKeys: nil))
            for case let url as URL in enumerator where url.pathExtension == "swift" {
                let relative = String(url.path.dropFirst(root.path.count + 1))
                guard !exempt.contains(relative) else { continue }
                let code = withoutComments(try String(contentsOf: url, encoding: .utf8))
                let lines = code.components(separatedBy: "\n")
                let ns = code as NSString
                for match in pattern.matches(in: code, range: NSRange(location: 0, length: ns.length)) {
                    let lineIndex = ns.substring(to: match.range.location).filter { $0 == "\n" }.count
                    let line = lines[lineIndex].trimmingCharacters(in: .whitespaces)
                    found.append("\(relative):\(lineIndex + 1): \(line)")
                }
            }
        }
        return found.sorted()
    }

    /// `text` with every `//` and `/* */` comment (nested, as Swift allows)
    /// replaced by spaces, newlines kept so line numbers hold. String
    /// literals pass through, so a `//` inside one is not a comment.
    static func withoutComments(_ text: String) -> String {
        let chars = Array(text)
        var out: [Character] = []
        out.reserveCapacity(chars.count)
        var i = 0
        var blockDepth = 0
        var inLineComment = false
        var inString = false
        var inMultilineString = false
        func at(_ offset: Int) -> Character? { i + offset < chars.count ? chars[i + offset] : nil }
        while i < chars.count {
            let c = chars[i]
            if inLineComment {
                if c == "\n" { inLineComment = false; out.append(c) } else { out.append(" ") }
                i += 1
            } else if blockDepth > 0 {
                if c == "*", at(1) == "/" {
                    blockDepth -= 1; out.append(contentsOf: "  "); i += 2
                } else if c == "/", at(1) == "*" {
                    blockDepth += 1; out.append(contentsOf: "  "); i += 2
                } else {
                    out.append(c == "\n" ? c : " "); i += 1
                }
            } else if inMultilineString {
                if c == "\"", at(1) == "\"", at(2) == "\"" { inMultilineString = false; out.append(contentsOf: "\"\"\""); i += 3 }
                else if c == "\\" { out.append(c); if let next = at(1) { out.append(next) }; i += 2 }
                else { out.append(c); i += 1 }
            } else if inString {
                if c == "\\" { out.append(c); if let next = at(1) { out.append(next) }; i += 2 }
                else { if c == "\"" || c == "\n" { inString = false }; out.append(c); i += 1 }
            } else if c == "/", at(1) == "/" {
                inLineComment = true; out.append(contentsOf: "  "); i += 2
            } else if c == "/", at(1) == "*" {
                blockDepth = 1; out.append(contentsOf: "  "); i += 2
            } else if c == "\"", at(1) == "\"", at(2) == "\"" {
                inMultilineString = true; out.append(contentsOf: "\"\"\""); i += 3
            } else if c == "\"" {
                inString = true; out.append(c); i += 1
            } else {
                out.append(c); i += 1
            }
        }
        return String(out)
    }

    @Test func featureRootIsReachable() {
        #expect(FileManager.default.fileExists(atPath: Self.featureRoot.appendingPathComponent("TypeRamp.swift").path))
    }

    @Test func noFontSizeOutsideTypeRamp() throws {
        let found = try Self.hits()
        #expect(found.isEmpty, "Font sizes belong to TypeRamp.swift. Use a role (`.typeRamp(.label)`), or `Font.icon(_:)` for an SF Symbol:\n\(found.joined(separator: "\n"))")
    }

    /// Every role's size and line height is even (the ramp's rule).
    @Test func rampIsEven() {
        for role in TypeRole.allCases {
            #expect(role.size.truncatingRemainder(dividingBy: 2) == 0, "\(role) size \(role.size) is odd")
            #expect(role.lineHeight.truncatingRemainder(dividingBy: 2) == 0, "\(role) line height \(role.lineHeight) is odd")
        }
    }
}
