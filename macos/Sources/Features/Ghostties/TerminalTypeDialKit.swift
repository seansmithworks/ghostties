#if DEBUG
import AppKit
import DialkitmacOS

// MARK: - Terminal Type (DEBUG only)
//
// Live-tunes the terminal's text look (font, size, cell height, padding,
// ink) in the DialKit inspector's "Terminal Type" panel, with presets for
// the round 4 cards (`.mild2wild/2026-11-12-dispatcher-landing/r4/34`-`37`),
// so a Ghostties default look can be picked by eye before it ships.
//
// Applied through Ghostty's real config path, never by drawing anything:
// `Ghostty.Config.loadConfig` loads `overrideFileURL()` last (after the
// user's config and the Appearance pick), and every change calls the app's
// `reloadConfig()`, which hands the new config to every open surface. The
// override is a throwaway temp file deleted right after it loads; the dial
// values live in `SidebarDialTuning.store` (the Dev app's own defaults
// domain, a throwaway suite in a capture launch). Nothing is written to any
// Ghostty config file. Release compiles none of this.
//
// What a reload reaches (src/Surface.zig `updateConfig`): font family, size,
// cell height, bold style and every colour rebuild on open terminals. Font
// size is kept on a terminal whose size was zoomed by hand (Cmd+/-).
// `window-padding-x/y` are documented upstream as new-terminals-only; an open
// terminal re-reads them only while `window-padding-balance` is on (the cell
// size change runs `balancePaddingIfNeeded` with the new padding). With
// balance off, padding changes show on new sessions.
enum TerminalTypeTuning {
    enum Preset: String, CaseIterable {
        case stock
        case rhythm = "34"
        case warmCanvas = "35"
        case readingMeasure = "36"
        case weightOfInk = "37"

        var label: String {
            switch self {
            case .stock: return "Stock (today)"
            case .rhythm: return "34 · Rhythm"
            case .warmCanvas: return "35 · Warm canvas palette"
            case .readingMeasure: return "36 · Reading measure (pick)"
            case .weightOfInk: return "37 · Weight of ink"
            }
        }
    }

    /// The colour layer. `theme` sets no colour keys (the Ghostties theme,
    /// or the Appearance pick, shows). The card palettes are light-only:
    /// they set a light background in dark appearance too.
    enum Ink: String, CaseIterable {
        case theme
        case warmCanvas = "35"
        case weightOfInk = "37"

        var label: String {
            switch self {
            case .theme: return "Theme (stock)"
            case .warmCanvas: return "35 · Warm canvas (light only)"
            case .weightOfInk: return "37 · Weight of ink (light only)"
            }
        }

        /// The card's config lines, verbatim.
        var lines: [String] {
            switch self {
            case .theme:
                return []
            case .warmCanvas:
                return [
                    "background = #faf7f3",
                    "foreground = #1a1a1a",
                    "cursor-color = #1a1a1a",
                    "cursor-text = #faf7f3",
                    "selection-background = #f0e9e6",
                    "selection-foreground = #1a1a1a",
                    "palette = 0=#1a1a1a",
                    "palette = 1=#b92d3b",
                    "palette = 2=#2d7d46",
                    "palette = 3=#c97350",
                    "palette = 4=#3f5f94",
                    "palette = 5=#7f5584",
                    "palette = 6=#2c7273",
                    "palette = 7=#7d7873",
                    "palette = 8=#636363",
                    "palette = 9=#dc3545",
                    "palette = 10=#3d8f58",
                    "palette = 11=#9a6c1f",
                    "palette = 12=#5b8def",
                    "palette = 13=#9a6aa0",
                    "palette = 14=#3a8a8b",
                    "palette = 15=#a39d98",
                ]
            case .weightOfInk:
                return [
                    "foreground = #4a4643",
                    "background = #faf7f3",
                    "bold-color = #1a1a1a",
                    "font-style-bold = Semibold",
                    "cursor-color = #1a1a1a",
                    "palette = 8=#948c86",
                    "palette = 4=#c97350",
                    "minimum-contrast = 1",
                ]
            }
        }
    }

    /// The font dial's choices. `builtIn` sets no family: Ghostty's
    /// embedded JetBrains Mono, what ships today.
    ///
    /// Values are the family names Core Text registers, which is what
    /// Ghostty's `font-family` lookup matches; a name that matches nothing
    /// silently falls back to the built-in face. macOS ships SF Mono and
    /// SF Pro only as hidden system families, so "SF Mono" / "SF Pro" find
    /// nothing unless the user installed Apple's downloads: the system
    /// names below always resolve. Monaspace, Commit Mono and iA Writer
    /// Duo are user installs (~/Library/Fonts); absent, they fall back too.
    /// Monaspace's texture healing is its `calt` feature, which Ghostty's
    /// shaper leaves on by default, so no `font-feature` line is needed.
    static let builtInFont = "builtIn"
    static let sfMono = ".AppleSystemUIFontMonospaced"
    static let sfPro = ".AppleSystemUIFont"
    static let fontChoices: [(value: String, label: String)] = [
        (builtInFont, "Built-in (stock)"),
        (sfMono, "SF Mono"),
        ("JetBrains Mono", "JetBrains Mono"),
        ("Menlo", "Menlo"),
        (sfPro, "SF Pro (proportional)"),
        ("Monaspace Neon", "Monaspace Neon"),
        ("Monaspace Argon", "Monaspace Argon"),
        ("CommitMono", "Commit Mono"),
        ("iA Writer Duo S", "iA Writer Duo (duospace)"),
    ]

    struct Look: Equatable {
        var fontFamily: String
        var fontSize: Double
        var cellHeight: Double
        var paddingX: Double
        var paddingY: Double
        var paddingBalance: Bool
        var ink: String
        var faintOpacity: Double
    }

    /// Today's look: Ghostty's defaults under `GhosttiesConfigDefaults`
    /// (20pt padding, the Ghostties theme).
    static let stockLook = Look(
        fontFamily: builtInFont, fontSize: 13, cellHeight: 0,
        paddingX: 20, paddingY: 20, paddingBalance: false,
        ink: Ink.theme.rawValue, faintOpacity: 0.5
    )

    /// Each card's settings-only parts; anything the card leaves alone
    /// stays at stock.
    static func look(for preset: Preset) -> Look {
        var look = stockLook
        switch preset {
        case .stock:
            break
        case .rhythm:
            look.cellHeight = 30
            look.paddingX = 24
            look.paddingY = 16
            look.paddingBalance = true
        case .warmCanvas:
            look.ink = Ink.warmCanvas.rawValue
        case .readingMeasure:
            look.fontFamily = sfMono
            look.fontSize = 15
            look.paddingX = 32
            look.paddingY = 32
            look.paddingBalance = true
        case .weightOfInk:
            look.fontFamily = sfMono
            look.ink = Ink.weightOfInk.rawValue
            look.faintOpacity = 0.45
        }
        return look
    }

    // MARK: Storage

    enum Dial: String, CaseIterable {
        case fontFamily, fontSize, cellHeight, paddingX, paddingY, paddingBalance, ink, faintOpacity
    }

    static let presetKey = "ghostties.terminalTypeDial.preset"
    static func key(_ dial: Dial) -> String { "ghostties.terminalTypeDial.\(dial.rawValue)" }
    static let allKeys: [String] = [presetKey] + Dial.allCases.map(key)

    static func preset(defaults: UserDefaults) -> Preset {
        defaults.string(forKey: presetKey).flatMap(Preset.init(rawValue:)) ?? .stock
    }

    /// The preset's look with every dial moved since the preset was picked
    /// laid over it.
    static func look(defaults: UserDefaults) -> Look {
        var look = look(for: preset(defaults: defaults))
        if let value = defaults.string(forKey: key(.fontFamily)) { look.fontFamily = value }
        if let value = number(.fontSize, defaults) { look.fontSize = value }
        if let value = number(.cellHeight, defaults) { look.cellHeight = value }
        if let value = number(.paddingX, defaults) { look.paddingX = value }
        if let value = number(.paddingY, defaults) { look.paddingY = value }
        if defaults.object(forKey: key(.paddingBalance)) != nil { look.paddingBalance = defaults.bool(forKey: key(.paddingBalance)) }
        if let value = defaults.string(forKey: key(.ink)) { look.ink = value }
        if let value = number(.faintOpacity, defaults) { look.faintOpacity = value }
        return look
    }

    private static func number(_ dial: Dial, _ defaults: UserDefaults) -> Double? {
        (defaults.object(forKey: key(dial)) as? NSNumber)?.doubleValue
    }

    /// Snaps every dial to `preset`: stores it and clears the dials.
    static func apply(_ preset: Preset, defaults: UserDefaults) {
        for dial in Dial.allCases { defaults.removeObject(forKey: key(dial)) }
        if preset == .stock {
            defaults.removeObject(forKey: presetKey)
        } else {
            defaults.set(preset.rawValue, forKey: presetKey)
        }
    }

    // MARK: Config override

    /// The config lines for `look`; none at stock, so an untouched panel
    /// loads nothing and the terminal is exactly what ships.
    static func configLines(_ look: Look) -> [String] {
        guard look != stockLook else { return [] }
        // `font-family` is a list a later file appends to: clear it first.
        var lines = [#"font-family = """#]
        if look.fontFamily != builtInFont { lines.append(#"font-family = "\#(look.fontFamily)""#) }
        lines += [
            "font-size = \(format(look.fontSize))",
            "adjust-cell-height = \(format(look.cellHeight))%",
            "window-padding-x = \(format(look.paddingX))",
            "window-padding-y = \(format(look.paddingY))",
            "window-padding-balance = \(look.paddingBalance)",
            "faint-opacity = \(format(look.faintOpacity))",
        ]
        lines += (Ink(rawValue: look.ink) ?? .theme).lines
        return lines
    }

    private static func format(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(value)
    }

    /// Writes the override for the stored look to a one-shot temp file and
    /// returns it; nil at stock. The caller loads it last and deletes it.
    static func overrideFileURL(defaults: UserDefaults = SidebarDialTuning.store) -> URL? {
        let lines = configLines(look(defaults: defaults))
        guard !lines.isEmpty else { return nil }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ghostties-terminal-type-\(UUID().uuidString)")
        do {
            try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }

    // MARK: Apply live

    nonisolated(unsafe) private static var reloadPending = false

    /// Reloads the app config once per run-loop turn, however many dial
    /// values arrive in it (a slider drag sends many).
    @MainActor
    static func scheduleReload() {
        guard !reloadPending else { return }
        reloadPending = true
        DispatchQueue.main.async {
            reloadPending = false
            (NSApp.delegate as? AppDelegate)?.ghostty.reloadConfig()
        }
    }

    // MARK: Capture hook

    /// `GHOSTTIES_CAPTURE_TERMINAL_TYPE_SEQUENCE=<seconds>:<step>,<step>,...`
    /// (capture fixture only): every `seconds` after launch, snaps to the next
    /// step through the same path as the panel's picker, live on the open
    /// terminal. A step is a preset (`stock`, `34`...`37`), optionally with
    /// `@<font>` to move the Font dial after the snap, where `<font>` is a
    /// Font dial label or value (`36@Monaspace Neon`). Writes only the
    /// fixture's throwaway suite.
    @MainActor
    static func runCaptureSequence() {
        guard CaptureFixture.isActive,
              let raw = ProcessInfo.processInfo.environment["GHOSTTIES_CAPTURE_TERMINAL_TYPE_SEQUENCE"],
              let colon = raw.firstIndex(of: ":"),
              let interval = Double(raw[..<colon]), interval > 0
        else { return }
        let steps: [(preset: Preset, font: String?)] = raw[raw.index(after: colon)...]
            .split(separator: ",")
            .compactMap { step in
                let parts = step.split(separator: "@", maxSplits: 1).map(String.init)
                guard let preset = Preset(rawValue: parts[0]) else { return nil }
                guard parts.count == 2 else { return (preset, nil) }
                guard let choice = fontChoices.first(where: { $0.label == parts[1] || $0.value == parts[1] })
                else { return nil }
                return (preset, choice.value)
            }
        for (index, step) in steps.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + interval * Double(index + 1)) {
                apply(step.preset, defaults: SidebarDialTuning.store)
                if let font = step.font { SidebarDialTuning.store.set(font, forKey: key(.fontFamily)) }
                NotificationCenter.default.post(name: SidebarDialTuning.didResetNotification, object: nil)
                scheduleReload()
            }
        }
    }
}

// MARK: - "Terminal Type" panel (macOS 14+)

@available(macOS 14, *)
struct TerminalTypeDialKitTuningModel: Codable, Equatable {
    /// A preset's raw value, or `custom` once a dial has moved off it.
    var preset: String
    var fontFamily: String
    var fontSize: Double
    var cellHeight: Double
    var paddingX: Double
    var paddingY: Double
    var paddingBalance: Bool
    var ink: String
    var faintOpacity: Double
}

@available(macOS 14, *)
@MainActor
enum TerminalTypeDialPanel: FocusedDialPanel {
    typealias Model = TerminalTypeDialKitTuningModel

    static let name = "Terminal Type"
    static let resetLabel = "Reset to stock"
    static var resetKeys: [String] { TerminalTypeTuning.allKeys }
    static let custom = "custom"

    static func read(_ defaults: UserDefaults) -> Model {
        let preset = TerminalTypeTuning.preset(defaults: defaults)
        let look = TerminalTypeTuning.look(defaults: defaults)
        return Model(
            preset: look == TerminalTypeTuning.look(for: preset) ? preset.rawValue : custom,
            fontFamily: look.fontFamily,
            fontSize: look.fontSize,
            cellHeight: look.cellHeight,
            paddingX: look.paddingX,
            paddingY: look.paddingY,
            paddingBalance: look.paddingBalance,
            ink: look.ink,
            faintOpacity: look.faintOpacity
        )
    }

    static func write(_ defaults: UserDefaults, from old: Model, to new: Model) {
        // Picking a preset snaps every dial (`derive` shows them); picking
        // "Custom" itself changes nothing.
        if old.preset != new.preset {
            if let preset = TerminalTypeTuning.Preset(rawValue: new.preset) {
                TerminalTypeTuning.apply(preset, defaults: defaults)
            }
            return
        }
        func set<T: Equatable>(_ dial: TerminalTypeTuning.Dial, _ keyPath: KeyPath<Model, T>) {
            guard old[keyPath: keyPath] != new[keyPath: keyPath] else { return }
            defaults.set(new[keyPath: keyPath], forKey: TerminalTypeTuning.key(dial))
        }
        set(.fontFamily, \.fontFamily)
        set(.fontSize, \.fontSize)
        set(.cellHeight, \.cellHeight)
        set(.paddingX, \.paddingX)
        set(.paddingY, \.paddingY)
        set(.paddingBalance, \.paddingBalance)
        set(.ink, \.ink)
        set(.faintOpacity, \.faintOpacity)
    }

    /// The stored look: snaps the dials after a preset pick and flips the
    /// picker to "Custom" after a dial moves off its preset.
    static func derive(_ model: inout Model, defaults: UserDefaults) {
        model = read(defaults)
    }

    static var controls: [DialControl<Model>] {
        [
            .select(
                "preset", keyPath: \.preset, label: "Preset",
                options: TerminalTypeTuning.Preset.allCases.map { DialOption($0.rawValue, label: $0.label) }
                    + [DialOption(custom, label: "Custom")]
            ),
            .select(
                "fontFamily", keyPath: \.fontFamily, label: "Font",
                options: TerminalTypeTuning.fontChoices.map { DialOption($0.value, label: $0.label) }
            ),
            .slider("fontSize", keyPath: \.fontSize, label: "Font size (ships 13)", range: 10...20, step: 0.5, unit: "pt"),
            .slider("cellHeight", keyPath: \.cellHeight, label: "Cell height (ships 0)", range: -10...60, step: 1, unit: "%"),
            .slider("paddingX", keyPath: \.paddingX, label: "Padding X (ships 20)", range: 0...64, step: 1, unit: "pt"),
            .slider("paddingY", keyPath: \.paddingY, label: "Padding Y (ships 20)", range: 0...64, step: 1, unit: "pt"),
            .toggle("paddingBalance", keyPath: \.paddingBalance, label: "Balance padding (live padding needs this on)"),
            .select(
                "ink", keyPath: \.ink, label: "Ink & palette",
                options: TerminalTypeTuning.Ink.allCases.map { DialOption($0.rawValue, label: $0.label) }
            ),
            .slider("faintOpacity", keyPath: \.faintOpacity, label: "Faint opacity (ships 0.5)", range: 0.2...1, step: 0.01),
        ]
    }
}
#endif
