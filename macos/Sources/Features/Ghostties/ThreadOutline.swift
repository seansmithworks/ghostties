import SwiftUI

/// Nested dispatcher threads in the one-view list (Design A, "outline
/// disclosure", Sean 2026-12-07): a dispatcher's row carries a chevron in the
/// headers' count column, its threads sit under it, indented on a thin guide
/// rail, expanded by default. Folded, the dispatcher's row reads "N threads ·
/// N needs you". At most `visibleChildLimit` threads show, those that need
/// the user first, then "+M more". Only active and inactive threads show;
/// archived ones are left to History.
///
/// Two levels at most: a session nests under its parent only when that
/// parent is listed in the same project and has no parent itself. Anything
/// else (a missing, archived or nested parent) shows flat, as if it had none.
enum ThreadOutline {
    /// The most threads a dispatcher shows before "+M more".
    static let visibleChildLimit = 5

    /// Which dispatchers are folded: comma-separated session ids
    /// (`ProjectAccordionState`'s stored form). Expanded by default.
    static let collapsedKey = "ghostties.sidebar.collapsedDispatchers"

    /// How far a thread's row sits in from its dispatcher's: half the
    /// project tile, so the guide rail runs under the dispatcher's glyph.
    static let indent: CGFloat = Space.s16

    /// The guide rail's width.
    static let guideWidth: CGFloat = 1

    /// The guide rail's leading x in a row, on the sidebar: under the
    /// dispatcher's glyph, the centre of its tile-wide slot.
    static func guideX(rowLeadingPadding: CGFloat = SidebarDialTuning.rowLeadingPadding(),
                       tileSize: CGFloat = RailProjectTile.size(.sidebar)) -> CGFloat {
        rowLeadingPadding + tileSize / 2
    }

    /// The clear gap between the guide rail and a thread's card.
    static let cardGap: CGFloat = Space.s4

    /// How far past `indent` a thread's card (its selection outline and
    /// tint) starts, so the card begins right of the guide rail and the
    /// rail runs unbroken beside it. Only the card moves: the row's
    /// content keeps its place (`RecentsRowView` takes this back off the
    /// content's leading padding). 0 when the indent already clears the rail.
    static func cardShift(rowLeadingPadding: CGFloat = SidebarDialTuning.rowLeadingPadding(),
                          tileSize: CGFloat = RailProjectTile.size(.sidebar)) -> CGFloat {
        max(0, guideX(rowLeadingPadding: rowLeadingPadding, tileSize: tileSize) + guideWidth + cardGap - indent)
    }

    /// The "+M more" line's height.
    static let moreLineHeight: CGFloat = Space.s24

    /// The parent a child opened by `caller` records: the caller's own
    /// dispatcher when the caller is a thread, else the caller. A thread's
    /// thread therefore lands beside it, never under it.
    static func parentId(forChildOpenedBy caller: AgentSession) -> UUID {
        caller.parentSessionId ?? caller.id
    }

    /// A folded dispatcher's second line, or what an expanded one would
    /// read: "3 threads · 1 needs you", the needs-you part only above 0.
    struct Summary: Equatable {
        var threads: Int
        var needYou: Int
        var isCollapsed: Bool

        var label: String {
            let threads = "\(threads) \(threads == 1 ? "thread" : "threads")"
            return needYou > 0 ? "\(threads) · \(SessionNeedsYou.needYouPhrase(needYou))" : threads
        }
    }

    /// A row's place in its project's outline.
    enum Role: Equatable {
        case flat
        case dispatcher(Summary)
        case child

        var summary: Summary? {
            if case .dispatcher(let summary) = self { return summary }
            return nil
        }

        /// The second line a folded dispatcher shows in place of its own.
        var collapsedSubtitle: String? {
            summary.flatMap { $0.isCollapsed ? $0.label : nil }
        }
    }

    /// One line of a project's outline.
    enum Line: Equatable {
        case session(AgentSession, Role)
        /// The cap's toggle under a dispatcher with more threads than
        /// `visibleChildLimit`: "+M more" (`count` hidden) while capped,
        /// "Show less" at the end of the full list once its dispatcher is in
        /// `Context.expanded` (`count` is then how many showing it would hide).
        case more(dispatcherId: UUID, count: Int)
    }

    /// What the outline needs beyond a project's listed sessions.
    struct Context {
        /// Folded dispatchers (`collapsedKey`).
        var collapsed: Set<UUID> = []
        /// Sessions that show only as a listed dispatcher's threads: the
        /// inactive ones (ran this launch, then stopped). One without a
        /// listed dispatcher stays in History, as before.
        var extras: [AgentSession] = []
        /// Whether a thread genuinely needs the user (`SessionNeedsYou`).
        var needsYou: (AgentSession) -> Bool = { _ in false }
        /// Dispatchers whose "+M more" was clicked: all their threads show,
        /// then "Show less". In memory only; a relaunch starts capped.
        var expanded: Set<UUID> = []
        /// The selected session. A selected thread always shows: its
        /// dispatcher draws unfolded and the cap lets it through.
        var selectedId: UUID? = nil
    }

    /// The dispatcher `session` nests under, among `listed` by id: its
    /// parent, when that is listed, in the same project, and top-level.
    static func parent(of session: AgentSession, in listed: [UUID: AgentSession]) -> AgentSession? {
        guard let parentId = session.parentSessionId, parentId != session.id,
              let parent = listed[parentId],
              parent.projectId == session.projectId,
              parent.parentSessionId == nil else { return nil }
        return parent
    }

    /// One project's `rows` (its listed sessions, in order) as an outline:
    /// each dispatcher followed by its threads (unless folded), capped at
    /// `limit` with those that need the user first, then "+M more"; every
    /// other row as it was. `context.extras` join as threads only.
    static func lines(_ rows: [AgentSession], context: Context = Context(), limit: Int = visibleChildLimit) -> [Line] {
        let listed = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let listedIds = Set(listed.keys)
        var threads: [UUID: [AgentSession]] = [:]
        for session in rows + context.extras.filter({ !listedIds.contains($0.id) }) {
            if let parent = parent(of: session, in: listed) {
                threads[parent.id, default: []].append(session)
            }
        }
        guard !threads.isEmpty else { return rows.map { .session($0, .flat) } }

        var lines: [Line] = []
        for row in rows where parent(of: row, in: listed) == nil {
            guard let children = threads[row.id] else {
                lines.append(.session(row, .flat))
                continue
            }
            let needing = children.filter(context.needsYou)
            let holdsSelection = context.selectedId.map { id in children.contains { $0.id == id } } ?? false
            let isCollapsed = context.collapsed.contains(row.id) && !holdsSelection
            lines.append(.session(row, .dispatcher(Summary(threads: children.count, needYou: needing.count, isCollapsed: isCollapsed))))
            guard !isCollapsed else { continue }
            let ordered = needing + children.filter { !context.needsYou($0) }
            guard ordered.count > limit else {
                lines += ordered.map { .session($0, .child) }
                continue
            }
            if context.expanded.contains(row.id) {
                lines += ordered.map { .session($0, .child) }
                lines.append(.more(dispatcherId: row.id, count: ordered.count - limit))
                continue
            }
            // Capped: the first `limit`, plus the selected thread in its
            // place when the cap would hide it.
            let shown = ordered.enumerated().filter { $0.offset < limit || $0.element.id == context.selectedId }.map(\.element)
            lines += shown.map { .session($0, .child) }
            if ordered.count > shown.count {
                lines.append(.more(dispatcherId: row.id, count: ordered.count - shown.count))
            }
        }
        return lines
    }

    /// "+3 more", or "Show less" once expanded.
    static func moreLabel(count: Int, isExpanded: Bool = false) -> String {
        isExpanded ? "Show less" : "+\(count) more"
    }

    /// What VoiceOver reads for the cap's toggle.
    static func moreAccessibilityLabel(count: Int, isExpanded: Bool) -> String {
        isExpanded ? "Show fewer threads" : "Show \(count) more \(count == 1 ? "thread" : "threads")"
    }

    /// The cap's toggle: lifts or restores `dispatcherId`'s cap in `expanded`
    /// (the list's in-memory set), on the fold's spring. Reduce Motion: instant.
    static func toggleCap(_ dispatcherId: UUID, expanded: Binding<Set<UUID>>) {
        let opening = !expanded.wrappedValue.contains(dispatcherId)
        withAnimation(ProjectAccordionState.toggleAnimation(unfolding: opening)) {
            if opening { expanded.wrappedValue.insert(dispatcherId) } else { expanded.wrappedValue.remove(dispatcherId) }
        }
    }

    /// A click on a dispatcher's chevron: folds or unfolds its threads on
    /// the fold's spring, written through `collapsedRaw` (the list's
    /// `@AppStorage` binding, so it persists). Reduce Motion: instant.
    static func toggle(_ dispatcherId: UUID, collapsedRaw: Binding<String>) {
        let unfolding = ProjectAccordionState.decode(collapsedRaw.wrappedValue).contains(dispatcherId)
        withAnimation(ProjectAccordionState.toggleAnimation(unfolding: unfolding)) {
            collapsedRaw.wrappedValue = ProjectAccordionState.toggled(collapsedRaw.wrappedValue, dispatcherId)
        }
    }
}

/// A dispatcher row's chevron (`ThreadOutline`): in the headers' count
/// column, on the count's own trailing frame and ride, like the idle fold's
/// (`IdleProjectsFoldRow`). Pointing right while folded, down while open;
/// it turns on the fold's spring with the click that toggles it.
struct ThreadDisclosure {
    let isCollapsed: Bool
    let onToggle: () -> Void
}

/// The guide rail beside a dispatcher's threads: a hairline under the
/// dispatcher's glyph, reaching up through the row gap so consecutive
/// threads draw one line. Fades with the labels on the way to the rail.
struct ThreadGuideRail: View {
    @ChromeScheme private var colorScheme

    var body: some View {
        Rectangle()
            .fill(SidebarColors.tileFill(colorScheme))
            .frame(width: ThreadOutline.guideWidth)
            .padding(.top, -SidebarDialTuning.rowGap())
            .padding(.leading, ThreadOutline.guideX())
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// "+M more" under a dispatcher's capped threads, aligned with their titles,
/// the guide rail running beside it.
struct ThreadMoreLine: View {
    let count: Int
    var isExpanded = false
    var staggerIndex: Int = 0
    var onToggle: () -> Void = {}

    @ChromeScheme private var colorScheme
    @EnvironmentObject private var widthModel: SidebarWidthModel
    @Environment(\.sidebarMorphOverride) private var morphOverride
    @Environment(\.sidebarMorphDials) private var morphDials
    @AppStorage(SidebarDialTuning.epochKey, store: SidebarDialTuning.store) private var dialEpochTick = 0

    var body: some View {
        let progress = morphOverride ?? widthModel.morph
        let dials = widthModel.metrics(progress, dials: morphDials).dials
        Button(action: onToggle) {
            Text(ThreadOutline.moreLabel(count: count, isExpanded: isExpanded))
            .typeRamp(.label, tuned: SidebarDialTuning.rowSubtitleSize())
            .monospacedDigit()
            .foregroundStyle(SidebarColors.secondaryText(colorScheme))
            .lineLimit(1)
            .padding(.leading, SidebarDialTuning.rowLeadingPadding() + ThreadOutline.indent + dials.sidebarTileSize + dials.sidebarLabelSpacing)
            .frame(maxWidth: .infinity, minHeight: ThreadOutline.moreLineHeight, maxHeight: ThreadOutline.moreLineHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(alignment: .leading) { ThreadGuideRail() }
        .modifier(MorphLabelFade(staggerIndex: staggerIndex))
        // On the rail the line has faded out; nothing to click there.
        .allowsHitTesting(progress < 0.5)
        .accessibilityLabel(ThreadOutline.moreAccessibilityLabel(count: count, isExpanded: isExpanded))
    }
}
