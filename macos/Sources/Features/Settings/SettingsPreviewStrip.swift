import AppKit
import GhosttiesCore
import SwiftUI

/// The live strip above a visual pane's form (card 11, "Preview strip"): a
/// crop of the Ghostties window, the sidebar at left and the terminal at
/// right, drawn from the same values the real window reads, so it redraws
/// the moment a setting changes. A faithful simplified rendering: the real
/// tile face (`ProjectMonogramTileFace`), the real tile sizes
/// (`SidebarRowIcons.sidebarTiles`), the real second-line rule
/// (`SessionRowSecondLine`), the real chrome colours (`ChromeTheme`); the
/// rows themselves are lighter than the sidebar's.
struct SettingsPreviewStrip<Sidebar: View>: View {
    struct Palette {
        var chrome: Color
        var canvas: Color
        var text: Color
        var accents: [Color]
    }

    let palette: Palette
    /// The tallest the sidebar content gets (`SettingsPreviewSidebar.tallestHeight`
    /// or the sketch's `height`). Constant across the Icons and Text
    /// options, so the controls below the strip never move.
    let contentHeight: CGFloat
    @ViewBuilder let sidebar: () -> Sidebar

    /// The traffic lights' row: 12 above, 9 tall, 10 below.
    static var headerTop: CGFloat { 12 }
    static var lightSize: CGFloat { 9 }
    static var headerBottom: CGFloat { 10 }
    static var bottomPadding: CGFloat { 12 }

    /// The strip's height for sidebar content `contentHeight` tall: the
    /// header, the content whole, and the bottom padding.
    static func height(contentHeight: CGFloat) -> CGFloat {
        headerTop + lightSize + headerBottom + contentHeight + bottomPadding
    }

    static var sidebarWidth: CGFloat { 248 }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                trafficLights
                    .padding(.leading, 12)
                    .padding(.top, Self.headerTop)
                    .padding(.bottom, Self.headerBottom)
                sidebar()
                Spacer(minLength: 0)
            }
            // As tall as the tallest content, so no option cuts a row.
            .frame(width: Self.sidebarWidth, height: Self.height(contentHeight: contentHeight), alignment: .topLeading)
            .background(palette.chrome)
            terminal
        }
        .frame(height: Self.height(contentHeight: contentHeight))
        .clipShape(RoundedRectangle(cornerRadius: Radius.r12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.r12, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Preview of the Ghostties window")
    }

    private var trafficLights: some View {
        HStack(spacing: 6) {
            ForEach(0..<3, id: \.self) { _ in
                Circle().fill(palette.text.opacity(0.25)).frame(width: Self.lightSize, height: Self.lightSize)
            }
        }
    }

    /// Lines of "output" as bars in the theme's own palette colours: what
    /// changes with a theme is colour, so no invented transcript.
    private var terminal: some View {
        let widths: [CGFloat] = [0.42, 0.7, 0.55, 0.3, 0.64, 0.48, 0.76, 0.36]
        return VStack(alignment: .leading, spacing: 9) {
            ForEach(widths.indices, id: \.self) { index in
                GeometryReader { geo in
                    Capsule()
                        .fill(index == 0 ? palette.text : palette.accents.isEmpty
                            ? palette.text.opacity(0.6)
                            : palette.accents[index % palette.accents.count].opacity(0.85))
                        .frame(width: geo.size.width * widths[index], height: 7)
                }
                .frame(height: 7)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.top, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(palette.canvas)
    }
}

extension SettingsPreviewStrip.Palette {
    /// The colours the workspace window draws now (`ChromeThemeStore`),
    /// falling back to the Ghostties pair for `scheme`.
    @MainActor
    static func current(_ scheme: ColorScheme) -> Self {
        let theme = ChromeThemeStore.shared.current ?? ChromeTheme.active(scheme)
        return Self(chrome: Color(theme.chrome), canvas: Color(theme.canvas), text: Color(theme.ink), accents: [])
    }

    /// One bundled theme's colours.
    static func theme(_ preview: ThemePreview) -> Self {
        Self(chrome: preview.chrome, canvas: preview.canvas, text: preview.text, accents: preview.accents)
    }
}

// MARK: - Sidebar rows

/// One project in the preview's sidebar: its tile and name, and the threads
/// drawn under it.
struct SettingsPreviewProject: Identifiable {
    struct Thread: Identifiable {
        let id: UUID
        let name: String
        let kind: SessionStatusGlyphKind
    }

    let id: UUID
    let name: String
    let monogram: String
    let icon: NSImage?
    let isSelected: Bool
    let threads: [Thread]

    /// The most `sample` ever draws: `sampleLimit` projects, the expanded one
    /// with a thread per sample status.
    static let sampleLimit = 3
    static let sampleStatuses: [SessionStatusGlyphKind] = [.needsInput, .working, .done]
    static var fullestSample: [SettingsPreviewProject] {
        (0..<sampleLimit).map { index in
            SettingsPreviewProject(
                id: UUID(), name: "", monogram: "", icon: nil, isSelected: index == 0,
                threads: index == 0 ? sampleStatuses.map { Thread(id: UUID(), name: "", kind: $0) } : []
            )
        }
    }

    /// The sidebar's first `limit` projects in its order, `selected` (or
    /// the first) expanded with up to three of its threads. Thread statuses
    /// are a fixed needs-you / working / done sample, so the Text setting
    /// always has a row it changes.
    @MainActor
    static func sample(
        model: ProjectsSettingsModel,
        selected: UUID? = nil,
        limit: Int = SettingsPreviewProject.sampleLimit
    ) -> [SettingsPreviewProject] {
        let all = model.projects
        let monograms = ProjectMonogram.monograms(for: all.map(\.name))
        var shown = Array(zip(all, monograms).prefix(limit))
        if let selected, !shown.contains(where: { $0.0.id == selected }),
           let index = all.firstIndex(where: { $0.id == selected }) {
            shown = Array(shown.prefix(limit - 1)) + [(all[index], monograms[index])]
        }
        let expanded = selected ?? shown.first?.0.id
        let kinds = sampleStatuses
        return shown.map { project, monogram in
            let threads = project.id == expanded
                ? zip(model.store.sessions(for: project.id).prefix(kinds.count), kinds).map {
                    Thread(id: $0.0.id, name: $0.0.name, kind: $0.1)
                }
                : []
            return SettingsPreviewProject(
                id: project.id,
                name: project.name,
                monogram: monogram,
                icon: model.icon(for: project),
                isSelected: project.id == selected,
                threads: threads
            )
        }
    }
}

/// The preview's sidebar: project headers with their tiles, threads under
/// the expanded one, at the Icons and Text settings given.
struct SettingsPreviewSidebar: View {
    let projects: [SettingsPreviewProject]
    let icons: SidebarRowIcons
    let text: SidebarRowText

    @ChromeScheme private var colorScheme

    // Row metrics, shared by the layout below and `height(...)`.
    private static let stackSpacing: CGFloat = 2
    private static let headerPadding: CGFloat = 8
    private static let minHeaderContent: CGFloat = 20
    private static let rowVerticalPadding: CGFloat = 3
    private static let lineSpacing: CGFloat = 1

    /// The content's height for one `icons` x `text` option: headers and
    /// rows at their line boxes.
    static func height(projects: [SettingsPreviewProject], icons: SidebarRowIcons, text: SidebarRowText) -> CGFloat {
        let tiles = icons.sidebarTiles()
        var heights: [CGFloat] = []
        for project in projects {
            heights.append(max(tiles.projectTile, minHeaderContent) + headerPadding)
            for thread in project.threads {
                var line = TypeRole.body.lineHeight
                if SessionRowSecondLine.isShown(thread.kind, text: text) {
                    line += lineSpacing + TypeRole.label.lineHeight
                }
                heights.append(line + 2 * rowVerticalPadding)
            }
        }
        return heights.reduce(0, +) + stackSpacing * CGFloat(max(heights.count - 1, 0))
    }

    /// The tallest `height` over every Icons x Text option for the fullest
    /// sample (`SettingsPreviewProject.fullestSample`): one constant for
    /// every pane that hosts the strip.
    static func tallestHeight(projects: [SettingsPreviewProject] = SettingsPreviewProject.fullestSample) -> CGFloat {
        SidebarRowIcons.allCases.flatMap { icons in
            SidebarRowText.allCases.map { height(projects: projects, icons: icons, text: $0) }
        }.max() ?? 0
    }

    var body: some View {
        let theme = ChromeThemeStore.shared.current ?? ChromeTheme.active(colorScheme)
        let tiles = icons.sidebarTiles()
        VStack(alignment: .leading, spacing: Self.stackSpacing) {
            ForEach(projects) { project in
                header(project, tiles: tiles, theme: theme)
                ForEach(project.threads) { thread in
                    row(thread, tiles: tiles, theme: theme)
                }
            }
        }
        .padding(.horizontal, 8)
        .animation(.spring(response: 0.3, dampingFraction: 0.9), value: icons)
        .animation(.spring(response: 0.3, dampingFraction: 0.9), value: text)
    }

    private func header(_ project: SettingsPreviewProject, tiles: SidebarTileSizes, theme: ChromeTheme) -> some View {
        HStack(spacing: SidebarTileSizes.labelSpacing(tile: tiles.projectTile)) {
            if tiles.projectTile > 0 {
                ProjectMonogramTileFace(
                    monogram: project.monogram,
                    size: tiles.projectTile,
                    textSize: tiles.projectText,
                    isSelectedProject: project.isSelected,
                    icon: project.icon
                )
            }
            Text(project.name)
                .typeRamp(.body, .semibold)
                .foregroundStyle(Color(theme.ink))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .frame(height: max(tiles.projectTile, Self.minHeaderContent) + Self.headerPadding)
        .background(
            RoundedRectangle(cornerRadius: Radius.r8, style: .continuous)
                .fill(project.isSelected ? Color(theme.lifted(.container)) : .clear)
        )
    }

    private func row(_ thread: SettingsPreviewProject.Thread, tiles: SidebarTileSizes, theme: ChromeTheme) -> some View {
        let secondLine = SessionRowSecondLine.isShown(thread.kind, text: text)
        return HStack(spacing: SidebarTileSizes.labelSpacing(tile: tiles.projectTile)) {
            if tiles.projectTile > 0 {
                Color.clear.frame(width: tiles.projectTile, height: 1)
            }
            VStack(alignment: .leading, spacing: Self.lineSpacing) {
                Text(thread.name)
                    .typeRamp(.body)
                    .foregroundStyle(Color(theme.ink))
                    .lineLimit(1)
                if secondLine {
                    Text(thread.kind.spokenStatus.prefix(1).uppercased() + thread.kind.spokenStatus.dropFirst())
                        .typeRamp(.label)
                        .foregroundStyle(theme.inkSecondaryColor)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if tiles.threadIcon > 0, let symbol = thread.kind.symbol {
                Text(symbol)
                    .font(.icon(tiles.threadIcon, weight: .semibold))
                    .foregroundStyle(theme.inkSecondaryColor)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, Self.rowVerticalPadding)
    }
}

/// Appearance's sidebar: rows as bars in a theme's own ink, since a theme
/// changes colour, not content.
struct SettingsPreviewSidebarSketch: View {
    let ink: Color
    let inkSecondary: Color

    private static let rowSpacing: CGFloat = 12
    private static let rowHeight: CGFloat = 18
    private static let topPadding: CGFloat = 4
    private static let rowWidths: [(indent: Bool, width: CGFloat)] = [(false, 96), (true, 120), (true, 84), (false, 72), (false, 108)]

    /// The sketch's content height.
    static var height: CGFloat {
        topPadding + rowHeight * CGFloat(rowWidths.count) + rowSpacing * CGFloat(rowWidths.count - 1)
    }

    var body: some View {
        let rows = Self.rowWidths
        VStack(alignment: .leading, spacing: Self.rowSpacing) {
            ForEach(rows.indices, id: \.self) { index in
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: Radius.r4, style: .continuous)
                        .fill(rows[index].indent ? .clear : inkSecondary.opacity(0.5))
                        .frame(width: Self.rowHeight, height: Self.rowHeight)
                    Capsule()
                        .fill(rows[index].indent ? inkSecondary : ink)
                        .frame(width: rows[index].width, height: 7)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, Self.topPadding)
    }
}
