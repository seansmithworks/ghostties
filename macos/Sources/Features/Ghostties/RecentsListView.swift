import SwiftUI
import GhosttiesCore
import UniformTypeIdentifiers

/// The Sessions tab content: a flat, time-sorted list of all sessions across projects.
///
/// Layout (mock I3, `SidebarSessionSections`):
///   Pinned 2  (isPinned — hidden when empty; stays pinned whether open or closed)
///   Active 5  (the session's terminal is open — see `SessionBucket.membership`)
///   History   (one row standing in for every inactive + archived session;
///              selecting it opens the history browser in the canvas),
///              pinned above the tray; hidden unless "History in sidebar" is on
/// Section labels are quiet, non-collapsible headers — no chevrons.
struct RecentsListView: View {
    @EnvironmentObject private var store: WorkspaceStore
    @EnvironmentObject private var coordinator: SessionCoordinator

    @State private var editingSessionId: UUID?
    @State private var editingName: String = ""
    @FocusState private var renameFieldFocused: Bool

    /// Transient live-reflow drag state (BACKLOG item G) — the proposed gap
    /// position while a drag is in progress. Never written to the persisted
    /// model; only `performGapDrop`/`applySectionDropAction` (a real drop) do
    /// that. Cleared on a successful drop, on drag-exit-without-a-drop, and
    /// on Escape — see `SessionDragState.cancel()` and
    /// `installDragEndMonitors()`.
    @State private var dragState = SessionDragState()
    /// This list's selected-row motion (`SelectedRowMix`): the sidebar
    /// list, the rail and the hover panel each run their own.
    @StateObject private var mix = SelectedRowMixDriver()
    /// The one-view project drag (`ProjectDragState`) — same lifecycle as
    /// `dragState`, and never set at the same time as it.
    @State private var projectDragState = ProjectDragState()
    /// Each project's icon, copied out of `ProjectIconStore`'s in-memory
    /// cache when the list appears and whenever the store reports a change.
    /// The render path reads this, never the resolver.
    @State private var projectIcons: [UUID: NSImage] = [:]
    @State private var escapeMonitor: Any?
    @State private var mouseUpMonitor: Any?
    @State private var autoScrollTimer: Timer?
    @State private var autoScrollAnchorId: String?

    /// Folded projects in the one-view list (`ProjectAccordionState`).
    @AppStorage(ProjectAccordionState.collapsedKey, store: SidebarDialTuning.store) private var collapsedProjectsRaw = ""
    /// Folded dispatchers in the one-view list (`ThreadOutline`).
    @AppStorage(ThreadOutline.collapsedKey, store: SidebarDialTuning.store) private var collapsedDispatchersRaw = ""
    /// Dispatchers showing all their threads ("+M more" clicked). In memory
    /// only: a relaunch starts capped.
    @State private var expandedDispatchers: Set<UUID> = captureExpandedDispatchers
    #if DEBUG
    /// The "Dispatcher folder" panel's "Demo threads" (`DispatcherDemo`):
    /// an in-memory dispatcher, drawn here and never stored.
    @AppStorage(DispatcherDemo.key, store: SidebarDialTuning.store) private var dispatcherDemoOn = false
    #endif
    /// The idle fold is open (`SidebarIdleFold`).
    @AppStorage(SidebarIdleFold.expandedKey, store: SidebarDialTuning.store) private var idleProjectsExpanded = false
    /// The projects outside the idle fold as they were when the pointer
    /// entered the list; nil while it is outside (`SidebarIdleFold.shown`).
    @State private var idleFoldHeld: Set<UUID>? = captureIdleFoldHeld
    /// The idle fold's open or close in flight (`SidebarFoldMotion`); nil
    /// at rest. A close keeps the idle headers drawn until it lands.
    @State private var idleFoldRun: SidebarFoldMotion.Run? = captureIdleFoldRun
    /// Where the fold's stack draws each tile (`IdleFoldStackCentersKey`).
    @State private var idleFoldStackCenters: [Int: CGPoint] = [:]
    /// The sidebar's mode, which ends a hold when it changes.
    @Environment(\.sidebarMode) private var sidebarMode
    @AppStorage("ghostties.sidebarTab", store: AppDefaults.store) private var sidebarTab: SidebarTab = .projects
    /// `ApprovalFlag`, observed so a needs-you row's Approve/Deny follow it.
    @AppStorage(ApprovalFlag.defaultsKey, store: AppDefaults.store) private var approvalsEnabled = true
    /// Settings > Appearance > Sidebar: which rows draw a second line
    /// (`SessionRowSecondLine`), and their tiles (`SidebarRowIcons`, read
    /// by the rows; held here so the list redraws when it changes).
    @AppStorage(SidebarRowText.key, store: AppDefaults.store) private var rowTextRaw = SidebarRowText.standard.rawValue
    @AppStorage(SidebarRowIcons.key, store: AppDefaults.store) private var rowIconsRaw = SidebarRowIcons.large.rawValue
    /// Bumped by `ClaudeStateStore.promptsDidChange`: a row's prompt can change
    /// under an unchanged indicator, and `ClaudeStateStore` isn't observable.
    @State private var promptRevision = 0

    #if DEBUG
    /// Counts body passes for the morph perf gate (`SidebarMorphGateTests`).
    @Environment(\.morphProbe) private var morphProbe
    #endif

    /// `SessionPinning.isAvailable`, except where a test renders the
    /// Pinned section (`init(previewDragState:pinningAvailable:)`).
    private var pinningAvailable = SessionPinning.isAvailable

    init() {
        #if DEBUG
        self.skipScrollViewForTesting = false
        #endif
    }

    #if DEBUG
    /// Test/preview-only seam for injecting transient drag-reflow state
    /// without driving a real pointer — used by the temporary render-evidence
    /// harness for the live-reflow visual proof. Also renders every section
    /// expanded, unwrapped by `ScrollView` (`skipScrollViewForTesting`) —
    /// `ImageRenderer` does not render `ScrollView` content in that harness's
    /// execution context (confirmed with a trivial `ScrollView { Text(...) }`
    /// control case). This branch must live inside `body` itself, not a
    /// separately-called method, so `@EnvironmentObject` resolves normally
    /// through SwiftUI's own view-graph processing. Never referenced by the
    /// shipped app. `pinningAvailable` lets a test render the Pinned
    /// section, which the shipped app hides (`SessionPinning`).
    init(
        previewDragState: SessionDragState, previewProjectDragState: ProjectDragState = ProjectDragState(),
        pinningAvailable: Bool = SessionPinning.isAvailable
    ) {
        self._dragState = State(initialValue: previewDragState)
        self._projectDragState = State(initialValue: previewProjectDragState)
        self.pinningAvailable = pinningAvailable
        self.skipScrollViewForTesting = true
    }
    #endif

    #if DEBUG
    private let skipScrollViewForTesting: Bool

    /// `false` only for the temporary render-evidence harness. Static
    /// `ImageRenderer` capture (no real interactive drag session, no
    /// WindowServer compositing) renders every `.onDrag`/`.onDrop`-decorated
    /// view with a baked-in "operation not permitted" cursor badge — found
    /// while capturing this feature's own evidence PNGs, confirmed by
    /// removing the modifiers and watching the badge disappear. Real drags
    /// in the shipped app never show this; it is purely a static-capture
    /// artifact, so evidence renders skip attaching the drag modifiers
    /// entirely rather than ship a visibly-wrong screenshot.
    private var dragInteractionsEnabledForRendering: Bool { !skipScrollViewForTesting }
    #else
    private var dragInteractionsEnabledForRendering: Bool { true }
    #endif

    /// Sessions relaunched via a drop onto Active — held in their drop slot
    /// (rendered as Active) until `store.globalStatuses[id]?.isAlive` flips
    /// true, or 5s elapses, whichever comes first. Prevents the "flash in its
    /// old section while the terminal launches" flicker from item 6, without
    /// touching `SessionBucket.membership`. Purely a render-time overlay —
    /// see `applyPendingLaunchOverride(active:inactive:archive:)`. Keyed by a
    /// per-session generation (BACKLOG I) rather than a plain `Set<UUID>`, so
    /// a timeout only ever clears the hold it was scheduled for — see
    /// `PendingLaunchHold`.
    @State private var pendingLaunchGenerations: [UUID: Int] = [:]

    /// Whether the system's Reduce Motion accessibility setting is on — the
    /// reflow gap and section transitions still update instantly, just
    /// without animation, when this is true (item 5).
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// The live-reflow gap, on the `.reflow` spring (`SidebarUISpring`):
    /// snappy, never overshooting, opening or closing. `nil` under Reduce
    /// Motion (item 5).
    private var reflowAnimation: Animation? {
        SidebarUISpring.reflow.animation(reduceMotion: reduceMotion)
    }

    var body: some View {
        #if DEBUG
        let _ = morphProbe?.evaluated("RecentsListView.body")
        #endif
        // The tiles' sizes are read below (card and column bounds); the body
        // depends on the Icons setting so they follow a change.
        let _ = rowIconsRaw
        // Bound once per body pass — the section model filters the session
        // list into its buckets once (`SidebarSessionSections.make`).
        let sections = SidebarSessionSections.make(
            sessions: store.sessions,
            statuses: store.globalStatuses,
            sessionIdsStartedThisLaunch: coordinator.sessionIdsStartedThisLaunch,
            pinningAvailable: pinningAvailable,
            pairedBrowsers: coordinator.pairedBrowserByTerminal
        )

        // Item 6: hold a just-relaunched session in Active's drop slot until
        // its terminal actually comes up (or the timeout fires) — render-time
        // only, never touches `SessionBucket.membership`. See
        // `applyPendingLaunchOverride`.
        let displayed = applyPendingLaunchOverride(active: sections.active, inactive: sections.inactive, archive: sections.archived)
        let displaySections = withDispatcherDemo(SidebarSessionSections(
            pinned: sections.pinned,
            active: displayed.active,
            inactive: displayed.inactive,
            archived: displayed.archive
        ))

        // The full row id order, used only to walk the list one row at a
        // time during edge auto-scroll (item 4) — never used for membership
        // or persistence.
        let orderedRowIds = displaySections.rowSessions.map { $0.id.uuidString }

        // History (when shown) is pinned below the list as `layout.footer`.
        // The rail is this same list, held at morph 1.
        let layout = displaySections.layout(showsHistory: SidebarDialTuning.historyInSidebar())

        // The selected-row mix reads the selection, its group, the rows and
        // the folds; each change of selection is one event.
        let mixSnapshot = mixSnapshot(displaySections)
        let _ = mix.prime(mixSnapshot)

        VStack(spacing: 0) {
            if store.sessions.isEmpty {
                emptyState
                    .modifier(MorphTrayReserve())
            } else {
                // With History pinned below it, the list stops at History;
                // without, it runs under the floating tray.
                let underTray = layout.footer.isEmpty
                #if DEBUG
                if skipScrollViewForTesting {
                    // See the doc comment on the `previewDragState` init.
                    sectionsContent(displaySections, slots: layout.list)
                        .modifier(SidebarColumnPadding())
                } else {
                    sessionsScrollView(displaySections, slots: layout.list, orderedRowIds: orderedRowIds, underTray: underTray)
                }
                #else
                sessionsScrollView(displaySections, slots: layout.list, orderedRowIds: orderedRowIds, underTray: underTray)
                #endif
            }

            Spacer(minLength: 0)

            // History, outside the scrolling area, so a long list never
            // scrolls it away, one History-to-tray gap above the tray
            // (`MorphHistoryFooterGap`), clear of the floating tray.
            if !store.sessions.isEmpty && !layout.footer.isEmpty {
                VStack(spacing: SidebarDialTuning.rowGap()) {
                    ForEach(layout.footer, id: \.self) { slot in
                        slotContent(slot, displaySections)
                    }
                }
                .modifier(SidebarColumnPadding(horizontalOnly: true))
                .modifier(MorphHistoryFooterGap())
                .modifier(MorphTrayReserve())
            }
        }
        .background(.clear)
        .environment(\.selectedRowMixDriver, mix)
        .onChange(of: mixSnapshot) { snapshot in
            mix.update(snapshot, cause: coordinator.selectionCause, reduceMotion: reduceMotion)
        }
        .onChange(of: dragState.isDragging || projectDragState.isDragging) { isDragging in
            if isDragging {
                installDragEndMonitors()
            } else {
                removeDragEndMonitors()
                stopAutoScroll()
            }
        }
        .onDisappear {
            removeDragEndMonitors()
            stopAutoScroll()
        }
        .onAppear {
            let icons = ProjectIconStore.shared
            projectIcons = Dictionary(uniqueKeysWithValues: store.projects.compactMap { project in
                icons.image(for: project.id).map { (project.id, $0) }
            })
        }
        .onReceive(coordinator.claudeStateStore.promptsDidChange) { promptRevision &+= 1 }
        .onReceive(ProjectIconStore.shared.changes) { projectId in
            projectIcons[projectId] = ProjectIconStore.shared.image(for: projectId)
        }
        // A rename in progress doesn't survive the trip to the rail, where
        // its field has no room.
        .onReceive(NotificationCenter.default.publisher(for: .workspaceSidebarWillMorph)) { note in
            guard note.object as? NSWindow === coordinator.containerView?.window, editingSessionId != nil else { return }
            cancelRename()
        }
        // The idle fold's hold ends with the pointer's exit, and no exit
        // arrives when the sidebar hides or goes to the rail under a still
        // pointer, or when the user leaves the window with the pointer
        // resting over the list (`SidebarIdleFold.held`).
        .onChange(of: sidebarMode) { _ in
            idleFoldHeld = SidebarIdleFold.held(after: .sidebarModeChanged, live: [])
        }
        .onReceive(NotificationCenter.default.publisher(for: .workspaceSidebarWillMorph)) { note in
            guard note.object as? NSWindow === coordinator.containerView?.window else { return }
            idleFoldHeld = SidebarIdleFold.held(after: .sidebarModeChanged, live: [])
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            guard note.object as? NSWindow === coordinator.containerView?.window else { return }
            idleFoldHeld = SidebarIdleFold.held(after: .windowResignedKey, live: [])
        }
    }

    // MARK: - Sections Content

    /// The Sessions tab's actual section list — rows, hairlines, the History
    /// row, the live-reflow gap, and every drop zone. Factored out of
    /// `sessionsScrollView` so `body` can also render it unwrapped by
    /// `ScrollView` under `skipScrollViewForTesting` (`#if DEBUG` only) — see
    /// that flag's doc comment. Nothing here is test-only: production's
    /// `ScrollView` wraps this exact same content.
    @ViewBuilder
    private func sectionsContent(_ sections: SidebarSessionSections, slots: [SidebarSessionSections.Slot]) -> some View {
        // Deliberately a plain VStack, NOT `LazyVStack`. A lazy
        // container realizes each row once and retains it — when
        // a session's fields (e.g. name) change but its `\.id`
        // identity doesn't, `ForEach`'s content closure is never
        // re-invoked for that row, so it renders the value it was
        // first constructed with forever (proven by
        // instrumentation: `sessionRow(for:)` fired only at
        // creation, never on rename). Switching this back to
        // `LazyVStack` reintroduces the frozen-name bug — rows
        // will stop picking up renames, activity changes, and
        // timestamp updates.
        VStack(spacing: SidebarDialTuning.rowGap()) {
            ForEach(slots, id: \.self) { slot in
                slotContent(slot, sections)
            }
        }
        // The idle fold's stack and headers measure in one space, so a
        // header's tile knows where its stack tile is (`SidebarFoldMotion`).
        .coordinateSpace(name: SidebarFoldMotion.space)
        .onPreferenceChange(IdleFoldStackCentersKey.self) { idleFoldStackCenters = $0 }
        // Option D: the selected session's project group on one card,
        // narrowing into the rail's column; a project switch cross-fades it
        // from the old group to the new one (`SelectedRowMix`).
        .backgroundPreferenceValue(RailGroupColumnKey.self) { groups in
            ProjectGroupCard(groups: groups, selected: selectedGroupId(sections.active))
        }
    }

    /// One slot of the section layout (`SidebarSessionSections.Slot`).
    @ViewBuilder
    private func slotContent(_ slot: SidebarSessionSections.Slot, _ sections: SidebarSessionSections) -> some View {
        switch slot {
        case .pinnedRows:
            sectionRows(sections.pinned, section: .pinned, gapHeight: draggedRowHeight)
        case .pinnedEnd:
            endDropZone(section: .pinned, sectionList: sections.pinned)
        case .activeRows:
            // Keyed on the stable `\.id` (default Identifiable) —
            // NOT `\.self`. `\.self` was tried and reverted: it makes
            // row identity churn on every `lastActiveAt` write (see
            // `AgentSession.lastActiveAt`, rewritten every few seconds
            // for running sessions), which tears down and rebuilds the
            // row — resetting `RecentsRowView`'s hover state and
            // killing the inline-rename `TextField`/`FocusState`
            // mid-edit. Freshness on that stable identity comes from
            // this container being a non-lazy `VStack` (see the
            // comment above it) — `.equatable()` on `RecentsRowView`
            // in `sessionRow(for:)` is a body-re-execution perf gate
            // layered on top, not what makes rows fresh.
            // The expand cascade runs on from Pinned's rows
            // (`SidebarLabelCascade`).
            if SidebarProjectsLayout.effective(tab: sidebarTab) == .oneView {
                groupedActiveRows(sections.active, cascadeStart: sections.pinned.count, threads: threadContext(sections))
            } else {
                sectionRows(
                    sections.active, section: .active, cascadeStart: sections.pinned.count,
                    gapHeight: draggedRowHeight
                )
            }
        case .activeEnd:
            endDropZone(section: .active, sectionList: sections.active)
        case .history:
            // Inactive and archived sessions never render as rows — one
            // History row stands in for them (mock I3) and opens the
            // history browser in the canvas.
            HistoryRowView(
                subtitle: HistorySummary.subtitle(count: sections.historyCount, lastActiveAt: sections.historyLastActiveAt),
                isActive: coordinator.isHistoryPresented,
                staggerIndex: historyCascadeIndex(sections),
                dialEpoch: SidebarDialTuning.epoch(),
                onTap: { coordinator.presentHistory() }
            )
        }
    }

    /// The History row's place in the expand cascade: after every pinned
    /// row and every Active header and row above it.
    private func historyCascadeIndex(_ sections: SidebarSessionSections) -> Int {
        guard SidebarProjectsLayout.effective(tab: sidebarTab) == .oneView else {
            return sections.pinned.count + sections.active.count
        }
        let arrangement = idleArrangement(sections.active)
        let items = SidebarProjectGroupItem.items(
            arrangement.groups, collapsed: ProjectAccordionState.decode(collapsedProjectsRaw), idleFold: arrangement.row,
            threads: threadContext(sections)
        )
        return SidebarProjectGroupItem.cascade(items, start: sections.pinned.count).end
    }

    /// Production's real `ScrollView` — `sectionsContent` plus reflow
    /// animation, accessibility label, and the auto-scroll edge zones (item
    /// 4), which need `scrollProxy` and so make no sense outside a
    /// `ScrollViewReader`.
    private func sessionsScrollView(_ sections: SidebarSessionSections, slots: [SidebarSessionSections.Slot], orderedRowIds: [String], underTray: Bool) -> some View {
        ScrollViewReader { scrollProxy in
            ScrollView {
                sectionsContent(sections, slots: slots)
                    .coordinateSpace(name: SidebarSelectionFollow.contentSpace)
                    .modifier(SidebarColumnPadding())
                    .animation(reflowAnimation, value: dragState)
                    .animation(reflowAnimation, value: projectDragState)
                    // Pin/Unpin moves a project group (`ProjectListOrder`).
                    .animation(reflowAnimation, value: Set(store.projects.filter(\.isPinned).map(\.id)))
                    // So does a project going idle or active (`SidebarIdleFold`).
                    .animation(reflowAnimation, value: idleArrangement(sections.active).listed.map(\.id))
                    // Room for the group card above a first-row header,
                    // inside the clip; the scroll view reaches up the same
                    // amount, so rows keep their y.
                    .padding(.top, scrollBleed)
                    // The card also reaches past the column's trailing edge
                    // into the gutter before the canvas card.
                    .padding(.trailing, trailingBleed)
            }
            // Where the selected row is on screen, and how much of the
            // list shows above the tray: a background is laid out inside
            // the safe area (`SidebarSelectionFollow.KeepClear`).
            .coordinateSpace(name: SidebarSelectionFollow.viewportSpace)
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(key: SidebarSelectionFollow.ViewportHeightKey.self, value: proxy.size.height)
                }
            }
            .padding(.top, -scrollBleed)
            .padding(.trailing, -trailingBleed)
            // No project changes sides of the idle fold while the pointer
            // is in the list, so no row moves under it.
            .onHover { inside in
                idleFoldHeld = SidebarIdleFold.held(
                    after: inside ? .pointerEntered : .pointerLeft, live: liveUnfoldedProjects(sections.active)
                )
            }
            // Rows scroll under the floating tray; the inset is where the
            // last one rests, clear of it.
            .modifier(MorphTrayReserve(scrolls: true, isActive: underTray))
            .accessibilityLabel("Sessions")
            .redlineFrame(RedlineID.listViewport)
            .modifier(SidebarSelectionFollower(
                selectedSessionId: coordinator.sidebarSelectedSessionId,
                pinned: sections.pinned,
                active: sections.active,
                layout: SidebarProjectsLayout.effective(tab: sidebarTab),
                window: { [coordinator] in coordinator.containerView?.window },
                scrollProxy: scrollProxy
            ))
            .overlay(alignment: .top) { autoScrollEdgeZone(direction: -1, orderedRowIds: orderedRowIds, scrollProxy: scrollProxy) }
            // Lifted above the tray, which would otherwise cover it.
            .overlay(alignment: .bottom) {
                autoScrollEdgeZone(direction: 1, orderedRowIds: orderedRowIds, scrollProxy: scrollProxy)
                    .modifier(MorphTrayReserve(isActive: underTray))
            }
        }
    }

    /// How far the scroll region reaches above the first row, so the group
    /// card's inset above a first header isn't clipped: the card inset, but
    /// never into the traffic lights' row (centred at half the titlebar
    /// inset, 16pt tall). On the rail the column's smaller inset fits in it.
    private var scrollBleed: CGFloat {
        let titlebarInset = store.toolbarRowTopAnchorConstant * 2
        return min(SidebarDialTuning.groupCardInset(), max(0, titlebarInset / 2 - 8))
    }

    /// The group card's overhang past the column's trailing edge
    /// (`ProjectGroupCard.trailingBleed`), so it isn't clipped there.
    private var trailingBleed: CGFloat { ProjectGroupCard.trailingBleed() }

    // MARK: - Section Rows (drag-reflow aware)

    /// One droppable section's rows, with the live-reflow gap spliced in at
    /// `dragState.gap`'s index when it targets this section. The dragged
    /// session's own row is omitted entirely — its original slot collapses
    /// so there is never a double gap (item 1).
    @ViewBuilder
    private func sectionRows(
        _ list: [AgentSession], section: SessionSection, cascadeStart: Int = 0,
        gapHeight: CGFloat = SessionDragReflow.rowHeight
    ) -> some View {
        ForEach(rowSlots(for: list, section: section)) { slot in
            switch slot.kind {
            case .session(let session):
                sessionRow(
                    for: session, section: section, sectionList: list,
                    staggerIndex: cascadeStart + (list.firstIndex(where: { $0.id == session.id }) ?? 0)
                )
            case .gap:
                SessionDragGapView(height: gapHeight)
            }
        }
    }

    /// One view (`SidebarProjectsLayout.oneView`, mock B5): Active's rows
    /// under one accordion header per project. Drag and drop still act on
    /// the whole Active list (`sectionList`), so a reorder lands at the
    /// same place in every layout; the live gap shows before the row it
    /// targets, or after the last row for a drop at the end.
    ///
    /// A header is also its project's drag handle: the whole group (header
    /// and rows) leaves the list while in flight, and a group-sized gap
    /// opens where it would land (`ProjectDragReflow`). Every header and row
    /// is a project drop target; which drag is live decides what a drop does.
    @ViewBuilder
    private func groupedActiveRows(_ active: [AgentSession], cascadeStart: Int, threads: ThreadOutline.Context) -> some View {
        // Idle projects sit behind the fold's row (`SidebarIdleFold`).
        let arrangement = idleArrangement(active)
        let allGroups = arrangement.groups
        let groups = allGroups
            .filter { $0.projectId == nil || $0.projectId != projectDragState.draggingProjectId }
        // The pinned break comes from the whole list, so a pinned drag
        // never moves it (`pinnedBreakGroupId`).
        let pinnedBreakId = SidebarProjectGroupItem.pinnedBreakGroupId(allGroups)
        let items = SidebarProjectGroupItem.items(
            groups, collapsed: ProjectAccordionState.decode(collapsedProjectsRaw),
            pinnedBreakBefore: pinnedBreakId, idleFold: arrangement.row, threads: threads
        )
        // One cascade through every header and row, in reading order.
        let cascade = SidebarProjectGroupItem.cascade(items, start: cascadeStart)
        let gapBeforeId = groupedGapTarget(active)
        let projectGapBefore = projectGapTarget(groups)
        // A row is one line unless its thread needs you, and a row that
        // needs you draws an action line (card 01), so drag reflow measures
        // each at its drawn height.
        let dropSlots = ProjectDragReflow.slots(
            groups: groups, items: items,
            rowHeight: { drawnRowHeight($0) },
            headerHeight: { ProjectAccordionHeader.height(.sidebar, needYouCount: headerNeedYouCount($0)) }
        )
        let gapHeight = draggedRowHeight
        // Option D: each header leads with its project's monogram tile (the
        // rail's), and the group holding the selected session sits on one
        // card (`ProjectGroupCard`), its rows marked by chips.
        // Read from every project, folded or not, so a project's letters
        // don't change as others fold.
        let everyGroup = arrangement.listed + arrangement.idle
        let monograms = Dictionary(
            zip(everyGroup.map(\.id), ProjectMonogram.monograms(for: everyGroup.map(\.name))),
            uniquingKeysWith: { first, _ in first }
        )
        let selectedGroupId = RailProjectColumn.selectedGroupId(groups, selectedSessionId: coordinator.sidebarSelectedSessionId)
        // Every group whose card is lit or fading carries its card's anchors.
        let cardGroups = mix.cardGroups(selected: selectedGroupId)
        // A drop at the end of Pinned opens its gap above the pinned break,
        // where it lands, not below it among the alphabetical projects.
        // Every other gap opens directly above its header.
        let gapAbovePinnedBreak = pinnedBreakId != nil && projectGapBefore == .some(pinnedBreakId)
        // A drop at the end of Pinned with only the fold's row below it
        // (no other project is listed) opens its gap above the row's break.
        // Each idle header's place in the fold, for its part in an open or
        // close (`IdleFoldHeaderMotionScope`).
        let idleIndex = Dictionary(
            arrangement.idle.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first }
        )
        // The fold's stack (`IdleProjectsFoldRow.stacked`), and each stacked
        // project's place in it: its header's tile flies from there.
        let idleStack = IdleProjectsFoldRow.stacked(arrangement.idle.map { group in
            IdleProjectsFoldRow.StackTile(
                id: group.id, monogram: monograms[group.id] ?? "?",
                icon: group.projectId.flatMap { projectIcons[$0] }
            )
        })
        let idleStackSlot = Dictionary(
            idleStack.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first }
        )
        let gapAboveIdleFold = arrangement.row.map { row in
            projectGapBefore == .some(nil) || (row.beforeGroupId != nil && projectGapBefore == .some(row.beforeGroupId))
        } ?? false
        ForEach(items) { item in
            switch item {
            case .spacer(let groupId, let height):
                if gapAbovePinnedBreak, groupId == pinnedBreakId, !gapAboveIdleFold {
                    ProjectDragGapView()
                }
                if gapAboveIdleFold, groupId == SidebarIdleFold.rowId {
                    ProjectDragGapView()
                }
                Color.clear
                    .frame(height: height)
                    .accessibilityHidden(true)
            case .idleFold(let row):
                // The row leads the list (no spacer above it) only while
                // the one pinned project is in flight.
                if gapAboveIdleFold, items.first?.id == SidebarIdleFold.rowId {
                    ProjectDragGapView()
                }
                IdleProjectsFoldRow(
                    count: row.count,
                    tiles: idleStack,
                    // Read from the threads as they are now, not as the
                    // hold left the fold.
                    needYouCount: SidebarIdleFold.needYouCount(arrangement.idle) {
                        SessionNeedsYou.isGenuine(
                            indicator: indicator(for: $0.id),
                            state: coordinator.claudeStateStore.state(for: $0.id)
                        )
                    },
                    isExpanded: idleProjectsExpanded,
                    staggerIndex: cascade.headers[SidebarIdleFold.rowId] ?? cascadeStart,
                    motion: idleFoldRun
                ) { onSidebar in
                    toggleIdleFold(count: row.count, onSidebar: onSidebar)
                }
            case .header(let group, let isCollapsed):
                if projectGapBefore == .some(group.id), !(gapAbovePinnedBreak && group.id == pinnedBreakId), !gapAboveIdleFold {
                    ProjectDragGapView()
                }
                projectHeader(
                    group, isCollapsed: isCollapsed, dropSlot: dropSlots[item.id],
                    monogram: monograms[group.id] ?? "?", isSelectedProject: group.id == selectedGroupId,
                    staggerIndex: cascade.headers[group.id] ?? cascadeStart
                )
                .environment(\.selectedRowMixGroup, group.id)
                .railGroupColumn(group.id, isLit: cardGroups.contains(group.id))
                .modifier(IdleFoldHeaderMotionScope(
                    run: idleFoldRun.flatMap { run in idleIndex[group.id] == nil ? nil : run },
                    index: idleIndex[group.id] ?? 0, count: arrangement.idle.count,
                    stackSlot: idleStackSlot[group.id], stackCenters: idleFoldStackCenters
                ))
            case .row(let session, let group, let thread):
                if session.id != dragState.draggingSessionId {
                    if gapBeforeId == .some(session.id) {
                        SessionDragGapView(height: gapHeight)
                    }
                    let kind = shownKind(session)
                    // A folded dispatcher reads "N threads · N needs you".
                    let threadSummary = thread.collapsedSubtitle
                    let rowBand = SidebarListRowHeight.band(
                        hasSubtitle: showsSecondLine(session, prompt: rowPrompt(session.id), thread: thread)
                    )
                    sessionRow(
                        for: session, section: .active, sectionList: active,
                        // The glyph says what the session is doing; the
                        // words show only when it needs the user.
                        subtitle: threadSummary ?? kind.groupedRowSubtitle,
                        showsSubtitle: threadSummary != nil || SessionRowSecondLine.isShown(kind, text: rowText),
                        projectDrop: dropSlots[item.id].map(projectDropTarget),
                        staggerIndex: cascade.rows[session.id] ?? cascadeStart,
                        thread: thread
                    )
                    .railGroupColumn(group.id, isLit: cardGroups.contains(group.id), rowBand: rowBand)
                }
            case .threadMore(let dispatcherId, let count, let group):
                ThreadMoreLine(
                    count: count,
                    isExpanded: expandedDispatchers.contains(dispatcherId),
                    staggerIndex: cascade.rows[dispatcherId] ?? cascadeStart,
                    onToggle: { ThreadOutline.toggleCap(dispatcherId, expanded: $expandedDispatchers) }
                )
                    .railGroupColumn(group.id, isLit: cardGroups.contains(group.id))
            }
        }
        if gapBeforeId == .some(nil) {
            SessionDragGapView(height: gapHeight)
        }
        if projectGapBefore == .some(nil), !gapAboveIdleFold {
            ProjectDragGapView()
        }
    }

    /// The projects that belong outside the idle fold right now
    /// (`SidebarIdleFold.unfolded`): the ones with any thread, under their
    /// header or in Pinned, and the selected thread's.
    private func liveUnfoldedProjects(_ active: [AgentSession]) -> Set<UUID> {
        _ = promptRevision
        let groups = SidebarProjectGroup.make(active: active, projects: store.projects)
        let pinned = store.sessions.filter { $0.isPinnedForDisplay(pinningAvailable: pinningAvailable) }
        let activeIds = SidebarIdleFold.activeProjectIds(groups, pinned: pinned, kind: shownKind)
        return SidebarIdleFold.unfolded(active: activeIds, selectedProjectId: selectedProjectId(active))
    }

    /// The Text setting, as the list reads it (`SidebarRowText.current`, so
    /// a capture's override applies); `rowTextRaw` makes the body depend
    /// on the stored value.
    private var rowText: SidebarRowText {
        _ = rowTextRaw
        return .current()
    }

    /// The status a thread's row stands for (`SessionNeedsYou.shownKind`).
    private func shownKind(_ session: AgentSession) -> SessionStatusGlyphKind {
        SessionNeedsYou.shownKind(
            indicator: indicator(for: session.id),
            state: coordinator.claudeStateStore.state(for: session.id)
        )
    }

    /// Whether `session`'s row draws a second line. A row under a project
    /// header (one view's Active) draws one only when its thread needs the
    /// user; every other row always does (the project's name).
    /// A folded dispatcher always does: "N threads · N needs you".
    private func showsSecondLine(_ session: AgentSession, prompt: SessionRowPrompt?, thread: ThreadOutline.Role = .flat) -> Bool {
        let isGroupedRow = SidebarProjectsLayout.effective(tab: sidebarTab) == .oneView
            && !session.isPinnedForDisplay(pinningAvailable: pinningAvailable)
        return !isGroupedRow || prompt != nil || coordinator.codexHookUnconfirmed(for: session)
            || thread.collapsedSubtitle != nil
            || SessionRowSecondLine.isShown(shownKind(session), text: rowText)
    }

    /// What the one-view outline needs (`ThreadOutline.Context`): the
    /// folded dispatchers, the inactive sessions that show only as threads,
    /// and which threads need the user.
    private func threadContext(_ sections: SidebarSessionSections) -> ThreadOutline.Context {
        ThreadOutline.Context(
            collapsed: ProjectAccordionState.decode(collapsedDispatchersRaw),
            extras: sections.inactive,
            needsYou: { [self] in
                SessionNeedsYou.isGenuine(indicator: indicator(for: $0.id), state: coordinator.claudeStateStore.state(for: $0.id))
            },
            expanded: expandedDispatchers,
            selectedId: coordinator.activeSessionId
        )
    }

    /// `sections` as drawn: (DEBUG) with the "Demo threads" dispatcher
    /// added while it is on. Drawn only: the store never sees the demo
    /// (`DispatcherDemo`).
    private func withDispatcherDemo(_ sections: SidebarSessionSections) -> SidebarSessionSections {
        #if DEBUG
        if dispatcherDemoOn {
            return DispatcherDemo.apply(
                to: sections, projects: store.projects,
                collapsedProjects: ProjectAccordionState.decode(collapsedProjectsRaw)
            )
        }
        #endif
        return sections
    }

    /// A row's indicator: the store's, or (DEBUG) the demo's for a demo
    /// thread, which the store never holds.
    private func indicator(for id: UUID) -> SessionIndicatorState {
        #if DEBUG
        if dispatcherDemoOn, let demo = DispatcherDemo.indicator(for: id) { return demo }
        #endif
        return store.globalIndicatorStates[id] ?? .inactive
    }

    /// A row's drawn height on the sidebar (`SidebarListRowHeight`).
    private func drawnRowHeight(_ id: UUID) -> CGFloat {
        let prompt = rowPrompt(id)
        let isFoldedDispatcher = ProjectAccordionState.decode(collapsedDispatchersRaw).contains(id)
        let hasSubtitle = isFoldedDispatcher
            || store.sessions.first { $0.id == id }.map { showsSecondLine($0, prompt: prompt) } ?? true
        return SidebarListRowHeight.row(hasSubtitle: hasSubtitle, hasActions: prompt != nil)
    }

    /// The selected thread's project, when the thread has a row in Active.
    private func selectedProjectId(_ active: [AgentSession]) -> UUID? {
        guard let selected = coordinator.sidebarSelectedSessionId else { return nil }
        return active.first { $0.id == selected }?.projectId
    }

    /// One view's groups either side of the idle fold, held as they were
    /// while the pointer is in the list. The idle headers stay drawn
    /// through a close, until it lands.
    private func idleArrangement(_ active: [AgentSession]) -> SidebarIdleFold.Arrangement {
        SidebarIdleFold.arrange(
            SidebarProjectGroup.make(active: active, projects: store.projects),
            unfolded: SidebarIdleFold.shown(
                live: liveUnfoldedProjects(active), held: idleFoldHeld,
                selectedProjectId: selectedProjectId(active), isExpanded: idleProjectsExpanded
            ),
            isExpanded: idleProjectsExpanded || idleFoldRun != nil
        )
    }

    /// A click on the idle fold's row (`SidebarFoldMotion`): on the
    /// sidebar, the tiles travel between the stack and the headers on the
    /// variant the "Fold motion" dials pick; on the rail or under Reduce
    /// Motion, the fold's spring as before (`SidebarIdleFold.rowClicked`).
    /// The state persists at once; a close keeps the headers until it
    /// lands. A click mid-run starts the other way from the top.
    private func toggleIdleFold(count: Int, onSidebar: Bool) {
        guard onSidebar, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            idleFoldRun = nil
            SidebarIdleFold.rowClicked(expanded: $idleProjectsExpanded)
            return
        }
        let opening = !idleProjectsExpanded
        let run = SidebarFoldMotion.Run(opening: opening, start: Date(), settings: SidebarFoldMotion.settings())
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) {
            idleProjectsExpanded = opening
            idleFoldRun = run
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + run.wallDuration(count: count)) {
            guard idleFoldRun?.id == run.id else { return }
            withTransaction(instant) { idleFoldRun = nil }
        }
    }

    /// The inline prompt of a row that genuinely needs you
    /// (`SessionRowPrompt`), in every layout and section: the only rows
    /// that draw an action line.
    private func rowPrompt(_ id: UUID) -> SessionRowPrompt? {
        _ = promptRevision
        return SessionRowPrompt.make(
            indicator: indicator(for: id),
            state: coordinator.claudeStateStore.state(for: id),
            canAnswerInline: coordinator.canAnswerInline(session: id)
        )
    }

    /// The live session gap's height: the dragged row's own drawn height,
    /// whose slot collapses while it is in flight, so the list's total
    /// height never changes mid-drag.
    private var draggedRowHeight: CGFloat {
        guard let id = dragState.draggingSessionId else { return SessionDragReflow.rowHeight }
        return drawnRowHeight(id)
    }

    /// The selected session's project group, or none (nothing selected,
    /// pinned, History, or a layout without groups).
    private func selectedGroupId(_ active: [AgentSession]) -> SidebarProjectGroup.ID? {
        guard SidebarProjectsLayout.effective(tab: sidebarTab) == .oneView else { return nil }
        return RailProjectColumn.selectedGroupId(
            SidebarProjectGroup.make(active: active, projects: store.projects),
            selectedSessionId: coordinator.sidebarSelectedSessionId
        )
    }

    /// The id the selected-row mix follows: History, else the selected row
    /// (a paired browser's is its terminal's).
    static func mixSelectedId(_ coordinator: SessionCoordinator) -> UUID? {
        coordinator.isHistoryPresented ? SelectedRowMix.historyRowID : coordinator.sidebarSelectedSessionId
    }

    private func mixSnapshot(_ sections: SidebarSessionSections) -> SelectedRowMixDriver.Snapshot {
        SelectedRowMixDriver.Snapshot(
            selected: Self.mixSelectedId(coordinator),
            group: selectedGroupId(sections.active) ?? SelectedRowMix.noGroup,
            rows: Set(sections.pinned.map(\.id) + sections.active.map(\.id)),
            collapsed: Set(ProjectAccordionState.decode(collapsedProjectsRaw).map(\.uuidString))
                .union(hiddenIdleGroupIds(sections.active))
        )
    }

    /// The groups behind a closed idle fold: to the selected-row mix they
    /// are folded, their rows off screen.
    private func hiddenIdleGroupIds(_ active: [AgentSession]) -> Set<String> {
        guard SidebarProjectsLayout.effective(tab: sidebarTab) == .oneView, !idleProjectsExpanded else { return [] }
        return Set(idleArrangement(active).idle.map(\.id))
    }

    /// How many of `group`'s threads genuinely need the user: its header's
    /// "N need you" line (`SessionNeedsYou`).
    private func headerNeedYouCount(_ group: SidebarProjectGroup) -> Int {
        group.sessions.filter {
            SessionNeedsYou.isGenuine(
                indicator: indicator(for: $0.id),
                state: coordinator.claudeStateStore.state(for: $0.id)
            )
        }.count
    }

    /// One project's accordion header. A real project's header is a
    /// project drop target; a pinned one is also a drag source, with Move
    /// Up/Down for VoiceOver (`SidebarProjectGroup.isReorderable`: the
    /// alphabetical block has no manual order to change). The "Unknown"
    /// group (no project) is neither.
    @ViewBuilder
    private func projectHeader(
        _ group: SidebarProjectGroup, isCollapsed: Bool, dropSlot: ProjectDropSlot?,
        monogram: String, isSelectedProject: Bool, staggerIndex: Int
    ) -> some View {
        let captureHover = Self.captureHeaderHover(group.name)
        let header = withProjectContextMenu(projectId: group.projectId) { ProjectAccordionHeader(
            name: group.name, monogram: monogram, count: group.sessions.count,
            needYouCount: headerNeedYouCount(group),
            isCollapsed: isCollapsed, isEmpty: group.isEmpty, isSelectedProject: isSelectedProject,
            icon: group.projectId.flatMap { projectIcons[$0] },
            redlineID: RedlineID.header(group.id), staggerIndex: staggerIndex,
            forceHover: captureHover.header, forceChipPointed: captureHover.chip,
            onNewThread: newThreadAction(group.projectId)
        ) {
            ProjectAccordionState.headerClicked(group, collapsedRaw: $collapsedProjectsRaw) { projectId in
                ProjectSelection.select(projectId, store: store, coordinator: coordinator, window: coordinator.containerView?.window)
            }
        } }
        if let projectId = group.projectId, let dropSlot, group.isReorderable {
            let movable = header
                .accessibilityAction(named: Text("Move Up")) { moveProject(projectId, by: -1) }
                .accessibilityAction(named: Text("Move Down")) { moveProject(projectId, by: 1) }
            if dragInteractionsEnabledForRendering {
                movable
                    .onDrag {
                        // Set synchronously at drag start, like a session
                        // row's `.onDrag`, so every delegate can tell a
                        // project drag from a session drag on its first
                        // callback.
                        projectDragState.draggingProjectId = projectId
                        return NSItemProvider(object: projectId.uuidString as NSString)
                    } preview: {
                        Text(group.name.uppercased())
                            .typeRamp(.caption, .medium)
                            .padding(.horizontal, Space.s8)
                            .padding(.vertical, Space.s4)
                            .background(.ultraThinMaterial)
                            .clipShape(RoundedRectangle(cornerRadius: Radius.r6))
                    }
                    .onDrop(of: [.text], delegate: ProjectSlotDropDelegate(target: projectDropTarget(dropSlot), session: nil))
            } else {
                movable
            }
        } else if group.projectId != nil, let dropSlot, dragInteractionsEnabledForRendering {
            // Still a drop target, so a pinned drag over the alphabetical
            // block keeps its gap at the pinned block's end.
            header.onDrop(of: [.text], delegate: ProjectSlotDropDelegate(target: projectDropTarget(dropSlot), session: nil))
        } else {
            header
        }
    }

    /// The header "+" for a real project: the Projects tab row's "+"
    /// (`ProjectRowNewSession.perform`). The "Unknown" group has no project
    /// to create in, so no "+".
    private func newThreadAction(_ projectId: UUID?) -> (() -> Void)? {
        guard let project = store.projects.first(where: { $0.id == projectId }) else { return nil }
        return { [store, coordinator] in
            ProjectRowNewSession.perform(for: project, store: store, coordinator: coordinator)
        }
    }

    /// DEBUG capture hook: the idle fold starts held, as if the pointer had
    /// entered the list while only the named projects were outside it
    /// (`CaptureFixture.idleFoldHeldProjects`). Nil in a normal launch.
    /// DEBUG capture hook: the fold held still part way through an open or
    /// close (`CaptureFixture.idleFoldFrame`).
    private static var captureIdleFoldRun: SidebarFoldMotion.Run? {
        #if DEBUG
        return CaptureFixture.idleFoldFrame
        #else
        return nil
        #endif
    }

    /// DEBUG capture hook: dispatchers that launch showing all their threads.
    private static var captureExpandedDispatchers: Set<UUID> {
        #if DEBUG
        return CaptureFixture.expandedDispatchers
        #else
        return []
        #endif
    }

    private static var captureIdleFoldHeld: Set<UUID>? {
        #if DEBUG
        return CaptureFixture.idleFoldHeldProjects
        #else
        return nil
        #endif
    }

    /// DEBUG capture hook: draws a header's hover state without a pointer,
    /// and for `<project>!` its chip as it is under the pointer
    /// (`CaptureFixture.headerHoverProjects`).
    private static func captureHeaderHover(_ projectName: String) -> (header: Bool, chip: Bool) {
        #if DEBUG
        let names = CaptureFixture.headerHoverProjects
        let chip = names.contains(projectName + "!")
        return (chip || names.contains(projectName), chip)
        #else
        return (false, false)
        #endif
    }

    /// Gives a real project's header the shared project menu and Settings
    /// popover (`projectContextMenu`); the "Unknown" group has no project.
    @ViewBuilder
    private func withProjectContextMenu<Header: View>(projectId: UUID?, @ViewBuilder _ header: () -> Header) -> some View {
        if let projectId, let project = store.projects.first(where: { $0.id == projectId }) {
            header().projectContextMenu(project)
        } else {
            header()
        }
    }

    private func projectDropTarget(_ slot: ProjectDropSlot) -> ProjectDropTarget {
        let order = ProjectListOrder.pinnedFirst(store.projects)
        let allowedGaps = projectDragState.draggingProjectId.map { ProjectDragReflow.allowedGaps(order: order, dragged: $0) }
        return ProjectDropTarget(slot: slot, state: $projectDragState, allowedGaps: allowedGaps) { [self] draggedId, gapIndex in
            let beforeId = ProjectDragReflow.beforeId(gapIndex: gapIndex, order: order.map(\.id), dragged: draggedId)
            store.moveProject(id: draggedId, before: beforeId)
            return true
        }
    }

    /// Where the project gap sits: before the group returned, or at the end
    /// for `.some(nil)`. Nil when no project drag has a gap. `groups` is
    /// the rendered list, dragged group already removed — the same indices
    /// `ProjectDragReflow` counts in.
    private func projectGapTarget(_ groups: [SidebarProjectGroup]) -> String?? {
        guard projectDragState.isDragging, let gap = projectDragState.gapIndex else { return nil }
        return .some(groups.indices.contains(gap) ? groups[gap].id : nil)
    }

    /// VoiceOver/keyboard counterpart to dragging a project: swap with the
    /// neighbour above (-1) or below (+1); a no-op past either end.
    private func moveProject(_ id: UUID, by direction: Int) {
        let order = ProjectListOrder.pinnedFirst(store.projects).map(\.id)
        guard let index = order.firstIndex(of: id), order.indices.contains(index + direction) else { return }
        let beforeId = direction < 0 ? order[index - 1] : (order.indices.contains(index + 2) ? order[index + 2] : nil)
        store.moveProject(id: id, before: beforeId)
    }

    /// Where the live drag gap sits among Active's rows: before the session
    /// returned, or at the end for `.some(nil)`. Nil when no gap targets
    /// Active. Same index rule as `rowSlots`.
    private func groupedGapTarget(_ active: [AgentSession]) -> UUID?? {
        guard let gap = dragState.gap, gap.section == .active else { return nil }
        let working = active.filter { $0.id != dragState.draggingSessionId }
        let index = min(gap.index ?? working.count, working.count)
        return .some(index < working.count ? working[index].id : nil)
    }

    private struct SessionRowSlot: Identifiable {
        enum Kind {
            case session(AgentSession)
            case gap
        }
        let id: String
        let kind: Kind
    }

    private func rowSlots(for list: [AgentSession], section: SessionSection) -> [SessionRowSlot] {
        var working = list
        if let draggingId = dragState.draggingSessionId {
            working.removeAll { $0.id == draggingId }
        }
        var slots = working.map { SessionRowSlot(id: $0.id.uuidString, kind: .session($0)) }
        if let gap = dragState.gap, gap.section == section {
            let insertAt = min(gap.index ?? slots.count, slots.count)
            slots.insert(SessionRowSlot(id: "gap-\(section.rawValue)", kind: .gap), at: insertAt)
        }
        return slots
    }

    // MARK: - Drop Zones

    /// The end-of-section drop target (item 2) — lets a drag land after the
    /// last row without having to hit the bottom half of that row exactly.
    /// Renders with zero height when no drag is in progress.
    @ViewBuilder
    private func endDropZone(section: SessionSection, sectionList: [AgentSession]) -> some View {
        let base = Color.clear
            .frame(height: dragState.isDragging ? 8 : 0)
            .contentShape(Rectangle())
        if dragInteractionsEnabledForRendering {
            base.onDrop(of: [.text], delegate: SessionEndZoneDropDelegate(
                section: section,
                dragState: $dragState,
                resolveGap: { draggedSection, draggedIsOpen in
                    SessionDragReflow.endInsertionPoint(draggedSection: draggedSection, draggedIsOpen: draggedIsOpen, targetSection: section)
                },
                draggedContext: { [self] id in draggedContext(for: id) },
                performDrop: { [self] draggedId, gap in performGapDrop(draggedId: draggedId, gap: gap, targetList: sectionList) }
            ))
        } else {
            base
        }
    }

    /// This session's current section + open state, resolved from the store
    /// — the shared context every drop delegate needs to call
    /// `SessionDragReflow`/`SessionSectionDrop.resolve`.
    private func draggedContext(for id: UUID) -> (section: SessionSection, isOpen: Bool)? {
        guard let session = store.sessions.first(where: { $0.id == id }) else { return nil }
        let bucket = SessionBucket.membership(
            status: store.globalStatuses[id],
            startedThisLaunch: coordinator.sessionIdsStartedThisLaunch.contains(id)
        )
        let section = SessionSection.section(isPinned: session.isPinnedForDisplay(), bucket: bucket)
        let isOpen = store.globalStatuses[id]?.isAlive == true
        return (section, isOpen)
    }

    /// Applies a resolved gap as a real drop — the one call site shared by
    /// every row and drop-zone delegate. Re-derives the actual
    /// `SessionSectionDrop` action (never trusts the gap's section alone) so
    /// the mutation always matches decision 3 exactly.
    private func performGapDrop(draggedId: UUID, gap: SessionDragReflow.GapPosition, targetList: [AgentSession]) -> Bool {
        guard let draggedSession = store.sessions.first(where: { $0.id == draggedId }),
              let context = draggedContext(for: draggedId) else { return false }

        let action = SessionSectionDrop.resolve(
            draggedSection: context.section,
            draggedIsOpen: context.isOpen,
            targetSection: gap.section
        )
        guard action != .reject else { return false }

        let workingList = targetList.filter { $0.id != draggedId }
        let beforeId = gap.index.flatMap { idx in workingList.indices.contains(idx) ? workingList[idx].id : nil }

        applySectionDropAction(action, draggedId: draggedId, draggedSession: draggedSession, beforeId: beforeId, targetList: targetList)
        return true
    }

    /// Escape while dragging reverts to "no drag in progress" — the same
    /// path `SessionDragState.cancel()` gives drag-exit-without-a-drop.
    ///
    /// Also installs a `leftMouseUp` monitor as the revert path for a drag
    /// released over dead space (no row, zone, or header claims the drop) —
    /// `DropDelegate` has no "the drag ended and nobody claimed it" callback
    /// of its own. `performDrop` already calls `dragState.cancel()`
    /// synchronously for every claimed drop, so this only fires when nothing
    /// did. NOT runtime-verified against a live `NSDraggingSession` — the
    /// app cannot be launched from this task (see brief) — worth Sean
    /// confirming on his next real drag.
    private func installDragEndMonitors() {
        if escapeMonitor == nil {
            escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard event.keyCode == 53 /* Escape */ else { return event }
                dragState.cancel()
                projectDragState.cancel()
                return nil
            }
        }
        if mouseUpMonitor == nil {
            mouseUpMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { event in
                DispatchQueue.main.async {
                    if dragState.isDragging { dragState.cancel() }
                    if projectDragState.isDragging { projectDragState.cancel() }
                }
                return event
            }
        }
    }

    private func removeDragEndMonitors() {
        if let escapeMonitor {
            NSEvent.removeMonitor(escapeMonitor)
        }
        escapeMonitor = nil
        if let mouseUpMonitor {
            NSEvent.removeMonitor(mouseUpMonitor)
        }
        mouseUpMonitor = nil
    }

    // MARK: - Auto-Scroll (item 4)

    /// A thin invisible drop target pinned to the top or bottom edge of the
    /// Sessions scroll view. While a drag hovers it, steps the scroll
    /// position one row at a time toward that edge on a fixed cadence.
    /// `direction` is -1 (toward the top) or +1 (toward the bottom).
    ///
    /// A `DropDelegate`, not `.onDrop(of:isTargeted:)` — the `isTargeted`
    /// binding variant renders a static "operation not permitted" drag-cursor
    /// decoration baked into the view even outside an active drag session
    /// (found while capturing this feature's own render-evidence PNGs via
    /// `ImageRenderer`), which every other drop target in this file already
    /// avoids by using a delegate.
    private func autoScrollEdgeZone(direction: Int, orderedRowIds: [String], scrollProxy: ScrollViewProxy) -> some View {
        Color.clear
            .frame(height: 24)
            .contentShape(Rectangle())
            .allowsHitTesting(dragState.isDragging)
            .onDrop(of: [.text], delegate: SessionAutoScrollEdgeDropDelegate(
                onHover: { startAutoScroll(direction: direction, orderedRowIds: orderedRowIds, scrollProxy: scrollProxy) },
                onExit: { stopAutoScroll() }
            ))
    }

    private func startAutoScroll(direction: Int, orderedRowIds: [String], scrollProxy: ScrollViewProxy) {
        stopAutoScroll()
        if autoScrollAnchorId == nil {
            // The dragged session's own id is always present in
            // `orderedRowIds` (its row is only removed from render slots,
            // never from the source lists this is built from) — a reliable
            // starting point to walk from, unlike a gap id, which only
            // exists in the section's render slots, not in `orderedRowIds`.
            autoScrollAnchorId = dragState.draggingSessionId?.uuidString ?? orderedRowIds.first
        }
        autoScrollTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [self] _ in
            guard let anchor = autoScrollAnchorId,
                  let currentIndex = orderedRowIds.firstIndex(of: anchor) else { return }
            let nextIndex = currentIndex + direction
            guard orderedRowIds.indices.contains(nextIndex) else { return }
            autoScrollAnchorId = orderedRowIds[nextIndex]
            withAnimation(reduceMotion ? nil : .linear(duration: 0.12)) {
                scrollProxy.scrollTo(orderedRowIds[nextIndex], anchor: direction < 0 ? .top : .bottom)
            }
        }
    }

    private func stopAutoScroll() {
        autoScrollTimer?.invalidate()
        autoScrollTimer = nil
        autoScrollAnchorId = nil
    }

    // MARK: - Pending Launch Override (item 6)

    /// Holds a just-relaunched session (dropped onto Active) in its Active
    /// drop slot until `store.globalStatuses` reports it alive, or the 5s
    /// timeout scheduled by `beginPendingLaunch(for:)` clears it — whichever
    /// comes first. Render-time only: `SessionBucket.membership`
    /// is untouched, and
    /// once a session is genuinely alive, real membership already agrees
    /// (the override becomes a no-op — see the `active.contains` check
    /// below).
    private func applyPendingLaunchOverride(
        active: [AgentSession],
        inactive: [AgentSession],
        archive: [AgentSession]
    ) -> (active: [AgentSession], inactive: [AgentSession], archive: [AgentSession]) {
        guard !pendingLaunchGenerations.isEmpty else { return (active, inactive, archive) }
        var active = active
        var inactive = inactive
        var archive = archive
        var stillPending = pendingLaunchGenerations
        for id in pendingLaunchGenerations.keys {
            if active.contains(where: { $0.id == id }) {
                // Already alive per real membership — override is done.
                stillPending.removeValue(forKey: id)
                continue
            }
            if let idx = inactive.firstIndex(where: { $0.id == id }) {
                active.append(inactive.remove(at: idx))
            } else if let idx = archive.firstIndex(where: { $0.id == id }) {
                active.append(archive.remove(at: idx))
            } else {
                // Session removed/deleted mid-flight — nothing left to hold.
                stillPending.removeValue(forKey: id)
            }
        }
        if stillPending != pendingLaunchGenerations {
            DispatchQueue.main.async { pendingLaunchGenerations = stillPending }
        }
        return (active, inactive, archive)
    }

    /// Begins (or restarts) a hold for `id` and schedules its 5s timeout,
    /// tagged with the generation `PendingLaunchHold.begin` just minted so
    /// the timeout only clears the hold it was scheduled for (BACKLOG I) —
    /// see `PendingLaunchHold.timeoutShouldClear`.
    private func beginPendingLaunch(for id: UUID) {
        let started = PendingLaunchHold.begin(id: id, in: pendingLaunchGenerations)
        pendingLaunchGenerations = started.generations
        let token = started.token
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            guard PendingLaunchHold.timeoutShouldClear(id: id, token: token, in: pendingLaunchGenerations) else { return }
            pendingLaunchGenerations.removeValue(forKey: id)
        }
    }

    // MARK: - Session Row

    private func sessionRow(
        for session: AgentSession, section: SessionSection, sectionList: [AgentSession],
        subtitle: String? = nil, showsSubtitle: Bool = true, projectDrop: ProjectDropTarget? = nil, staggerIndex: Int,
        thread: ThreadOutline.Role = .flat
    ) -> some View {
        let project = store.projects.first { $0.id == session.projectId }
        // A row that needs you says what it asks and draws its action line,
        // wherever it sits (card 01).
        let prompt = rowPrompt(session.id)
        let projectName = project?.name ?? "Unknown"
        let indicatorState = indicator(for: session.id)
        // A dispatcher's thread has no manual order of its own and may not
        // be in `sectionList` (an inactive thread): no drag, no drop.
        let isThread = thread == .child
        // Archive has no manual order (always newest-first) — no reorder
        // affordances (drop target, Move Up/Down) on its rows. It's still a
        // valid DRAG SOURCE, since decision 3 lets it be dragged up into
        // Active/Pinned; that's `.onDrag` below, applied unconditionally —
        // `supportsReorder` only gates the drop-delegate side.
        let supportsReorder = section != .archive
        let indexInSection = sectionList.firstIndex(where: { $0.id == session.id })

        return RecentsRowView(
            session: session,
            projectName: projectName,
            indicatorState: indicatorState,
            hookUnconfirmed: coordinator.codexHookUnconfirmed(for: session),
            subtitle: prompt?.subtitle ?? subtitle,
            showsSubtitle: showsSubtitle || prompt != nil,
            prompt: prompt,
            approvalsEnabled: approvalsEnabled,
            hasPairedBrowser: PairedBrowserRows.hasBrowser(session.id, pairedBrowsers: coordinator.pairedBrowserByTerminal),
            thread: thread,
            onToggleThreads: { ThreadOutline.toggle(session.id, collapsedRaw: $collapsedDispatchersRaw) },
            isActive: coordinator.sidebarSelectedSessionId == session.id,
            isEditing: editingSessionId == session.id,
            editingName: editingSessionId == session.id ? $editingName : .constant(""),
            isRenameFocused: $renameFieldFocused,
            onTap: { coordinator.focusSession(id: session.id) },
            onCommitRename: { commitRename(session: session) },
            onCancelRename: { cancelRename() },
            onAnswerInTerminal: { coordinator.focusSession(id: session.id) },
            onApprovalDecision: { decision, approval in
                coordinator.sessionPopover.respond(decision, sessionId: session.id, prompt: approval)
            },
            staggerIndex: staggerIndex,
            dialEpoch: SidebarDialTuning.epoch()
        )
        .equatable()
        .contextMenu {
            let actions = SessionRowMenu.actions(isRunning: coordinator.isRunning(id: session.id), canResume: session.resume != nil)
            ForEach(Array(actions.enumerated()), id: \.offset) { _, action in
                if let action {
                    Button(action.title, role: action == .delete ? .destructive : nil) {
                        perform(action, on: session)
                    }
                } else {
                    Divider()
                }
            }
        }
        .modifier(SessionRowDragModifier(
            isEnabled: dragInteractionsEnabledForRendering && !isThread,
            session: session,
            dragState: $dragState
        ))
        .modifier(SessionRowDropModifier(
            isEnabled: supportsReorder && dragInteractionsEnabledForRendering && !isThread,
            section: section,
            sectionList: sectionList,
            hoveredSession: session,
            dragState: $dragState,
            draggedContext: { [self] id in draggedContext(for: id) },
            performDrop: { [self] draggedId, gap in performGapDrop(draggedId: draggedId, gap: gap, targetList: sectionList) },
            projectDrop: projectDrop,
            rowHeight: drawnRowHeight(session.id)
        ))
        .accessibilityAction(named: Text("Move Up")) {
            guard supportsReorder else { return }
            moveWithinSection(session: session, indexInSection: indexInSection, direction: -1, sectionList: sectionList)
        }
        .accessibilityAction(named: Text("Move Down")) {
            guard supportsReorder else { return }
            moveWithinSection(session: session, indexInSection: indexInSection, direction: 1, sectionList: sectionList)
        }
        // What the list scrolls to when this row is selected
        // (`SidebarSelectionFollower`).
        .background(alignment: .top) {
            SidebarSelectionFollow.ScrollTarget(
                rowId: session.id.uuidString, isSelected: coordinator.sidebarSelectedSessionId == session.id
            )
        }
    }

    /// Runs one `SessionRowMenu` action on `session`.
    private func perform(_ action: SessionRowMenu.Action, on session: AgentSession) {
        switch action {
        case .rename:
            beginRename(session: session)
        case .stop:
            // A stopped session must never keep rendering as Active
            // for the rest of an open relaunch hold (BACKLOG I) —
            // end it outright rather than wait out the timeout.
            pendingLaunchGenerations = PendingLaunchHold.end(id: session.id, in: pendingLaunchGenerations)
            coordinator.stopSessionWithConfirmation(id: session.id)
        case .resume:
            relaunchSession(session, mode: .resume)
        case .startFresh:
            relaunchSession(session, mode: .fresh)
        case .delete:
            coordinator.clearRuntime(id: session.id)
            store.removeSession(id: session.id)
        }
    }

    // MARK: - Drag / Drop

    /// Applies a resolved `SessionDropAction`. This is the ONE call site
    /// that turns a drop into a store mutation — every row's
    /// `SessionRowDropDelegate`, every section's end-of-list zone, and the
    /// empty-Pinned zone all funnel through `performGapDrop` above into
    /// here. Everything decision-related still lives in the pure
    /// `SessionSectionDrop.resolve`, tested directly in
    /// `SessionSectionDropTests`.
    private func applySectionDropAction(
        _ action: SessionDropAction,
        draggedId: UUID,
        draggedSession: AgentSession,
        beforeId: UUID?,
        targetList: [AgentSession]
    ) {
        switch action {
        case .reject:
            return
        case .reorder:
            store.moveSessionInSessionsView(id: draggedId, before: beforeId, within: targetList)
        case .pin:
            store.setSessionPinned(id: draggedId, true)
            store.moveSessionInSessionsView(id: draggedId, before: beforeId, within: targetList)
        case .unpin(let relaunchIfClosed):
            store.setSessionPinned(id: draggedId, false)
            if relaunchIfClosed {
                beginPendingLaunch(for: draggedId)
                relaunchSession(draggedSession, mode: draggedSession.resume != nil ? .resume : .fresh)
            }
            store.moveSessionInSessionsView(id: draggedId, before: beforeId, within: targetList)
        case .relaunch:
            beginPendingLaunch(for: draggedId)
            relaunchSession(draggedSession, mode: draggedSession.resume != nil ? .resume : .fresh)
            store.moveSessionInSessionsView(id: draggedId, before: beforeId, within: targetList)
        }
    }

    /// VoiceOver/keyboard reorder within one section — the accessible
    /// counterpart to drag-reorder. `direction` is -1 (up) or +1 (down); a
    /// move past either end of the section is a no-op. Adjacent swap,
    /// expressed as "insert before" the id that will end up on the other
    /// side of the swap — same rule drag-drop uses, so both paths share one
    /// insertion semantic in `WorkspaceStore.moveSessionInSessionsView`.
    private func moveWithinSection(session: AgentSession, indexInSection: Int?, direction: Int, sectionList: [AgentSession]) {
        guard let indexInSection else { return }
        let target = indexInSection + direction
        guard target >= 0, target < sectionList.count else { return }

        let beforeId: UUID?
        if direction < 0 {
            // Moving up: insert before whatever currently sits at `target`.
            beforeId = sectionList[target].id
        } else {
            // Moving down: insert before whatever comes right after `target`
            // (nil — drop at end — if `target` is the last row).
            let afterTarget = target + 1
            beforeId = afterTarget < sectionList.count ? sectionList[afterTarget].id : nil
        }
        store.moveSessionInSessionsView(id: session.id, before: beforeId, within: sectionList)
    }

    // MARK: - Empty State

    private var emptyState: some View {
        VStack(spacing: Space.s12) {
            GhostCharacterView(character: .blinky, color: Color(.tertiaryLabelColor))
                .frame(width: 48, height: 48)

            Text("No sessions yet")
                .typeRamp(.label)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The rail has no room for it; it leaves with the labels.
        .modifier(MorphLabelFade())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("No sessions yet")
    }

    // MARK: - Rename

    private func beginRename(session: AgentSession) {
        editingName = session.name
        editingSessionId = session.id
        DispatchQueue.main.async {
            renameFieldFocused = true
        }
    }

    private func commitRename(session: AgentSession) {
        // Guards against the Esc blur-commit race: cancelRename() clears
        // editingSessionId synchronously, so a commit that was scheduled
        // before the cancel ran (see RecentsRowView's deferred onChange)
        // finds a stale/mismatched id here and bails instead of writing.
        guard editingSessionId == session.id else { return }
        let trimmed = editingName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, trimmed != session.name {
            store.renameSession(id: session.id, name: trimmed)
        }
        // Clear the sentinel before dropping focus: clearing focus itself
        // triggers the onChange handler that schedules a deferred commit,
        // so a re-entrant commit only sees the guard fail if the sentinel
        // is already nil by the time that handler runs.
        editingSessionId = nil
        renameFieldFocused = false
    }

    private func cancelRename() {
        // Clear the sentinel before dropping focus: renameFieldFocused =
        // false is itself a true→false transition that fires the same
        // onChange handler this cancel is trying to defeat. The guard in
        // commitRename only works if editingSessionId is already nil when
        // that deferred handler runs.
        editingSessionId = nil
        editingName = ""
        renameFieldFocused = false
    }

    // MARK: - Relaunch

    private func relaunchSession(_ session: AgentSession, mode: SessionCoordinator.RelaunchMode) {
        _Concurrency.Task {
            await coordinator.relaunch(session: session, mode: mode)
        }
    }

    // MARK: - Section Membership (static so tests can call without a view instance)
    //
    // Bucketing here delegates entirely to `SessionBucket.membership(status:
    // startedThisLaunch:)` — the one Active/Inactive/Archive rule shared with
    // project view's `WorkspaceStore.computeSessionGroups`. Never re-derive
    // membership locally; both views must call the same function.

    /// Pure, testable variant of the `pinnedSessions` instance property.
    /// Pinning is layered ON TOP of `SessionBucket.membership` (see
    /// `SessionSection.section(isPinned:bucket:)`) — a pinned session is
    /// excluded from `activeSessions`/`inactiveSessions`/`archiveSessions`
    /// below regardless of its bucket.
    static func pinnedSessions(
        from sessions: [AgentSession],
        pinningAvailable: Bool = SessionPinning.isAvailable
    ) -> [AgentSession] {
        orderedBySessionViewOrder(sorted(sessions: sessions.filter {
            $0.isPinnedForDisplay(pinningAvailable: pinningAvailable)
        }))
    }

    /// Pure, testable variant of the `activeSessions` instance property.
    static func activeSessions(
        from sessions: [AgentSession],
        statuses: [UUID: SessionStatus],
        pinningAvailable: Bool = SessionPinning.isAvailable
    ) -> [AgentSession] {
        orderedBySessionViewOrder(sorted(sessions: sessions.filter {
            !$0.isPinnedForDisplay(pinningAvailable: pinningAvailable) && SessionBucket.membership(status: statuses[$0.id], startedThisLaunch: false) == .active
        }))
    }

    /// Pure, testable variant of the `inactiveSessions` instance property —
    /// `sessionIdsStartedThisLaunch` is passed in rather than read from a
    /// coordinator so this stays a pure function callers can test directly.
    /// Ordering matches `activeSessions` (append order, then
    /// `sessionViewOrder`) — only `archiveSessions` reverses.
    static func inactiveSessions(
        from sessions: [AgentSession],
        statuses: [UUID: SessionStatus],
        sessionIdsStartedThisLaunch: Set<UUID>,
        pinningAvailable: Bool = SessionPinning.isAvailable
    ) -> [AgentSession] {
        orderedBySessionViewOrder(sorted(sessions: sessions.filter {
            !$0.isPinnedForDisplay(pinningAvailable: pinningAvailable) && SessionBucket.membership(
                status: statuses[$0.id],
                startedThisLaunch: sessionIdsStartedThisLaunch.contains($0.id)
            ) == .inactive
        }))
    }

    /// Pure, testable variant of the `archiveSessions` instance property.
    /// Together with `pinnedSessions`, `activeSessions`, and
    /// `inactiveSessions` this is an exact four-way partition — every
    /// session lands in exactly one section. Sorted newest-first via
    /// `AgentSession.sortedNewestFirst(_:)` — the one bucket that does NOT
    /// keep append order and does NOT use `sessionViewOrder`, per Sean's
    /// call that Archive should read reverse-chronological with no manual
    /// order.
    static func archiveSessions(
        from sessions: [AgentSession],
        statuses: [UUID: SessionStatus],
        sessionIdsStartedThisLaunch: Set<UUID>,
        pinningAvailable: Bool = SessionPinning.isAvailable
    ) -> [AgentSession] {
        let archived = sorted(sessions: sessions.filter {
            !$0.isPinnedForDisplay(pinningAvailable: pinningAvailable) && SessionBucket.membership(
                status: statuses[$0.id],
                startedThisLaunch: sessionIdsStartedThisLaunch.contains($0.id)
            ) == .archive
        })
        return AgentSession.sortedNewestFirst(archived)
    }

    // MARK: - Sorting (static so tests can call without a view instance)

    /// Cross-project flat order for the Sessions tab: array position in the
    /// passed-in array ALONE — i.e. append/creation order in `store.sessions`.
    ///
    /// `AgentSession.sortOrder` is scoped to reordering WITHIN a project (see
    /// its doc comment) and must never be used as a cross-project sort key —
    /// two different projects each independently number their own sessions
    /// `0..<n`, so keying a flat, cross-project list on `sortOrder` interleaves
    /// unrelated projects (A1, B1, A2, B2, A3) and can land a freshly created
    /// session in the middle of the list instead of at the end.
    ///
    /// Callers always pass an already order-preserving filtered slice of
    /// `store.sessions` (`Array.filter` preserves relative order), so this is
    /// effectively an identity pass. Kept as a named, independently testable
    /// function — rather than inlined at each call site — so "no sortOrder,
    /// no reshuffling" has one place to read, change, and test, and so this
    /// can never regain a `Dictionary(uniqueKeysWithValues:)`-style trap on a
    /// duplicate session id (a real risk: session ids come from
    /// `workspace.json`, a file written by multiple windows).
    static func sorted(sessions: [AgentSession]) -> [AgentSession] {
        sessions
    }

    /// Layers drag-reorder on top of the append-order base from `sorted(sessions:)`.
    /// Sessions with an explicit `sessionViewOrder` sort ascending by it, ahead
    /// of any session without one; sessions without one keep their relative
    /// append/creation order. Only ever called on an already section-filtered
    /// list (Pinned, Active, or Inactive — Archive doesn't call this, see
    /// `archiveSessions`), so `sessionViewOrder` values are only ever compared
    /// within the section they were assigned in.
    static func orderedBySessionViewOrder(_ sessions: [AgentSession]) -> [AgentSession] {
        sessions
            .enumerated()
            .sorted { lhs, rhs in
                switch (lhs.element.sessionViewOrder, rhs.element.sessionViewOrder) {
                case let (l?, r?):
                    if l != r { return l < r }
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                case (nil, nil):
                    break
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }
}

/// A session row's context menu, as data so tests can read it. Sessions
/// have no Pin: pinning is a project-only concept (Sean, 2026-10-12), and
/// `AgentSession.isPinned` stays only so older workspace files still load.
enum SessionRowMenu {
    enum Action: Equatable {
        case rename, stop, resume, startFresh, delete

        var title: String {
            switch self {
            case .rename: return "Rename"
            case .stop: return "Stop"
            case .resume: return "Resume"
            case .startFresh: return "Start Fresh"
            case .delete: return "Delete"
            }
        }
    }

    /// A `nil` entry is a divider. A running session can only be stopped;
    /// a closed one can be resumed (when it has a resume handle), started
    /// fresh, or deleted.
    static func actions(isRunning: Bool, canResume: Bool) -> [Action?] {
        var result: [Action?] = [.rename, nil]
        if isRunning {
            result.append(.stop)
        } else {
            if canResume { result.append(.resume) }
            result.append(contentsOf: [.startFresh, .delete])
        }
        return result
    }
}

#if DEBUG
#Preview("Sessions — active + archive") {
    let store = WorkspaceStore(testingProjects: [
        Project(name: "ghostties", rootPath: "~/Code/ghostties"),
        Project(name: "portfolio", rootPath: "~/Code/portfolio"),
    ])
    let coordinator = SessionCoordinator()
    return RecentsListView()
        .environmentObject(store)
        .environmentObject(coordinator)
        .environmentObject(SidebarWidthModel(width: 220))
        .frame(width: 220, height: 500)
        .preferredColorScheme(.dark)
}

#Preview("Sessions — empty") {
    let store = WorkspaceStore(testingProjects: [])
    let coordinator = SessionCoordinator()
    return RecentsListView()
        .environmentObject(store)
        .environmentObject(coordinator)
        .environmentObject(SidebarWidthModel(width: 220))
        .frame(width: 220, height: 500)
        .preferredColorScheme(.dark)
}
#endif
