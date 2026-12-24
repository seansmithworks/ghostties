import Foundation
import Testing
@testable import Ghostty

/// Corner radii live in one place: `RadiusRamp.swift` (DESIGN.md, Radius).
/// The scan covers the fork's files in `Features/Ghostties` and
/// `Features/Settings` and fails on:
///
/// - a number in a corner-radius argument: `cornerRadius:` (so
///   `RoundedRectangle(cornerRadius:` too), `.cornerRadius(`,
///   `layer.cornerRadius =`, `UnevenRoundedRectangle`'s
///   `topLeadingRadius:` and siblings, and `xRadius:` / `yRadius:`. Zero
///   (square, no rounding) is allowed. A radius takes a token:
///   `RoundedRectangle(cornerRadius: Radius.r6)`.
/// - a constant whose name contains "radius", set to a number. It takes a
///   token too (`static let cornerRadius = Radius.r8`), or an allowlist
///   entry when it isn't a corner (shadow blur, physics, the window).
///
/// Capsule, Circle and `style: .continuous` are untouched. Comments don't
/// count (`FontSizeLintTests.withoutComments`).
struct RadiusLintTests {
    /// The ramp itself.
    static let exempt: Set<String> = ["Ghostties/RadiusRamp.swift"]

    /// Upstream Ghostty files under `Features/Settings` (not the fork's).
    static let upstream: Set<String> = [
        "Settings/ConfigurationErrorsController.swift",
        "Settings/ConfigurationErrorsView.swift",
    ]

    /// Constants named like a radius that aren't a corner on the ramp, as
    /// `File.swift:name`. Each carries its reason.
    static let constantAllowlist: Set<String> = [
        // Shadow blur radii: how soft a shadow is, not a corner.
        "WorkspaceLayout.swift:composerModalShadowRadius",
        "WorkspaceLayout.swift:canvasShadowRadius",
        "WorkspaceLayout.swift:hoverBarShadowRadius",
        "WorkspaceLayout.swift:railRevealShadowRadius",
        // The Witness's glow halo, a blur radius tuned in DialKit.
        "ComposerSingleLineStyle.swift:defaultRadius",
        // The window's own corner, matched to macOS's window radius; the
        // canvas cards derive from it concentrically.
        "WorkspaceLayout.swift:windowCornerRadius",
        // Large enough to read as a capsule at the tray's height.
        "SidebarTrayItems.swift:capsuleCornerRadius",
        // The single-line composer's pill corner, a DialKit-tuned default
        // sized to its height (a capsule-like shape, not a card).
        "ComposerSingleLineStyle.swift:defaultCornerRadius",
        // Empty-state physics: collision and pickup distances.
        "WordmarkWorld.swift:pickupRadius",
        "WordmarkWorld.swift:depositRadius",
        // A drawn dot in the menu-bar icon (a circle's size, not a corner).
        "MenuBarIconRenderer.swift:eyeRadius",
    ]

    private static let featuresRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/Features")

    private static let number = NSRegularExpression.known(pattern: #"(?<![\w.])\d+(?:\.\d+)?(?![\w.])"#)
    private static let radiusArgument = NSRegularExpression.known(
        pattern: #"\bcornerRadius:|\.cornerRadius\(|\.cornerRadius\s*=|\b(?:topLeading|topTrailing|bottomLeading|bottomTrailing)Radius:|\b[xy]Radius:"#
    )
    private static let radiusConstant = NSRegularExpression.known(
        pattern: #"\b(?:let|var)\s+(\w*[Rr]adius\w*)\s*(?::\s*(?:CGFloat|Double|Float|Int)\s*)?=\s*(\d+(?:\.\d+)?)\s*$"#,
        options: [.anchorsMatchLines]
    )

    private struct Source {
        let relative: String
        let code: NSString
        let lines: [String]

        var fileName: String { (relative as NSString).lastPathComponent }

        func location(_ offset: Int) -> String {
            let index = code.substring(to: offset).filter { $0 == "\n" }.count
            return "\(relative):\(index + 1): \(lines[index].trimmingCharacters(in: .whitespaces))"
        }

        /// The text after `start` up to the `,` or `)` that closes the
        /// argument at depth 0, or the line end for an assignment.
        func argument(from start: Int) -> String {
            var depth = 0
            var index = start
            while index < code.length {
                let c = code.character(at: index)
                if c == 0x28 { depth += 1 }
                if c == 0x29 {
                    if depth == 0 { break }
                    depth -= 1
                }
                if (c == 0x2C && depth == 0) || c == 0x0A || (c == 0x7B && depth == 0) { break }
                index += 1
            }
            return code.substring(with: NSRange(location: start, length: index - start))
        }
    }

    private static func sources() throws -> [Source] {
        var found: [Source] = []
        for folder in ["Ghostties", "Settings"] {
            let root = featuresRoot.appendingPathComponent(folder)
            let enumerator = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
            for case let url as URL in enumerator where url.pathExtension == "swift" {
                let relative = folder + "/" + String(url.path.dropFirst(root.path.count + 1))
                guard !exempt.contains(relative), !upstream.contains(relative) else { continue }
                let code = FontSizeLintTests.withoutComments(try String(contentsOf: url, encoding: .utf8))
                found.append(Source(relative: relative, code: code as NSString, lines: code.components(separatedBy: "\n")))
            }
        }
        return found
    }

    /// The numbers in one radius argument that count as a typed radius.
    /// Two idioms are not: half a height (`/ 2`, a capsule) and a
    /// fractional divide guard in `max(` (`max(scale, 0.01)`). Zero is
    /// square, so `max(0, radius - inset)` passes too. Anything else
    /// (`CGFloat(12)`, `min(12, h / 2)`) is flagged.
    static func typedRadii(inArgument text: String) -> [Double] {
        let argument = text
            .replacingOccurrences(of: #"/\s*2(?![\d.])"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\bmax\(([^()]*?),\s*0\.\d+\s*\)"#, with: "max($1)", options: .regularExpression) as NSString
        return number.matches(in: argument as String, range: NSRange(location: 0, length: argument.length))
            .compactMap { Double(argument.substring(with: $0.range)) }
            .filter { $0 != 0 }
    }

    /// Every radius argument in `code` that types a radius, as its
    /// argument text. `rawRadiusHits` runs this over each source file.
    static func flaggedRadiusArguments(in code: String) -> [String] {
        let source = Source(relative: "", code: code as NSString, lines: code.components(separatedBy: "\n"))
        return radiusArgument.matches(in: code, range: NSRange(location: 0, length: source.code.length)).compactMap { match in
            let argument = source.argument(from: match.range.location + match.range.length)
            return typedRadii(inArgument: argument).isEmpty ? nil : argument
        }
    }

    static func rawRadiusHits() throws -> [String] {
        var found: [String] = []
        for source in try sources() {
            let range = NSRange(location: 0, length: source.code.length)
            for match in radiusArgument.matches(in: source.code as String, range: range) {
                let argument = source.argument(from: match.range.location + match.range.length)
                if !typedRadii(inArgument: argument).isEmpty { found.append(source.location(match.range.location)) }
            }
        }
        return found.sorted()
    }

    static func rawRadiusConstantHits() throws -> [String] {
        var found: [String] = []
        for source in try sources() {
            let range = NSRange(location: 0, length: source.code.length)
            for match in radiusConstant.matches(in: source.code as String, range: range) {
                let name = source.code.substring(with: match.range(at: 1))
                guard !constantAllowlist.contains("\(source.fileName):\(name)"),
                      let value = Double(source.code.substring(with: match.range(at: 2))),
                      value != 0 else { continue }
                found.append(source.location(match.range.location))
            }
        }
        return found.sorted()
    }

    /// The scanner flags a radius hidden in a nested call, and passes the
    /// two idioms that aren't typed radii.
    @Test func scannerCatchesWrappedLiterals() {
        for code in [
            "RoundedRectangle(cornerRadius: CGFloat(12), style: .continuous)",
            "view.layer?.cornerRadius(CGFloat(8))",
            "RoundedRectangle(cornerRadius: min(12, h / 2))",
        ] {
            #expect(Self.flaggedRadiusArguments(in: code).count == 1, "not flagged: \(code)")
        }
        for code in [
            "RoundedRectangle(cornerRadius: max(0, cornerRadius - innerPadding), style: .continuous)",
            "layer?.cornerRadius = BrowserDrivenBy.pillHeight / 2",
            "RoundedRectangle(cornerRadius: RailProjectTile.cornerRadius / max(shapeScale, 0.01), style: .continuous)",
        ] {
            #expect(Self.flaggedRadiusArguments(in: code).isEmpty, "wrongly flagged: \(code)")
        }
    }

    @Test func radiusRampFileExists() {
        #expect(FileManager.default.fileExists(atPath: Self.featuresRoot.appendingPathComponent("Ghostties/RadiusRamp.swift").path),
                "Radius tokens live in Features/Ghostties/RadiusRamp.swift")
    }

    @Test func noRawRadiusLiterals() throws {
        let found = try Self.rawRadiusHits()
        #expect(found.isEmpty, "A corner radius takes a token from RadiusRamp.swift (`Radius.r6`):\n\(found.joined(separator: "\n"))")
    }

    @Test func noRawRadiusConstants() throws {
        let found = try Self.rawRadiusConstantHits()
        #expect(found.isEmpty, "A radius constant takes a token from RadiusRamp.swift (`= Radius.r8`), or an allowlist entry with its reason:\n\(found.joined(separator: "\n"))")
    }
}
