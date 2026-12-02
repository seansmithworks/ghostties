import CoreText
import Foundation
import os

/// Registers the fonts bundled in `Contents/Resources/fonts` for this
/// process so Ghostty's Core Text font discovery finds them by family name
/// on Macs that do not have them installed. Must run before the first
/// Ghostty config load (see `main.swift`).
enum GhosttiesFonts {
    private static let logger = Logger(subsystem: "com.seansmithdesign.ghostties", category: "fonts")

    /// The bundled Geist Mono faces (Regular, Bold, Italic, Bold Italic).
    static func bundledFontURLs(in bundle: Bundle = .main) -> [URL] {
        guard let dir = bundle.resourceURL?.appendingPathComponent("fonts", isDirectory: true),
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        else { return [] }
        return files.filter { $0.pathExtension.lowercased() == "ttf" }.sorted { $0.path < $1.path }
    }

    /// Registers every bundled font for the process. A font the user also
    /// has installed ("already registered") counts as success; any other
    /// failure is logged and skipped. Returns the URLs that are usable.
    @discardableResult
    static func registerBundledFonts(in bundle: Bundle = .main) -> [URL] {
        var usable: [URL] = []
        for url in bundledFontURLs(in: bundle) {
            var error: Unmanaged<CFError>?
            if CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) {
                usable.append(url)
                continue
            }
            let cfError = error?.takeRetainedValue()
            let code = cfError.map { CFErrorGetCode($0) }
            if code == CFIndex(CTFontManagerError.alreadyRegistered.rawValue) {
                usable.append(url)
            } else {
                logger.error("Font registration failed for \(url.lastPathComponent, privacy: .public): \(String(describing: cfError), privacy: .public)")
            }
        }
        return usable
    }
}
