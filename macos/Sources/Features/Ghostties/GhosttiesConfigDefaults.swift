import Foundation

/// Ghostties-level config defaults, layered UNDER the user's config.
///
/// libghostty has no string-load API, so the defaults are written to a
/// temp file and loaded first in `Ghostty.Config.loadConfig` — every file
/// loaded after it (the user's config, CLI args, `config-file` includes)
/// still overrides any key set here.
enum GhosttiesConfigDefaults {
    /// Terminal text padding inside the floating card (round 6, Flow 07:
    /// `flow07.html` layer `r2Ds7p`/"Terminal Card", `padding: 20px` on all
    /// sides). This is the text inset within the terminal surface —
    /// separate from `terminalInset`, the 8pt outer card margin (unchanged
    /// by this round; see `WorkspaceLayout.terminalInset`).
    ///
    /// Terminal theme: the Ghostties pair bundled in
    /// `macos/Resources/ghostty/themes/` (Apple System Colors with the
    /// background set to the card's canvas fill — DESIGN.md "Terminal
    /// theme"). A user `theme =` line loads later and wins.
    ///
    /// Terminal look (picked in DialKit's Terminal Type panel, 2026-12):
    /// SF Mono 14pt, +22% cell height (20pt line, even), -2% cell width, 24pt balanced
    /// padding, faint text at 0.7, thickened strokes at strength 10.
    /// `calt`/`liga` stay on (Ghostty's defaults). Upstream's Zig defaults
    /// are untouched; these load under the user's config.
    static let contents = fontLine + "\n" + rest

    /// `font-family` is a list: a user's own `font-family` would APPEND
    /// after this one and SF Mono would stay primary. So the line is left
    /// out when the user's config sets the key (see `fileURL`).
    private static let fontLine = #"font-family = ".AppleSystemUIFontMonospaced""#

    private static let rest = """
    font-size = 14
    adjust-cell-height = 22%
    adjust-cell-width = -2%
    window-padding-x = 24
    window-padding-y = 24
    window-padding-balance = true
    faint-opacity = 0.7
    font-thicken = true
    font-thicken-strength = 10
    theme = light:Ghostties Light,dark:Ghostties Dark
    """

    /// The defaults text; drops the font line when the user chose a font.
    static func contents(userSetsFont: Bool) -> String {
        userSetsFont ? rest : contents
    }

    /// True when a top-level user config file has a `font-family` line.
    /// `configPath` nil scans Ghostty's default user files. (Fonts set only
    /// inside a `config-file` include are not seen.)
    static func userSetsFont(configPath: String?) -> Bool {
        let files = configPath.map { [URL(fileURLWithPath: $0)] } ?? GhosttiesThemeProbe.defaultFiles()
        for file in files {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            for raw in text.split(whereSeparator: \.isNewline) {
                let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !line.hasPrefix("#"), let eq = line.firstIndex(of: "=") else { continue }
                let key = line[..<eq].trimmingCharacters(in: .whitespaces)
                let value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                if key == "font-family", !value.isEmpty, value != "\"\"" { return true }
            }
        }
        return false
    }

    /// Writes the defaults file and returns its path, or nil if the write
    /// failed (the app then just runs on upstream defaults).
    static func fileURL(configPath: String? = nil) -> URL? {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ghostties-config-defaults")
        do {
            try contents(userSetsFont: userSetsFont(configPath: configPath))
                .write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }

    /// The Settings > Appearance pick, as one config line, or nil when
    /// nothing is picked. Loaded AFTER the user's config (see
    /// `Ghostty.Config.loadConfig`), so it beats their `theme =` line; their
    /// explicit `background`/`foreground`/`palette` lines still win, because
    /// Ghostty replays explicit keys over any theme. An unpicked side keeps
    /// the Ghostties theme for that side.
    static func overrideContents(picks: GhosttiesThemePicks) -> String? {
        guard !picks.isEmpty else { return nil }
        let light = picks.light ?? GhosttiesThemeCatalog.ghostties.light
        let dark = picks.dark ?? GhosttiesThemeCatalog.ghostties.dark
        return "theme = light:\(light),dark:\(dark)"
    }

    /// Writes the override file and returns its path; nil when nothing is
    /// picked or the write failed. Never the user's config file.
    static func overrideFileURL(picks: GhosttiesThemePicks) -> URL? {
        guard let contents = overrideContents(picks: picks) else { return nil }
        // One file per call: configs load concurrently (hosted tests, a
        // reload racing a surface reload), so a shared path could be read
        // mid-rewrite by another load with different picks.
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ghostties-config-override-\(UUID().uuidString)")
        do {
            try contents.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }
}
