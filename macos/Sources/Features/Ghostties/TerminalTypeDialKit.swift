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
// cell height, cell width, the four font styles and every colour rebuild on
// open terminals; `font-feature` and `font-thicken(-strength)` reach the
// renderer through its `changeConfig` (new shaper, glyph cache keyed on
// thicken). Font size is kept on a terminal whose size was zoomed by hand
// (Cmd+/-).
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

        /// The card's config lines, verbatim, except 37's
        /// `font-style-bold = Semibold`: `boldWeight` writes it, through
        /// the family's own spelling of Semibold (a family without one,
        /// like Menlo, would otherwise drop bold to the built-in face).
        /// What the Bold weight dial's Default means under this ink.
        var boldWeight: Weight { self == .weightOfInk ? .semibold : .standard }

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
                    "cursor-color = #1a1a1a",
                    "palette = 8=#948c86",
                    "palette = 4=#c97350",
                    "minimum-contrast = 1",
                ]
            }
        }
    }

    /// The font dial's choices. `builtIn` sets no family: Ghostty's
    /// embedded JetBrains Mono (the upstream look; SF Mono ships).
    ///
    /// Values are the family names Core Text registers, which is what
    /// Ghostty's `font-family` lookup matches; a name that matches nothing
    /// silently falls back to the built-in face. macOS ships SF Mono and
    /// SF Pro only as hidden system families, so "SF Mono" / "SF Pro" find
    /// nothing unless the user installed Apple's downloads: the system
    /// names below always resolve. Monaspace, Commit Mono and iA Writer
    /// Duo, Geist Mono and Open Mono are user installs (~/Library/Fonts);
    /// absent, they fall back too.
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
        ("Geist Mono", "Geist Mono"),
        ("OpenMono", "Open Mono"),
    ]

    /// A weight for `font-style` / `font-style-bold`. `standard` writes
    /// `default` (Ghostty's discovery picks the face, what ships).
    ///
    /// Ghostty looks a style up by the exact name the font advertises, and a
    /// name the family lacks drops that style to the built-in face. Families
    /// spell weights differently (SF Mono "Semibold", Monaspace "SemiBold";
    /// Core Text matches the second case-insensitively but not the first),
    /// so `styleName(in:)` asks Core Text for the family's own spelling and
    /// returns nil when the family has no such weight: the dial then writes
    /// `default` instead of breaking the face.
    enum Weight: String, CaseIterable {
        case standard = "default"
        case light, regular, medium, semibold, bold

        var label: String {
            switch self {
            case .standard: return "Default (stock)"
            case .light: return "Light"
            case .regular: return "Regular"
            case .medium: return "Medium"
            case .semibold: return "Semibold"
            case .bold: return "Bold"
            }
        }

        static let regularChoices: [Weight] = [.standard, .light, .regular, .medium]
        static let boldChoices: [Weight] = [.standard, .medium, .semibold, .bold]

        /// Normalised (lowercase, no spaces/hyphens) names that count as
        /// this weight.
        private var aliases: [String] {
            switch self {
            case .standard: return []
            case .light: return ["light"]
            case .regular: return ["regular", "book", "roman"]
            case .medium: return ["medium"]
            case .semibold: return ["semibold", "demibold"]
            case .bold: return ["bold"]
            }
        }

        /// The upright style name `family` uses for this weight, or nil.
        func styleName(in family: String) -> String? {
            guard self != .standard else { return nil }
            return Weight.uprightStyles(family).first { aliases.contains(Weight.normalise($0)) }
        }

        private static func normalise(_ name: String) -> String {
            name.lowercased().filter { $0.isLetter }
        }

        nonisolated(unsafe) private static var stylesCache: [String: [String]] = [:]

        /// The family's non-italic style names, as Core Text registers them.
        private static func uprightStyles(_ family: String) -> [String] {
            if let cached = stylesCache[family] { return cached }
            let query = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: family] as CFDictionary)
            let matches = CTFontDescriptorCreateMatchingFontDescriptors(query, nil) as? [CTFontDescriptor] ?? []
            let styles = matches.compactMap { CTFontDescriptorCopyAttribute($0, kCTFontStyleNameAttribute) as? String }
                .filter { !$0.lowercased().contains("italic") && !$0.lowercased().contains("oblique") }
            stylesCache[family] = styles
            return styles
        }
    }

    struct Look: Equatable {
        var fontFamily: String
        var fontSize: Double
        var cellHeight: Double
        var paddingX: Double
        var paddingY: Double
        var paddingBalance: Bool
        var ink: String
        var faintOpacity: Double
        // Text
        var regularWeight: String
        var boldWeight: String
        var thicken: Bool
        var thickenStrength: Double
        var letterSpacing: Double
        var contextualAlternates: Bool
        var ligatures: Bool
    }

    /// What ships: `GhosttiesConfigDefaults` (Geist Mono 14, +28% cell height,
    /// 24pt balanced padding, faint 0.7, thicken off, 0% cell width).
    static let stockLook = Look(
        fontFamily: "Geist Mono", fontSize: 14, cellHeight: 28,
        paddingX: 24, paddingY: 24, paddingBalance: true,
        ink: Ink.theme.rawValue, faintOpacity: 0.7,
        regularWeight: Weight.standard.rawValue, boldWeight: Weight.standard.rawValue,
        thicken: false, thickenStrength: 255, letterSpacing: 0,
        contextualAlternates: true, ligatures: true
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
        case regularWeight, boldWeight, thicken, thickenStrength, letterSpacing, contextualAlternates, ligatures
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
        if let value = flag(.paddingBalance, defaults) { look.paddingBalance = value }
        if let value = defaults.string(forKey: key(.ink)) { look.ink = value }
        if let value = number(.faintOpacity, defaults) { look.faintOpacity = value }
        if let value = defaults.string(forKey: key(.regularWeight)) { look.regularWeight = value }
        if let value = defaults.string(forKey: key(.boldWeight)) { look.boldWeight = value }
        if let value = flag(.thicken, defaults) { look.thicken = value }
        if let value = number(.thickenStrength, defaults) { look.thickenStrength = value }
        if let value = number(.letterSpacing, defaults) { look.letterSpacing = value }
        if let value = flag(.contextualAlternates, defaults) { look.contextualAlternates = value }
        if let value = flag(.ligatures, defaults) { look.ligatures = value }
        return look
    }

    private static func number(_ dial: Dial, _ defaults: UserDefaults) -> Double? {
        (defaults.object(forKey: key(dial)) as? NSNumber)?.doubleValue
    }

    private static func flag(_ dial: Dial, _ defaults: UserDefaults) -> Bool? {
        defaults.object(forKey: key(dial)) == nil ? nil : defaults.bool(forKey: key(dial))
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
        // Text. A weight the family lacks (or the built-in face, which
        // `font-style` cannot address) writes `default`.
        let ink = Ink(rawValue: look.ink) ?? .theme
        let family = look.fontFamily == builtInFont ? nil : look.fontFamily
        func style(_ raw: String) -> String {
            guard let family, let weight = Weight(rawValue: raw) else { return Weight.standard.rawValue }
            return weight.styleName(in: family).map { #""\#($0)""# } ?? Weight.standard.rawValue
        }
        lines += [
            "font-style = \(style(look.regularWeight))",
            "font-style-bold = \(style(look.boldWeight == Weight.standard.rawValue ? ink.boldWeight.rawValue : look.boldWeight))",
            "font-thicken = \(look.thicken)",
            "font-thicken-strength = \(Int(look.thickenStrength.rounded()))",
            "adjust-cell-width = \(format(look.letterSpacing))%",
        ]
        // `font-feature` is a list later files append to; only the "off"
        // settings are written, so the user's own features stay.
        if !look.contextualAlternates { lines.append("font-feature = -calt") }
        if !look.ligatures { lines.append("font-feature = -liga") }
        lines += ink.lines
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

    private struct CaptureStep {
        var preset: Preset?
        var font: String?
        var moves: [(dial: Dial, value: Any)] = []
    }

    /// One capture step, or nil when any part of it doesn't parse.
    private static func captureStep(_ step: String) -> CaptureStep? {
        var fields = step.split(separator: "+").map(String.init)
        guard !fields.isEmpty else { return nil }
        let head = fields.removeFirst().split(separator: "@", maxSplits: 1).map(String.init)
        var result = CaptureStep(preset: Preset(rawValue: head[0]))
        guard result.preset != nil || head[0] == "-" else { return nil }
        if head.count == 2 {
            guard let choice = fontChoices.first(where: { $0.label == head[1] || $0.value == head[1] })
            else { return nil }
            result.font = choice.value
        }
        let stringDials: [Dial] = [.fontFamily, .ink, .regularWeight, .boldWeight]
        for field in fields {
            let pair = field.split(separator: "=", maxSplits: 1).map(String.init)
            guard pair.count == 2, let dial = Dial(rawValue: pair[0]) else { return nil }
            let value: Any
            if stringDials.contains(dial) {
                value = pair[1]
            } else if pair[1] == "true" || pair[1] == "false" {
                value = pair[1] == "true"
            } else if let number = Double(pair[1]) {
                value = number
            } else {
                return nil
            }
            result.moves.append((dial, value))
        }
        return result
    }

    /// `GHOSTTIES_CAPTURE_TERMINAL_TYPE_SEQUENCE=<seconds>:<step>,<step>,...`
    /// (capture fixture only): every `seconds` after launch, snaps to the next
    /// step through the same path as the panel's picker, live on the open
    /// terminal. A step is a preset (`stock`, `34`...`37`), optionally with
    /// `@<font>` to move the Font dial after the snap, where `<font>` is a
    /// Font dial label or value (`36@Monaspace Neon`), then any number of
    /// `+<dial>=<value>` moves (`stock+thicken=true+letterSpacing=10`;
    /// stored with the type the panel writes for that dial). Preset `-`
    /// keeps the current dials instead of snapping.
    /// Writes only the fixture's throwaway suite.
    @MainActor
    static func runCaptureSequence() {
        guard CaptureFixture.isActive,
              let raw = ProcessInfo.processInfo.environment["GHOSTTIES_CAPTURE_TERMINAL_TYPE_SEQUENCE"],
              let colon = raw.firstIndex(of: ":"),
              let interval = Double(raw[..<colon]), interval > 0
        else { return }
        let steps = raw[raw.index(after: colon)...].split(separator: ",").compactMap { captureStep(String($0)) }
        for (index, step) in steps.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + interval * Double(index + 1)) {
                if let preset = step.preset { apply(preset, defaults: SidebarDialTuning.store) }
                if let font = step.font { SidebarDialTuning.store.set(font, forKey: key(.fontFamily)) }
                for (dial, value) in step.moves { SidebarDialTuning.store.set(value, forKey: key(dial)) }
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
    var regularWeight: String
    var boldWeight: String
    var thicken: Bool
    var thickenStrength: Double
    var letterSpacing: Double
    var contextualAlternates: Bool
    var ligatures: Bool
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
            faintOpacity: look.faintOpacity,
            regularWeight: look.regularWeight,
            boldWeight: look.boldWeight,
            thicken: look.thicken,
            thickenStrength: look.thickenStrength,
            letterSpacing: look.letterSpacing,
            contextualAlternates: look.contextualAlternates,
            ligatures: look.ligatures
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
        set(.regularWeight, \.regularWeight)
        set(.boldWeight, \.boldWeight)
        set(.thicken, \.thicken)
        set(.thickenStrength, \.thickenStrength)
        set(.letterSpacing, \.letterSpacing)
        set(.contextualAlternates, \.contextualAlternates)
        set(.ligatures, \.ligatures)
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
            .slider("fontSize", keyPath: \.fontSize, label: "Font size (ships 14)", range: 10...20, step: 0.5, unit: "pt"),
            .slider("cellHeight", keyPath: \.cellHeight, label: "Cell height (ships 28)", range: -10...60, step: 1, unit: "%"),
            .slider("paddingX", keyPath: \.paddingX, label: "Padding X (ships 24)", range: 0...64, step: 1, unit: "pt"),
            .slider("paddingY", keyPath: \.paddingY, label: "Padding Y (ships 24)", range: 0...64, step: 1, unit: "pt"),
            .toggle("paddingBalance", keyPath: \.paddingBalance, label: "Balance padding (ships on; live padding needs this on)"),
            .select(
                "ink", keyPath: \.ink, label: "Ink & palette",
                options: TerminalTypeTuning.Ink.allCases.map { DialOption($0.rawValue, label: $0.label) }
            ),
            .slider("faintOpacity", keyPath: \.faintOpacity, label: "Faint opacity (ships 0.7)", range: 0.2...1, step: 0.01),
            // Weights only apply to an installed family that has them (not
            // Built-in); a missing weight falls back to Default.
            .group("text", label: "Text", children: [
                .select(
                    "regularWeight", keyPath: \.regularWeight, label: "Regular weight",
                    options: TerminalTypeTuning.Weight.regularChoices.map { DialOption($0.rawValue, label: $0.label) }
                ),
                .select(
                    "boldWeight", keyPath: \.boldWeight, label: "Bold weight (ink 37: Semibold)",
                    options: TerminalTypeTuning.Weight.boldChoices.map { DialOption($0.rawValue, label: $0.label) }
                ),
                .toggle("thicken", keyPath: \.thicken, label: "Thicken strokes (ships off)"),
                .slider("thickenStrength", keyPath: \.thickenStrength, label: "Thicken strength (off by default)", range: 0...255, step: 1),
                .slider("letterSpacing", keyPath: \.letterSpacing, label: "Letter spacing (ships 0, cell width)", range: -10...20, step: 1, unit: "%"),
                .toggle("contextualAlternates", keyPath: \.contextualAlternates, label: "Code ligatures & texture healing (calt)"),
                .toggle("ligatures", keyPath: \.ligatures, label: "Standard ligatures (liga)"),
            ]),
        ]
    }
}
#endif
