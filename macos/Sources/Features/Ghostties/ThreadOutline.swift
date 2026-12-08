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
        /// "+M more" under a dispatcher's capped threads.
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
            let isCollapsed = context.collapsed.contains(row.id)
            lines.append(.session(row, .dispatcher(Summary(threads: children.count, needYou: needing.count, isCollapsed: isCollapsed))))
            guard !isCollapsed else { continue }
            let ordered = needing + children.filter { !context.needsYou($0) }
            lines += ordered.prefix(limit).map { .session($0, .child) }
            if ordered.count > limit {
                lines.append(.more(dispatcherId: row.id, count: ordered.count - limit))
            }
        }
        return lines
    }

    /// "+3 more".
    static func moreLabel(count: Int) -> String { "+\(count) more" }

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
    var staggerIndex: Int = 0

    @ChromeScheme private var colorScheme
    @EnvironmentObject private var widthModel: SidebarWidthModel
    @Environment(\.sidebarMorphOverride) private var morphOverride
    @Environment(\.sidebarMorphDials) private var morphDials
    @AppStorage(SidebarDialTuning.epochKey, store: SidebarDialTuning.store) private var dialEpochTick = 0

    var body: some View {
        let progress = morphOverride ?? widthModel.morph
        let dials = widthModel.metrics(progress, dials: morphDials).dials
        Text(ThreadOutline.moreLabel(count: count))
            .typeRamp(.label, tuned: SidebarDialTuning.rowSubtitleSize())
            .monospacedDigit()
            .foregroundStyle(SidebarColors.secondaryText(colorScheme))
            .lineLimit(1)
            .padding(.leading, SidebarDialTuning.rowLeadingPadding() + ThreadOutline.indent + dials.sidebarTileSize + dials.sidebarLabelSpacing)
            .frame(maxWidth: .infinity, minHeight: ThreadOutline.moreLineHeight, maxHeight: ThreadOutline.moreLineHeight, alignment: .leading)
            .background(alignment: .leading) { ThreadGuideRail() }
            .modifier(MorphLabelFade(staggerIndex: staggerIndex))
            .accessibilityLabel("\(count) more \(count == 1 ? "thread" : "threads")")
    }
}
