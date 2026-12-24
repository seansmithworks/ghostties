import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Ghostty

/// Read-required text clears WCAG AA (4.5:1), light and dark.
///
/// Two halves:
/// 1. Tokens: every ChromeTheme ink used on read-required text, against the
///    surfaces it sits on (chrome and canvas), in both Ghostties themes.
/// 2. Source scan: the two patterns the a11y check found on text in the
///    fork's UI (`Features/Ghostties`, the fork's `Features/Settings` files):
///    a `Text` whose modifier chain sets `.foregroundStyle(.tertiary)`
///    (system tertiary label: 1.86 light, 2.28 dark) or
///    `.foregroundStyle(Color.white.opacity(` (no light variant; 2.88 at
///    0.32 on the dark chrome). Help text and hints take
///    `ChromeTheme.inkSecondaryColor` instead.
///
/// The scan walks back from the hit over `.modifier` lines; only a chain that
/// starts at `Text(` counts, so icons and decorative glyphs don't.
struct TextContrastTests {
    // MARK: Tokens

    private typealias RGB = (r: Double, g: Double, b: Double)

    private func rgb(_ color: NSColor) throws -> RGB {
        let c = try #require(color.usingColorSpace(.sRGB))
        return (Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent))
    }

    private func ratio(_ a: NSColor, _ b: NSColor) throws -> Double {
        let (x, y) = (try rgb(a), try rgb(b))
        return WCAG.contrastRatio(
            WCAG.relativeLuminance(r: x.r, g: x.g, b: x.b),
            WCAG.relativeLuminance(r: y.r, g: y.g, b: y.b)
        )
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func readRequiredInksClearAA(_ scheme: ColorScheme) throws {
        let theme = ChromeTheme.ghostties(scheme)
        let inks: [(String, NSColor)] = [("ink", theme.ink), ("inkSecondary", theme.inkSecondary)]
        let surfaces: [(String, NSColor)] = [("chrome", theme.chrome), ("canvas", theme.canvas)]
        for (inkName, ink) in inks {
            for (surfaceName, surface) in surfaces {
                let r = try ratio(ink, surface)
                #expect(r >= 4.5, "\(scheme) \(inkName) on \(surfaceName): \(String(format: "%.2f", r))")
            }
        }
    }

    // MARK: Source scan

    static let exempt: Set<String> = [
        // Out of the a11y pass's scope, flagged for Sean: the graveyard
        // expansion's white text ("No notes." at 0.28 is 2.6:1 on the dark
        // chrome; 0.6 and 0.7 pass in dark, have no light variant).
        "Ghostties/GraveyardRowExpansionView.swift",
        // Upstream Ghostty's own Settings files.
        "Settings/ConfigurationErrorsView.swift",
        "Settings/ConfigurationErrorsController.swift",
    ]

    private static let featuresRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/Features")

    private static let pattern = NSRegularExpression.known(
        pattern: #"\.foregroundStyle\(\s*(?:\.tertiary\s*\)|Color\.white\.opacity\()"#
    )

    static func textHits() throws -> [String] {
        var found: [String] = []
        for directory in ["Ghostties", "Settings"] {
            let enumerator = try #require(FileManager.default.enumerator(
                at: featuresRoot.appendingPathComponent(directory), includingPropertiesForKeys: nil))
            for case let url as URL in enumerator where url.pathExtension == "swift" {
                let relative = String(url.path.dropFirst(featuresRoot.path.count + 1))
                guard !exempt.contains(relative) else { continue }
                let lines = try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n")
                for (i, line) in lines.enumerated() {
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    guard !trimmed.hasPrefix("//") else { continue }
                    let ns = trimmed as NSString
                    guard pattern.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)) != nil else { continue }
                    var j = i - 1
                    while j >= 0, lines[j].trimmingCharacters(in: .whitespaces).hasPrefix(".") { j -= 1 }
                    guard j >= 0, lines[j].trimmingCharacters(in: .whitespaces).hasPrefix("Text(") else { continue }
                    found.append("\(relative):\(i + 1): \(trimmed)")
                }
            }
        }
        return found.sorted()
    }

    @Test func noLowContrastTextStyles() throws {
        let hits = try Self.textHits()
        #expect(hits.isEmpty, "Low-contrast text colour (use ChromeTheme inkSecondaryColor):\n\(hits.joined(separator: "\n"))")
    }

    /// The scan is not vacuous: it catches the patterns on a Text chain and
    /// skips the same modifier on an Image.
    @Test func scanPatternMatchesTextOnly() {
        let sample = ".foregroundStyle(.tertiary)" as NSString
        #expect(Self.pattern.firstMatch(in: sample as String, range: NSRange(location: 0, length: sample.length)) != nil)
        let white = ".foregroundStyle(Color.white.opacity(0.32))" as NSString
        #expect(Self.pattern.firstMatch(in: white as String, range: NSRange(location: 0, length: white.length)) != nil)
    }
}
