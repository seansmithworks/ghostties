import Foundation
import Testing
@testable import Ghostty

/// Font sizes live in one place: `TypeRamp.swift` (DESIGN.md §3). A
/// `.system(size:)`, `ofSize:` or system text style (`.font(.caption)`)
/// anywhere else in `Features/Ghostties` fails here. Text takes a role
/// (`.typeRamp(.label)`, `Font.ramp`, `TypeRole.nsFont`); an SF Symbol or
/// drawn glyph sizes with `Font.icon(_:)`.
///
/// No legacy allowlist: every hit was moved onto the ramp. Comment lines
/// don't count.
struct FontSizeLintTests {
    /// The one file allowed to build fonts from sizes.
    static let exempt: Set<String> = ["TypeRamp.swift"]

    private static let featureRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/Features/Ghostties")

    /// `.system(size:`, `systemFont(ofSize:` and friends, and SwiftUI's
    /// fixed text styles used as a font.
    private static let pattern = try! NSRegularExpression(
        pattern: #"\.system\(\s*size:|\bofSize:|\.font\(\s*\.(?:largeTitle|title|title2|title3|headline|subheadline|body|callout|footnote|caption|caption2)\b|\bFont\.(?:largeTitle|title|title2|title3|headline|subheadline|body|callout|footnote|caption|caption2)\b|\.preferredFont\(|NSFont\(name:"#
    )

    private static func hits() throws -> [String] {
        let root = featureRoot
        let enumerator = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        var found: [String] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            let relative = String(url.path.dropFirst(root.path.count + 1))
            guard !exempt.contains(relative) else { continue }
            let text = try String(contentsOf: url, encoding: .utf8)
            var lineNumber = 0
            text.enumerateLines { line, _ in
                lineNumber += 1
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.hasPrefix("//") else { return }
                if pattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil {
                    found.append("\(relative):\(lineNumber): \(trimmed)")
                }
            }
        }
        return found.sorted()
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
