import AppKit
import SwiftUI
import GhosttiesCore

/// The session composer, presented in the existing sidebar popover (Phase 2
/// of session-creation-unified — fixes D3/D11). A forked COPY of
/// `CommandPalette.swift`, not an edit of it: that file is byte-identical to
/// upstream and editing it in place converts a zero-conflict file into a
/// permanent rebase liability. See
/// `reference_command-palette-reuse` for the gotchas this fork works around.
///
/// Differences from the system palette, each tied to a specific defect:
/// - Sectioned RECENT / TEMPLATES / PROJECTS results instead of one flat
///   list — the search field filters both templates and projects.
/// - TYPE-FIRST entry (model A, replacing Slice A/B's breadcrumb chips —
///   see the note below). The field holds the literal typed string, always.
///   Composer UI 11 (plan §3 Step 3/4/5) replaced the resolution line that
///   used to sit beneath it with an in-field GHOST PLACEHOLDER
///   (`ghostPlaceholder`) showing the exact path Return
///   would currently commit and a STATUS STRIP for pre/post-Return errors.
///   Variant G (Pass A, locked 2026-08-30) removed the sibling branch
///   chevron control that used to sit beside the field; Pass C
///   (2026-08-30) removed the last one, `projectControl`, on Sean's call
///   that projects belong IN the results list, not behind a chevron — a
///   blank query now populates the PROJECTS lane with every project
///   instead of hiding it (`filteredProjectOptions`). The field's trailing
///   edge is a plain caret; the branch stage still opens by typing `>`, no
///   mouse route was ever added back for it.
/// - Prefix-first relevance ranking (`SessionComposerRanking`) instead of
///   boolean-match + color scoring.
/// - Focus-loss auto-dismiss removed: the project dropdown and
///   `+ Add project…`'s `NSOpenPanel` both take first responder, and either
///   would otherwise kill the composer mid-interaction (ship gate 2). This
///   is UNVERIFIED beyond source reading — see `ProjectDropdownView` below.
/// - `ComposerOption.id` is injectable (derived from the underlying
///   template/project id) instead of a fresh `UUID()` per recompute, so
///   options don't churn hover/scroll-to-selection on every keystroke.
/// - Proportions brought down to DESIGN.md's 11pt sidebar scale instead of
///   the system palette's 20pt field / 48pt row (D11).
///
/// NO session-name field — an unpinned session's name is its live terminal
/// title (locked decision). The search field only ever filters templates
/// and projects.
///
/// Model A rebuild (replaces Slice A's project chip and Slice B's branch
/// chip): three review rounds on the chip-based field kept finding blockers
/// that all shared one root cause — the field's TEXT and the CHIPS were two
/// representations of one underlying string, and they could disagree (a
/// branch segment that became uneditable, a branch consumed with no chip
/// rendering it, a token displayed twice). This rebuild has exactly ONE
/// representation: whatever the user typed is what the `TextField` holds,
/// completely and always — nothing is ever consumed into a hidden,
/// non-editable prefix. The command grammar underneath
/// (`SessionComposerCommandParser`) and the store-layer cascade/undo
/// (`SessionComposerStore`) are UNCHANGED; only the chip rendering and the
/// field-text transform that fed it are gone.
struct SessionComposerPalette: View {
    @Binding var isPresented: Bool
    let request: SessionComposerRequest

    @EnvironmentObject private var store: WorkspaceStore
    @EnvironmentObject private var coordinator: SessionCoordinator
    @ObservedObject private var composerStore: SessionComposerStore
    /// `theme` / `/theme` (`ComposerThemePickerModel`): the field's text
    /// picks a theme instead of a session.
    @ObservedObject private var themePicker: ComposerThemePickerModel
    /// The window's width (`SessionComposerOverlay`): the theme grid's
    /// card clamps to it.
    @Environment(\.composerAvailableWidth) private var composerAvailableWidth

    /// `composerStore` defaults to the real process-wide singleton for
    /// every production call site (`SessionComposerOverlay`,
    /// `ProjectDisclosureRow`), unchanged from before this initializer
    /// existed. The parameter exists so the Step 2 snapshot harness
    /// (`SessionComposerSnapshotTests`) can mount this view against an
    /// isolated `SessionComposerStore(isolatedForTesting:)` instead — this
    /// repo's `.shared` composer store has no environment-object seam, so
    /// without this the harness would have no way to avoid mutating the
    /// developer's real, persisted UserDefaults (pins, recents) on every
    /// test run.
    /// Round 13 review finding: `.singleLine`'s `newStyleFieldFontSize`/
    /// `newStyleFieldWidth` read `ComposerSingleLineTuning`'s `.standard`-
    /// defaulting call sites with no injection point, so no test could
    /// prove this palette actually consumes a non-default tuning without
    /// writing the real `UserDefaults.standard` domain — off-limits to a
    /// parallel `xcodebuild test` run for the same reason documented on
    /// the isolated stores above. `nil` (every production call site)
    /// falls through to `.standard`, unchanged.
    let tuningDefaultsForTesting: UserDefaults?

    /// Test seams for the Resume list: the relaunch call
    /// `HistoryActions.make(relaunch:)` already takes, and a fixed clock
    /// so captured row ages don't drift. `nil` in production.
    let resumeRelaunchForTesting: ((AgentSession, SessionCoordinator.RelaunchMode) -> Void)?
    let nowForTesting: Date?
    /// Replaces `coordinator.openComposerBrowser` so a test never reaches the
    /// shared store or CEF. `nil` in production.
    let openBrowserForTesting: ((Project, BrowserControl.Target?) -> Bool)?

    /// The window this palette sits in (`SessionComposerOverlay`). `nil`
    /// (a palette mounted on its own, as tests do) means a window with room
    /// for everything: the ghost stands and the list takes its full height.
    let containerFit: ComposerContainerFit?

    init(
        isPresented: Binding<Bool>,
        request: SessionComposerRequest,
        composerStore: SessionComposerStore = .shared,
        tuningDefaultsForTesting: UserDefaults? = nil,
        resumeRelaunchForTesting: ((AgentSession, SessionCoordinator.RelaunchMode) -> Void)? = nil,
        nowForTesting: Date? = nil,
        openBrowserForTesting: ((Project, BrowserControl.Target?) -> Bool)? = nil,
        containerFit: ComposerContainerFit? = nil
    ) {
        self.containerFit = containerFit
        self._isPresented = isPresented
        self.request = request
        self.composerStore = composerStore
        self._themePicker = ObservedObject(wrappedValue: composerStore.themePicker)
        self.tuningDefaultsForTesting = tuningDefaultsForTesting
        self.resumeRelaunchForTesting = resumeRelaunchForTesting
        self.nowForTesting = nowForTesting
        self.openBrowserForTesting = openBrowserForTesting
    }

    @State private var selectedIndex: UInt?
    /// The Resume list's keyboard state (`ComposerResumeState`): revealed
    /// (A5), resume column focused (A4), highlighted row.
    @State private var resumeState = ComposerResumeState()
    /// The ↓ list's top edge, from the window's top, while it shows
    /// (`downListMaxHeight`).
    @State private var downListTopY: CGFloat?
    /// Blocker 2 fix (Slice B review round 2): debounced re-refresh when a
    /// typed command resolves a DIFFERENT project than whatever the
    /// composer's worktree cache currently describes — see
    /// `SessionComposerStore.worktreesProjectId`'s doc comment. Cancelled
    /// and replaced on every `commandProject` change so a fast typist who
    /// flips through several project names before settling only ever fires
    /// the LAST one, never one refresh per keystroke.
    @State private var commandProjectRefreshTask: _Concurrency.Task<Void, Never>?
    // MARK: - No-match Enter feedback (command grammar slice 1)

    /// Drives `ShakeEffect` — 3 cycles / 6pt, animated over 0.25s. Bumped by
    /// one on every no-match Return. `ShakeEffect.effectValue` reads the
    /// ABSOLUTE value of `animatableData`, not a delta — bumping by whole
    /// integers works cleanly anyway because `shakesPerUnit` is an integer,
    /// so every whole increment lands the sine argument back on a
    /// zero-crossing, letting back-to-back no-match Returns restart a clean
    /// shake instead of visibly jumping mid-cycle.
    @State private var shakeTrigger: CGFloat = 0

    // MARK: - R14 Witness ghost (composer-only trial, single-line + centered only)

    /// Bumped on the four finished-event beats the Witness view doesn't
    /// detect on its own (an identity change is `ComposerWitnessView`'s own
    /// blend, not a beat sent here). See `ComposerWitness.Beat`
    /// hook sites: open (`onAppear`/`onChange(focusSearchFieldTrigger)`
    /// below), Tab accept (`handle(_:)` `.acceptedGhost` case above),
    /// unknown branch (`commit(template:)`'s `.unresolved` branch), launch
    /// (`commit(template:)`'s success branch).
    @State private var witnessBeat: ComposerWitness.Beat = .idle

    /// Placement gate (plan §1): toggle on.
    private var showsWitness: Bool {
        ComposerWitnessSetting.isEnabled(defaults: tuningDefaults)
    }

    private var witnessIdentity: ComposerWitness.Identity {
        ComposerWitness.identity(commandProject: commandProject, binding: request.projectBinding)
    }

    /// Reduce-motion fallback: a 400ms red border pulse instead of the
    /// shake, toggled true then back false after the duration.
    @State private var showNoMatchBorder = false
    /// Guards `.submitNoMatch` against a same-turn double-fire from
    /// `.onSubmit` + `Backport.onKeyPress` both firing on macOS 14+ (unlike
    /// `.submit`, nothing here synchronously invalidates a second handler's
    /// input — there's no list to swap out from under it). Set true
    /// synchronously on the first fire, cleared on the next runloop turn, so
    /// a second fire landing in the SAME turn is a no-op instead of driving
    /// `shakeTrigger` 0→2 and doubling the shake to 6 cycles.
    @State private var isHandlingNoMatchFeedback = false

    /// D6: guards `closeChipPickerOrDismiss` against a same-turn double-fire
    /// from its two `.onExitCommand` call sites (`queryRow`'s and
    /// the field's own `.exit` event) — same pattern as
    /// `isHandlingNoMatchFeedback` above.
    @State private var isHandlingExitCommand = false

    /// Round 12: the one production call site that resolves `NSGlassEffect
    /// View`'s real runtime availability — see `ComposerSingleLineBackground
    /// Choice`'s doc comment for why the SELECTION rule itself lives in a
    /// separate, unit-testable pure function instead of being inlined here.
    private var isGlassTreatmentAvailable: Bool {
        if #available(macOS 26.0, *) { return true }
        return false
    }

    private var isProjectLocked: Bool {
        if case .locked = request.projectBinding { return true }
        return false
    }

    private var query: String {
        composerStore.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var currentProject: Project? {
        // Command grammar slice 1: a resolved `<project> <remainder>` parse
        // takes precedence over `selectedProjectId` — the remainder needs
        // to filter THAT project's templates even though the dropdown
        // selection hasn't changed (selectProject(_:) also clears the
        // query, which would erase what's being typed).
        if let commandProject { return commandProject }
        guard let id = composerStore.selectedProjectId else { return nil }
        return store.projects.first(where: { $0.id == id })
    }

    // MARK: - Command grammar (slice 1)

    /// The project a locked composer's binding already fixes — Fix 3
    /// (round-2 review). `nil` unless `request.projectBinding` is
    /// `.locked`, in which case it's that exact project; fed to `parsePath`
    /// as `preResolvedProject` so branch/operator/thread matching can run
    /// against a locked composer's typed text (previously dead — see
    /// `isProjectLocked`'s call sites before this fix).
    private var lockedProject: Project? {
        if case .locked(let project) = request.projectBinding { return project }
        return nil
    }

    /// Project-only resolution pass — Fix 1 (round-2 review). `parsePath`'s
    /// project match never depends on `templates`/`knownBranchNames` (it's
    /// tried first, unconditionally), so this lightweight pass safely
    /// determines WHICH project's branch/template lists `commandParse`
    /// below should be scoped to, without `commandParse` ever feeding back
    /// into its own inputs (that would be a genuine circular reference:
    /// `commandParse` → `commandProject`/`currentProject` →
    /// `availableTemplates`/worktrees → `commandParse`).
    private var commandProjectIdHint: UUID? {
        // Round-4 review, defect: was `query` (trimmed). `parse()` builds
        // its ranges against whatever string it's handed, so passing raw
        // is range-safe — see `commandParse`'s doc comment for why the
        // trimmed contract diverges from `effectiveCommandParse` on the
        // exact keystroke that resolves a typed project.
        SessionComposerCommandParser.parse(
            query: composerStore.searchText, projects: store.projects, isLocked: isProjectLocked,
            preResolvedProject: lockedProject
        ).projectId
    }

    private var commandProjectHint: Project? {
        guard let id = commandProjectIdHint else { return nil }
        return store.projects.first(where: { $0.id == id })
    }

    /// Real branch names for whichever project `commandProjectIdHint`
    /// resolves — Fix 1. Sourced from the same worktree cache
    /// `typedBranchResolution` already reads; that cache is refreshed
    /// (debounced) whenever `commandProject` changes, so it can trail the
    /// hint by a keystroke on a fast typist, same tolerance already
    /// accepted for `typedBranchResolution` itself (see
    /// `TypedBranchResolution.pending`).
    private var commandKnownBranchNames: [String] {
        guard commandProjectHint != nil else { return [] }
        var names = composerStore.worktrees.compactMap { $0.branch }
        if let rootBranch = composerStore.currentBranchAtProjectRoot {
            names.append(rootBranch)
        }
        // Bug fix: the parser's `knownBranchNames` used to only ever see
        // branches that already have a worktree (plus the root branch) —
        // every other branch in the repo fell through to the ad-hoc/thread
        // free-text path regardless of the `>`-armed-branch fix above.
        // `branchesWithoutWorktree` is the store's already-computed list of
        // exactly those; appending it here is what makes a typed branch
        // with no worktree yet resolve to `.branch(...)` (unresolved, or
        // creatable — see `typedBranchCreateOffer` below) instead of
        // silently becoming a shell command.
        names.append(contentsOf: composerStore.branchesWithoutWorktree)
        return names
    }

    /// Real per-project template list for whichever project
    /// `commandProjectIdHint` resolves — Fix 1.
    private var commandTemplates: [AgentTemplate] {
        guard let project = commandProjectHint else { return [] }
        return SessionTemplateResolver.templates(for: project, store: store)
    }

    /// Tokenizes `query` against the known project list, real per-project
    /// branch names, and real per-project templates. `.none` (the common
    /// case) means "no command recognized" — every downstream filter below
    /// falls through to the ordinary whole-string query, byte-identical to
    /// before this parser existed.
    private var commandParse: SessionComposerCommandParser.ParseResult {
        // Round-4 review, defect: was `query` (trimmed). Since
        // `effectiveParse` returns `directParse` unchanged whenever a
        // project token was typed (the common "typed-project" shape), a
        // trimmed `commandParse` meant that shape never saw the raw-text
        // path `effectiveCommandParse` otherwise gets everywhere else —
        // `"ghostties codex "` failed to resolve the operator while
        // the implied-project equivalent `"codex "` did.
        SessionComposerCommandParser.parse(
            query: composerStore.searchText,
            projects: store.projects,
            knownBranchNames: commandKnownBranchNames,
            templates: commandTemplates,
            isLocked: isProjectLocked,
            preResolvedProject: lockedProject
        )
    }

    /// Fix 4 (round-2 review), re-routed through `effectiveParse` (round-3
    /// review, Blockers 2/3): when no project token was typed at all
    /// (`commandParse.projectId == nil`) but `currentProject` already
    /// resolves (the sticky/selected default the ghost placeholder is
    /// already showing), branch/operator/thread typing still needs to
    /// resolve against THAT project's context — `commandParse` itself came
    /// back `.none` in this shape, so its remainder fields are empty/
    /// invalid and can't just be reused. This is now the ONE parse of
    /// record every caller needing branch/operator/thread resolution reads
    /// — `templateFilterQuery`/`commandOptions` below AND
    /// `typedBranchResolution`/`currentBranchLabel` further down — so they
    /// can never diverge by construction (Blocker 3: they used to read two
    /// different parses, and a typed branch consumed by this one was
    /// invisible to the other, silently inheriting the picker's stale
    /// worktree pick instead of the typed branch). `rawQuery:
    /// composerStore.searchText` — NOT the trimmed `query` — is what fixes
    /// Blocker 2 (the trimmed text erased the trailing-whitespace signal
    /// `effectiveParse` needs to tell "project typed, nothing after it yet"
    /// apart from "project typed, content following it").
    private var effectiveCommandParse: SessionComposerCommandParser.ParseResult {
        let branchNames: [String] = {
            var names = composerStore.worktrees.compactMap { $0.branch }
            if let rootBranch = composerStore.currentBranchAtProjectRoot {
                names.append(rootBranch)
            }
            // Bug fix: see `commandKnownBranchNames`'s matching comment
            // above — the same gap exists here for the implied-project
            // (no project literally typed) resolution path.
            names.append(contentsOf: composerStore.branchesWithoutWorktree)
            return names
        }()
        return SessionComposerCommandParser.effectiveParse(
            rawQuery: composerStore.searchText,
            directParse: commandParse,
            impliedProject: currentProject,
            projects: store.projects,
            knownBranchNames: branchNames,
            templates: currentProject.map { SessionTemplateResolver.templates(for: $0, store: store) } ?? [],
            isLocked: isProjectLocked
        )
    }

    private var commandProject: Project? {
        if let projectId = commandParse.projectId {
            return store.projects.first(where: { $0.id == projectId })
        }
        // D3 fix: a genuine ≥2-token command whose remainder has been
        // backspaced down to nothing falls out of `commandParse` (it
        // requires ≥2 tokens), which used to drop the chip back to
        // whatever `selectedProjectId` still read — see
        // `SessionComposerCommandParser.stickyChipProjectId`'s doc comment
        // for the full failure mode. Keeps the chip resolved through that
        // empty-remainder state.
        guard let stickyId = SessionComposerCommandParser.stickyChipProjectId(
            rawQuery: composerStore.searchText,
            projects: store.projects,
            isLocked: isProjectLocked
        ) else { return nil }
        return store.projects.first(where: { $0.id == stickyId })
    }

    // MARK: - Branch segment eligibility (Slice B, B3 — chip deleted)

    /// Whether the project is a git repo at all — `branchControl` (and its
    /// picker) has no entry point unless the project genuinely IS one.
    /// Blocker 6 fix (Slice B review round 1):
    /// this used to be keyed off "did enumeration find anything to offer"
    /// (`!worktrees.isEmpty || !branchesWithoutWorktree.isEmpty`), but BOTH
    /// of those lists exclude cases that still mean "yes, this is a
    /// repo" — `worktrees` excludes the project's own root, and
    /// `branchesWithoutWorktree` excludes every already-claimed branch. A
    /// repo with exactly one branch checked out at its own root (a fresh
    /// project, the single most common first-run state) satisfies neither,
    /// so the segment never appeared and `+ new branch + worktree` was
    /// unreachable exactly where it matters most. `isGitRepo` is derived by
    /// the store from `GitWorktreeEnumerator.list(repoPath:)`'s UNFILTERED
    /// result (non-empty = a repo) — see `SessionComposerStore.refreshWorktrees`.
    private var isBranchSegmentEligible: Bool {
        composerStore.isGitRepo
    }

    /// Full three-state resolution of the typed branch token, if any —
    /// backs `commit(template:)`'s loud-failure path (blocker 2). See
    /// `SessionComposerCommandParser.TypedBranchResolution`'s doc comment
    /// for what each case means.
    ///
    /// Round-6 review, Blocker: the argument assembly is hoisted into
    /// `Self.resolveTypedBranch(branchToken:composerStore:resolvingForProjectId:)`
    /// below — an `internal static` seam, not `private` — specifically so a
    /// test can exercise the real production wiring (which STORED PROPERTY
    /// feeds `cachedProjectId`) instead of only `resolveTypedBranch`'s own
    /// pure logic. `cachedProjectId: composerStore.worktreesProjectId,` was
    /// silently dropped from this call in `4560d9b5c` (the same edit that
    /// swapped `resolvingForProjectId` from `commandProject?.id` to
    /// `currentProject?.id`), leaving the callee's `cachedProjectId == nil`
    /// default compared against a non-nil `resolvingForProjectId` forever —
    /// every typed branch read `.pending` permanently, and every EXISTING
    /// test called `resolveTypedBranch` directly with both arguments
    /// hand-passed, so none of them exercised this call site and all stayed
    /// green. See `SessionComposerBranchLaunchTests.typedBranchResolutionWiresComposerStoreWorktreesProjectIdAsCachedProjectId`.
    private var typedBranchResolution: SessionComposerCommandParser.TypedBranchResolution {
        Self.resolveTypedBranch(
            // Round-3 review, Blocker 3: reads `effectiveCommandParse`, the
            // SAME parse `templateFilterQuery`/`commandOptions` read, not
            // the un-implied `commandParse` — see `effectiveCommandParse`'s
            // doc comment. `commandParse.branchToken` alone never saw a
            // branch typed against an already-selected-but-not-literally-
            // typed project (`"main cco -n test"` with the project picked
            // via the dropdown): `commandParse` has no project context to
            // resolve "main" as a branch against in that shape, so it always
            // reported `.notTyped`, and this function silently deferred to
            // whatever worktree the picker had last selected instead of
            // "main".
            branchToken: effectiveCommandParse.branchToken,
            composerStore: composerStore,
            // Blocker 2 fix (Slice B review round 2): only trust
            // `composerStore.worktrees` when it actually describes the
            // project the branch was typed against — see
            // `worktreesProjectId`'s doc comment and
            // `TypedBranchResolution.pending`'s. Round-3 review, Blocker 3:
            // `currentProject`, not `commandProject` — the branch above now
            // resolves against `currentProject`'s context (via
            // `effectiveCommandParse`'s `impliedProject`) even when nothing
            // was literally typed, so the project this resolution is FOR
            // must agree; `commandProject` stays `nil` in that exact shape
            // and would falsely read as a cache mismatch (`.pending`
            // forever) against a `worktreesProjectId` that already, and
            // correctly, points at `currentProject`.
            resolvingForProjectId: currentProject?.id
        )
    }

    /// Round-6 review, Blocker: the call-site wiring extracted out of
    /// `typedBranchResolution` above — reads `composerStore.worktrees`,
    /// `composerStore.currentBranchAtProjectRoot`, AND
    /// `composerStore.worktreesProjectId` (as `cachedProjectId`) directly
    /// off the passed-in store, so a test that constructs a real
    /// `SessionComposerStore` and calls this exercises the exact same
    /// property wiring production does — not a hand-passed
    /// `cachedProjectId:` a caller could silently omit.
    static func resolveTypedBranch(
        branchToken: String?,
        composerStore: SessionComposerStore,
        resolvingForProjectId: UUID?
    ) -> SessionComposerCommandParser.TypedBranchResolution {
        SessionComposerCommandParser.resolveTypedBranch(
            branchToken: branchToken,
            worktrees: composerStore.worktrees,
            currentBranchAtProjectRoot: composerStore.currentBranchAtProjectRoot,
            cachedProjectId: composerStore.worktreesProjectId,
            resolvingForProjectId: resolvingForProjectId
        )
    }

    /// What the branch chip displays: the typed branch token if a command
    /// resolved one, else the picker's current pick's branch name, else
    /// `nil` (no chip rendered — see `queryRow`).
    private var currentBranchLabel: String? {
        // Round-3 review, Blocker 3: same single-parse-of-record read as
        // `typedBranchResolution` above.
        if let token = effectiveCommandParse.branchToken { return token }
        guard let path = composerStore.selectedWorktreePath else { return nil }
        return composerStore.worktrees.first(where: { $0.path == path })?.branch ?? path
    }

    /// The 11.1 rest-state ghost placeholder (Step 3, Composer UI 11 plan
    /// §3) — the descriptor cycle's last item. Built
    /// from the exact same segments `selectedOption` and a Return commit
    /// read (D-B) — see `SessionComposerCommandParser.ghostPlaceholder`'s
    /// doc comment for the four rules and their order.
    private var ghostPlaceholder: String { ghostPlaceholder(for: selectedOption) }

    private func ghostPlaceholder(for option: ComposerOption?) -> String {
        let segments = SessionComposerCommandParser.resolutionLineSegments(
            projectName: currentProject?.name,
            isProjectLocked: isProjectLocked,
            isBranchSegmentEligible: isBranchSegmentEligible,
            isCreatingWorktree: composerStore.isCreatingWorktree,
            typedBranchResolution: typedBranchResolution,
            currentBranchLabel: currentBranchLabel,
            templateTitle: option?.title
        )
        return SessionComposerCommandParser.ghostPlaceholder(
            segments: segments,
            hasSelection: option != nil,
            projectsExist: !store.projects.isEmpty
        )
    }

    /// The ghost field's source — deliberately NOT `ghostPlaceholder` above.
    /// `ghostPlaceholder` is welded to `currentProject` (it always renders
    /// `"<currentProject.name> > ..."`), which is correct for the rest state
    /// (only ever shown while the field is EMPTY, before any option could
    /// diverge from the current project) but wrong once text is present:
    /// typing `bruk` against a highlighted `Brukas` PROJECT row — a
    /// different project than `currentProject` — produced a ghost that
    /// still started with `currentProject`'s name, so `bruk` was never a
    /// prefix of it and no ghost rendered at all, even though the list
    /// agreed on `Brukas`. This reads the CURRENTLY HIGHLIGHTED option's
    /// own resolved destination instead — the field and the list can no
    /// longer disagree about what Return would launch.
    ///
    /// No selection: falls back to the same four-rule empty-state text
    /// `ghostPlaceholder` computes (status text, not a destination — model
    /// A's own rules already cover "nothing resolved" correctly, so
    /// there's no reason to re-derive that half).
    ///
    /// Selection is a TEMPLATE (or the ad-hoc `Run "…"` row) in
    /// `currentProject`: identical to what `ghostPlaceholder` already
    /// computes — `selectedOption?.title` was always the right segment 3,
    /// the bug was only ever the project segment.
    ///
    /// Selection is a PROJECT row: Return opens a Shell at that project's
    /// root (`commitShell(in:)`), so the ghost reads `destination(for:)`
    /// — for every project row, the current project's included.
    private var ghostFullPathForField: String {
        guard let selectedOption else { return ghostPlaceholder }
        return ghostFullPath(for: selectedOption)
    }

    /// The ghost when the ↓ list owns the keyboard (list layout), else nil.
    /// Invariant: the ghost shows what Return will run. The highlighted
    /// template, project or verb row ghosts as it would as the top match;
    /// a Resume or "Show more" row has no completion, so the ghost clears.
    private var downListGhost: String? {
        guard resumeLayout == .list, resumeState.ownsKeyboard else { return nil }
        guard let id = resumeState.selection(in: resumeKeyboardRowIDs),
              let option = (downListTemplateOptions + downListProjectOptions).first(where: { $0.id == id })
        else { return "" }
        return ghostFullPath(for: option)
    }

    /// What `option` ghosts as: the same completion it would give as the
    /// top match.
    private func ghostFullPath(for selectedOption: ComposerOption) -> String {
        if let verb = ComposerVerb.all.first(where: { $0.optionId == selectedOption.id }) {
            return verb.word + " "
        }
        if selectedOption.template == nil,
           let targetProject = store.projects.first(where: { $0.id == selectedOption.id }) {
            return SessionComposerPalette.destination(for: targetProject)
        }
        return ghostPlaceholder(for: selectedOption)
    }

    /// What Return on `project`'s row launches: a Shell at the project
    /// root (Sean, 2026-10-12). Before that, Return on a project row only
    /// switched to it, and this resolved the template a SECOND Return would
    /// have launched there (default, then recent, then first available).
    /// `"Default"` is the branch segment's own "no override" wording, as in
    /// `resolutionLineSegments`.
    static func destination(for project: Project) -> String {
        "\(project.name) > Default > \(AgentTemplate.shell.name)"
    }

    /// Step 4 (Composer UI 11 plan §3): the status strip's single occupant —
    /// generalized from the old `writeError`-only strip. Additive: the
    /// resolution line is still present after this step, so its deletion
    /// (Step 5) reverts independently.
    private var statusStripMessage: String? {
        // Decision 1: a typed branch with no worktree gets an offered row
        // (`commandOptions`, below) rather than reading as a dead end — the
        // plain "not found" message would contradict that offer, so it's
        // suppressed whenever `typedBranchCreateOffer` applies. `writeError`
        // still wins over either, matching `statusStripMessage`'s own
        // priority.
        if composerStore.writeError == nil, typedBranchCreateOffer != nil {
            return nil
        }
        return SessionComposerCommandParser.statusStripMessage(
            writeError: composerStore.writeError,
            typedBranchResolution: typedBranchResolution
        )
    }

    /// The create-branch/create-worktree results row: present exactly when a
    /// project is current AND the typed branch token is an unresolved offer.
    /// A pure static so the row's existence is testable without mounting the
    /// view (`SessionComposerCreateBranchOptionTests`).
    static func createBranchOption(
        offerToken: String?,
        project: Project?,
        isKnownBranchWithoutWorktree: Bool,
        action: @escaping () -> Void
    ) -> ComposerOption? {
        guard let project, let token = offerToken else { return nil }
        return ComposerOption(
            id: SessionComposerCommandParser.createWorktreeRowId,
            title: SessionComposerCommandParser.createBranchOfferTitle(
                token: token,
                isKnownBranchWithoutWorktree: isKnownBranchWithoutWorktree
            ),
            subtitle: project.name,
            leadingIcon: "arrow.triangle.branch",
            action: action
        )
    }

    /// Composer variant G (Sean's ruling, 2026-08-31): the typed token in an
    /// armed branch position (`> <token>`), whenever it doesn't already
    /// resolve — `commandOptions` offers a create row for it, EITHER shape:
    /// a KNOWN branch with no worktree yet (`composerStore
    /// .branchesWithoutWorktree`, the pre-existing case — "Create worktree
    /// for X") or a token that matches no branch at all (the new case —
    /// "Create branch X", since creating it also creates its worktree; see
    /// `isTypedBranchCreateOfferForKnownBranch` below for which copy
    /// applies). This used to gate on `branchesWithoutWorktree.contains`
    /// alone, which is exactly what left an unknown token with no offer at
    /// all — the gap that silently exec'd it as a shell command (or, before
    /// `b5286319b`, dead-ended on "No worktree found"). `nil` for every
    /// other shape (nothing typed, already resolved).
    private var typedBranchCreateOffer: String? {
        guard case .unresolved(let token) = typedBranchResolution else { return nil }
        return token
    }

    /// Distinguishes the two `typedBranchCreateOffer` cases for COPY only —
    /// the create action itself (`composerStore.createWorktree`) is
    /// identical either way; `GitWorktreeEnumerator.add` already calls
    /// `branchExists` and runs `git worktree add -b <branch> <dir>` only
    /// when the branch doesn't exist yet, so no new git plumbing is needed
    /// here. `false` (the default) is safe for `token == nil` callers —
    /// they never render.
    private func isTypedBranchCreateOfferForKnownBranch(_ token: String) -> Bool {
        composerStore.branchesWithoutWorktree.contains(token)
    }

    /// Worktree-launch ruling (2026-08-27, control-flow inversion — review
    /// round 2): what "the composer field already resolves to something
    /// launchable" MEANS, for the ONE call site that's still allowed to
    /// launch (the typed-branch create row in `commandOptions` below — the
    /// branch picker's `inlineBranchPicker` create rows never launch, per
    /// finding 1). Thin wrapper over the pure, unit-tested
    /// `SessionComposerCommandParser.resolveWorktreeCreationLaunchTemplate`
    /// — see that function's doc comment for the three-tier resolution and
    /// why finding 3 (an unterminated template name) needed a middle tier
    /// this view-layer property used to skip entirely.
    private var worktreeCreationLaunchTemplate: AgentTemplate? {
        Self.worktreeCreationLaunchTemplate(project: currentProject, store: store, parse: effectiveCommandParse)
    }

    /// Round-4 review: the argument assembly extracted out of the private
    /// property above — same precedent as `resolveTypedBranch` a few
    /// screens up (`typedBranchResolution`/`resolveTypedBranch`, itself a
    /// round-6 extraction): a prior review claimed "no testable seam" here,
    /// which is wrong by that same precedent — hoisting the wiring into an
    /// `internal static` (not `private`) lets a test drive the REAL
    /// production scoping (`SessionTemplateResolver.templates(for:store:)`,
    /// round-3 finding 2's fix) against a real `Project`/`WorkspaceStore`,
    /// instead of only the pure resolver's logic with a hand-built template
    /// list a test could accidentally get right for the wrong reason.
    static func worktreeCreationLaunchTemplate(
        project: Project?,
        store: WorkspaceStore,
        parse: SessionComposerCommandParser.ParseResult
    ) -> AgentTemplate? {
        SessionComposerCommandParser.resolveWorktreeCreationLaunchTemplate(
            resolvedTemplateId: parse.resolvedTemplateId,
            remainderTokens: parse.remainderTokens,
            templates: project.map { SessionTemplateResolver.templates(for: $0, store: store) } ?? []
        )
    }

    /// Runs once `createWorktree`'s `onSuccess` fires (worktree-launch
    /// ruling, control-flow inversion): re-reads `worktreeCreationLaunchTemplate`
    /// LIVE (not a value captured before creation started — the field could
    /// have changed during the ≤10s window) and, if something resolves,
    /// commits through the SAME `commit(template:)` every other Return
    /// uses — `resolveCommitProjectId`, the `.workspaceDidCreateSessionInProject`
    /// post, and the `selectedIndex = nil` double-Return guard all come
    /// along for free, none of them reimplemented here. `commit(template:)`
    /// reads `composerStore.selectedWorktreePath`/`worktrees` at call time,
    /// both of which `createWorktree` already updated to the NEW worktree
    /// before invoking this — no destination needs to be threaded through
    /// explicitly. When nothing resolves, the composer stays open (B4's
    /// original behavior) and `reselectBestMatch()` moves the highlight
    /// onto the template list now that the create-offer row is gone, so the
    /// next keystroke continues the flow instead of restarting it.
    private func launchOrFocusAfterWorktreeCreation() {
        if let template = worktreeCreationLaunchTemplate {
            commit(template: template)
        } else {
            reselectBestMatch()
        }
    }

    /// The query field's binding (model A rebuild — replaces the deleted
    /// `queryFieldText`/`resolvedFieldSplit` prefix-consuming transform).
    /// `get` returns `composerStore.searchText` VERBATIM — never a computed
    /// remainder — and `set` writes whatever the field sends back
    /// UNCHANGED: this is the property that makes acceptance criterion 1
    /// ("the field's contents are always exactly `searchText`") true. The
    /// only thing layered on top of the identity get/set is the same D4 side
    /// effect the old binding also carried: disarming a pending chip-undo
    /// the instant the user types by hand (`noteSearchTextEditedByTyping()`)
    /// — that's engine-layer undo bookkeeping the composer breadcrumb spec
    /// still requires (⌘Z restoring a cleared segment as one step), not a
    /// transform of the value itself.
    private var searchTextBinding: Binding<String> {
        Binding(
            get: { composerStore.searchText },
            set: { newValue in
                composerStore.noteSearchTextEditedByTyping()
                composerStore.searchText = newValue
            }
        )
    }

    /// The text template/recent options are ranked against. A resolved
    /// command scopes filtering to the remainder (`cco -n test`, not the
    /// whole `ghostties cco -n test` query) — otherwise nothing in the
    /// project's own template list would ever match the project name that
    /// prefixes it. Fix 4 (round-2 review): gates on `currentProject`, not
    /// `commandProject` — a project can already be implied (sticky/
    /// selected default) with none typed at all, in which case
    /// `effectiveCommandParse` re-parses (via `effectiveParse`) against that
    /// implied project.
    private var templateFilterQuery: String {
        currentProject != nil ? effectiveCommandParse.remainderText : query
    }

    /// The `Run "<remainder>"` row appended in a new COMMAND section once a
    /// command is recognized. Blanket-running the remainder happens ONLY
    /// here, behind the same ≥2-token + project-match gate as the rest of
    /// the grammar — `filteredTemplateOptions` above still ranks any
    /// matching template first, so `ghostties codex` keeps reaching
    /// the Codex template instead of exec'ing a bare `codex` through the
    /// Run row. Fix 4 (round-2 review): gates on
    /// `currentProject`/`effectiveCommandParse` for the same reason
    /// `templateFilterQuery` above does — a bare `cco` typed with no
    /// project prefix, against an already-implied `currentProject`, still
    /// gets a Run row.
    private var commandOptions: [ComposerOption] {
        var options: [ComposerOption] = []

        // Decision 1 (superseded by the worktree-launch ruling, 2026-08-27;
        // control flow inverted in review round 2): a typed branch that
        // names a real branch with no worktree yet gets an offered row, not
        // silent creation and not a dead-end error. Selecting it arms
        // creation exactly like `inlineBranchPicker`'s own
        // `onCreateWorktree` row does — and now also launches straight into
        // the new worktree whenever `worktreeCreationLaunchTemplate`
        // resolves something, via `launchOrFocusAfterWorktreeCreation`'s
        // `onSuccess` callback, so creation completes the user's intent
        // instead of parking it. When nothing resolves, this is unchanged:
        // the composer stays open with the branch control reading
        // "Creating…" until it resolves. `selectedIndex = nil` FIRST,
        // mirroring `commit(template:)`'s own S1 comment: this row is now
        // reachable via `selectedOption?.action()` (Return) exactly like
        // the two call sites that comment already covers, so a second
        // Return fired before creation resolves must not re-select this
        // same row and start a second, concurrent `git worktree add` — the
        // STORE'S own `guard !isCreatingWorktree` in `createWorktree` is
        // the second, independent guard against the same race (covers the
        // mouse-click path this one doesn't).
        if let option = Self.createBranchOption(
            offerToken: typedBranchCreateOffer,
            project: currentProject,
            isKnownBranchWithoutWorktree: typedBranchCreateOffer.map(isTypedBranchCreateOfferForKnownBranch) ?? false,
            action: { [self] in
                guard let currentProject, let token = typedBranchCreateOffer else { return }
                selectedIndex = nil
                composerStore.createWorktree(named: token, in: currentProject) { _ in
                    launchOrFocusAfterWorktreeCreation()
                }
            }
        ) {
            options.append(option)
        }

        // Composer variant G: when an armed branch token consumed a word
        // that could equally have been read as the start of a command
        // (`typedBranchCreateOffer`), the parser's own remainder no longer
        // includes it — `parsePath` now always resolves an armed,
        // non-matching token as a (failed) branch lookup, never a
        // fall-through (see `parsePath`'s `branchArmed` handling). Prepending
        // the token back here is what keeps BOTH readings visible: the
        // create-branch row above, and this Run row showing exactly what
        // Sean's dominant no-branch idiom (`ghostties cco -n "thread name"`)
        // would have launched had the leading `>` never been typed at all —
        // `Run "cco -n thread name"`, not just `Run "-n thread name"` with
        // the verb silently dropped.
        let runRemainderTokens = typedBranchCreateOffer.map { [$0] + effectiveCommandParse.remainderTokens }
            ?? effectiveCommandParse.remainderTokens

        guard let currentProject,
              let template = SessionComposerCommandParser.makeAdHocTemplate(remainderTokens: runRemainderTokens)
        else { return options }

        options.append(
            ComposerOption(
                id: SessionComposerCommandParser.runRowId,
                title: "Run \"\(runRemainderTokens.joined(separator: " "))\"",
                subtitle: currentProject.name,
                leadingIcon: "terminal",
                action: { commit(template: template) }
            )
        )
        return options
    }

    // MARK: - Options

    private func makeOption(for template: AgentTemplate) -> ComposerOption {
        let group = SessionTemplateResolver.group(for: template)
        let isPreset = group == .preset

        // Subtitle: description first, then command (non-presets only), then
        // "Default shell" (non-presets only). Presets with no description
        // render no subtitle, matching the original.
        let subtitle: String? = {
            if let description = template.templateDescription { return description }
            if !isPreset, let command = template.command { return command }
            if !isPreset { return "Default shell" }
            return nil
        }()

        return ComposerOption(
            id: template.id,
            title: template.name,
            subtitle: subtitle,
            leadingIcon: template.icon ?? iconName(for: template),
            action: { commit(template: template) },
            template: template,
            templateGroup: group
        )
    }

    /// A project row (Sean, 2026-10-12, reversing variant G's "selecting a
    /// project starts nothing"): Return opens a Shell session in that
    /// project via `commitShell(in:)`; a click still scopes the composer
    /// to the project (`clickAction`) so the mouse keeps a route to that
    /// project's other templates. Typing `<project> <command>` and Tab
    /// completion never touch this row — see `projectWordIndex`, which
    /// only highlights a project row for a single word.
    private func makeOption(for project: Project) -> ComposerOption {
        ComposerOption(
            id: project.id,
            title: project.name,
            subtitle: nil,
            leadingIcon: "folder",
            action: { commitShell(in: project) },
            // `SessionComposerStore.selectProject(_:)` clears the query
            // alongside the id — load-bearing, not tidying: leaving a
            // project-scoping query like "ghos" in place after a project
            // row commits filters the newly-scoped project's OWN templates
            // against that same text, which rarely matches anything —
            // Return would silently do nothing (D1's dead end, PR #132
            // review round 2, F2). `selectedIndex = nil` here is the SAME
            // invariant `commit(template:)` documents (N1): every action
            // that replaces the option list nils `selectedIndex` FIRST, so
            // a same-keystroke double-fire (`.onSubmit` +
            // `.backport.onKeyPress`, macOS 14+) can't resolve
            // `selectedOption` against a list this action just swapped out
            // from under it (F1, PR #132 review round 2). `.onChange(of:
            // composerStore.searchText)` -> `reselectBestMatch()` (round-4
            // review swapped this trigger from `query`) re-seeds it in the
            // same update pass, so nothing is lost.
            clickAction: {
                selectedIndex = nil
                composerStore.selectProject(project.id)
            }
        )
    }

    private func iconName(for template: AgentTemplate) -> String {
        switch template.kind {
        case .shell: return "terminal"
        case .claudeCode: return template.agent != nil ? "cpu" : "sparkle"
        case .custom: return "gearshape"
        case .browser: return "globe"
        }
    }

    private var availableTemplates: [AgentTemplate] {
        guard let project = currentProject else { return [] }
        return SessionTemplateResolver.templates(for: project, store: store)
    }

    /// Recent `(project, template)` pairs scoped to the current project,
    /// most-recent-first, deduplicated by template.
    private var recentOptions: [ComposerOption] {
        guard let project = currentProject else { return [] }
        let recentIds = composerStore.recentSelections
            .filter { $0.projectId == project.id }
            .map { $0.templateId }

        var seen = Set<UUID>()
        var result: [ComposerOption] = []
        for id in recentIds {
            guard !seen.contains(id), let template = availableTemplates.first(where: { $0.id == id }) else { continue }
            seen.insert(id)
            result.append(makeOption(for: template))
        }
        return result
    }

    private var filteredRecentOptions: [ComposerOption] {
        SessionComposerRanking.sorted(recentOptions, query: templateFilterQuery, title: { $0.title }, subtitle: { $0.subtitle })
    }

    private var filteredTemplateOptions: [ComposerOption] {
        let recentIds = Set(filteredRecentOptions.map { $0.id })
        let base = availableTemplates
            .map(makeOption)
            .filter { !recentIds.contains($0.id) }
        return SessionComposerRanking.sorted(base, query: templateFilterQuery, title: { $0.title }, subtitle: { $0.subtitle })
    }

    // MARK: - Pinned lane (Composer UI 11, Step 2)

    /// Pinned templates, in pin order (most-recently-pinned-first), ranked
    /// within the lane by `SessionComposerRanking` once a query exists (a
    /// no-op against a blank query — `sorted` returns items unreordered
    /// then). Each carries `.pinned` trailing meta.
    private var pinnedOptions: [ComposerOption] {
        var seen = Set<UUID>()
        var result: [ComposerOption] = []
        for id in composerStore.pinnedTemplateIds {
            guard !seen.contains(id), let template = availableTemplates.first(where: { $0.id == id }) else { continue }
            seen.insert(id)
            result.append(makeOption(for: template).withTrailingMeta(.pinned))
        }
        return SessionComposerRanking.sorted(result, query: templateFilterQuery, title: { $0.title }, subtitle: { $0.subtitle })
    }

    /// Lane 1 (board 11.2): pinned options first, then recents minus
    /// whatever's already pinned — a pinned-and-recent item renders once, in
    /// the pinned block, keeping only the pin glyph (11.11 backlog strawman,
    /// built as adapted). Non-pinned recents carry `.recent` trailing meta.
    private var lane1Options: [ComposerOption] {
        Self.composeLane1(
            pinned: pinnedOptions,
            recent: filteredRecentOptions.map { $0.withTrailingMeta(.recent) }
        )
    }

    /// Pure composition of lane 1 — extracted as a static, directly
    /// testable seam (this file's established pattern, e.g.
    /// `SessionComposerStore.resolveLaunchTemplate`) because `onAppear`'s
    /// `selectedIndex = bestSelectionIndex(in: flattenedOptions)` no longer
    /// seeds off `flattenedOptions[0]` at a blank query: it selects Shell
    /// (`restStateSelectionIndex`), so lane order decides only what RENDERS
    /// first, not what Return commits — and neither `flattenedOptions` nor `onAppear`'s
    /// `@State` write is otherwise reachable from a test (no SwiftUI
    /// view-test harness in this repo). G-F8: pinned options always precede
    /// non-pinned recents here (display order only; the blank-query default
    /// is Shell regardless), proven by
    /// `SessionComposerLaneOrderingTests.composeLane1PutsThePinnedHeadAtIndexZero`.
    static func composeLane1(pinned: [ComposerOption], recent: [ComposerOption]) -> [ComposerOption] {
        let pinnedIds = Set(pinned.map { $0.id })
        let recentMinusPinned = recent.filter { !pinnedIds.contains($0.id) }
        return pinned + recentMinusPinned
    }

    /// Rest-state cap for the TEMPLATES and PROJECTS lanes (Sean, 2026-08-30):
    /// a blank query showed 1 recent + 6 templates + 6 projects, scrolling
    /// past the fold. Matches the precedent already set by
    /// `SessionComposerStore.maxRecents`, which has always capped RECENT at
    /// 3 — this just extends the same number to the other two lanes.
    /// Rest-state only: a non-blank query is never capped, since hiding a
    /// filtered match defeats the point of searching for it.
    private static let restStateLaneCap = 3

    /// Pure seam behind the rest-state cap — extracted (this file's
    /// established pattern, e.g. `composeLane1`) so "cap applies only at a
    /// blank query, after ordering" is directly testable without a SwiftUI
    /// view-test harness. Callers pass their lane's already-ordered options;
    /// a non-blank `query` returns them unchanged.
    static func applyRestStateCap(to options: [ComposerOption], query: String) -> [ComposerOption] {
        guard query.isEmpty else { return options }
        return Array(options.prefix(restStateLaneCap))
    }

    /// The single Shell predicate: the built-in Shell (by id) if listed,
    /// else the first shell-kind template.
    private static func shellIndex(in options: [ComposerOption]) -> Int? {
        options.firstIndex { $0.template?.id == AgentTemplate.shell.id }
            ?? options.firstIndex { $0.template?.kind == .shell }
    }

    /// Sean's rule (2026-10-20): the default is ALWAYS Shell. At a blank
    /// query the highlighted row is Shell, never whatever happens to lead
    /// the list — index 0 is a pin, the project's last-used template, or
    /// its `defaultTemplateId`, any of which can be Browser (the bug: the
    /// ghost read "<repo> > Default > Browser" and Tab/Return opened a
    /// browser). Browser or any other template opens only when typed or
    /// picked, so a non-Shell template is NEVER selected implicitly: with
    /// no Shell row the first non-template row (a project row, whose
    /// Return opens a Shell at its root, 933e910ce) is used, else `nil`.
    static func restStateSelectionIndex(in options: [ComposerOption]) -> Int? {
        shellIndex(in: options) ?? options.firstIndex { $0.template == nil }
    }

    /// Hoists Shell (same predicate as the selection) to the head of the
    /// rest-state TEMPLATES lane, so the 3-row rest-state cap
    /// (`applyRestStateCap`) can't drop it. Stable otherwise.
    static func shellFirst(_ options: [ComposerOption]) -> [ComposerOption] {
        guard let i = shellIndex(in: options), i > 0 else { return options }
        var result = options
        result.insert(result.remove(at: i), at: 0)
        return result
    }

    /// Lane 2 (board 11.2): remaining templates minus anything already
    /// surfaced in lane 1 (recent OR pinned) — `filteredTemplateOptions`
    /// already excludes recents; this additionally excludes pins so a
    /// pinned-but-not-recent template doesn't render twice.
    private var lane2Options: [ComposerOption] {
        let pinnedIds = Set(pinnedOptions.map { $0.id })
        let options = filteredTemplateOptions.filter { !pinnedIds.contains($0.id) }
        return Self.applyRestStateCap(to: query.isEmpty ? Self.shellFirst(options) : options, query: query)
    }

    /// Query-matching projects (S2, locked decision: "the search field
    /// filters BOTH templates and projects"). Variant G (Pass C, 2026-08-30):
    /// Sean removed `projectControl` — the trailing chevron that used to be
    /// the only way to browse every project unfiltered — on the premise
    /// that "the projects were going to be in the search / input results."
    /// A blank query now populates this lane with every project instead of
    /// returning empty, so browsing moved INTO the results well rather than
    /// disappearing. Return on a row here opens a Shell session in that
    /// project; a click scopes the composer to it (`makeOption(for:)`).
    private var filteredProjectOptions: [ComposerOption] {
        // N3: `.locked` fixes the project at the write path (`commit()`
        // resolves from the bound project, never `selectedProjectId`), so
        // letting a project row re-scope the list here would show project B
        // while `commit()` still creates in locked project A. This guard
        // stays even though the empty-query guard next to it is gone —
        // locked composers never show a PROJECTS lane at all, blank query
        // or not.
        //
        // A resolved command does NOT suppress this section (reverted —
        // that suppression was never in the brief and made a multi-word
        // project name unreachable: with projects "ghostties" and
        // "ghostties web", typing "ghostties web" resolves token 1 against
        // the first project and, with PROJECTS hidden, offers only
        // `Run "web"` — the project being named disappears from the list.
        // A mis-parse must stay recoverable, so PROJECTS keeps ranking
        // against the raw `query` exactly as it does with no command typed.
        guard !isProjectLocked else { return [] }

        guard !query.isEmpty else {
            // Blank query: `SessionComposerRanking.sorted` returns `items`
            // unfiltered AND unreordered on a blank query (see its own doc
            // comment), which would just be `store.projects`' raw storage
            // order — not a defensible rest-state order. `ProjectDropdownView`
            // (the inline picker this lane replaces as the browse route)
            // already solved "order every project with no query" via
            // `SessionComposerProjectOrdering.order`: cascade pick first,
            // then most-recently-used, then alphabetical. Reused verbatim
            // here rather than inventing a second ordering for the same
            // "browse everything" job.
            let recentIds = SessionComposerStore.shared.recentProjectIds
            let ordered = SessionComposerProjectOrdering.order(
                projects: store.projects,
                cascadePick: currentProject?.id,
                recentProjectIds: recentIds
            )
            return Self.applyRestStateCap(to: ordered.map(makeOption), query: query)
        }

        let options = store.projects.map(makeOption)
        return SessionComposerRanking.sorted(options, query: query, title: { $0.title })
    }

    /// The full flattened list, in on-screen order, used for keyboard
    /// navigation and selection clamping. COMMAND renders last — matching
    /// templates in TEMPLATES rank first, per the locked design.
    ///
    /// G-F8 (Step 2): lane 1 is pinned-then-recent, so index 0 here is the
    /// top PINNED template when any pin exists. That is display order only:
    /// `onAppear` seeds `selectedIndex` via `bestSelectionIndex`, which
    /// selects Shell at a blank query regardless of what leads.
    private var flattenedOptions: [ComposerOption] {
        lane1Options + lane2Options + filteredProjectOptions + commandOptions
    }

    /// Verbs behind matching projects: when a project owns the typed prefix
    /// its ghost shows first, and down-arrow cycles on to the verb (Tab then
    /// accepts it). Only present in that collision; otherwise the verb's own
    /// ghost (`ComposerVerbs.completion`) already shows and no row is needed.
    private var verbOptions: [ComposerOption] {
        guard !isProjectLocked, !query.isEmpty else { return [] }
        return ComposerVerbs.verbsBehindProjects(text: query, projectNames: store.projects.map(\.name)).map { verb in
            let isBrowser = verb == .browser
            return ComposerOption(
                id: verb.optionId,
                title: verb.word,
                subtitle: nil,
                leadingIcon: isBrowser ? "globe" : "paintpalette",
                action: {
                    if isBrowser {
                        commitBrowser(argument: nil)
                    } else {
                        composerStore.searchText = "/" + ComposerThemeCommand.word + " "
                    }
                }
            )
        }
    }

    private var selectedOption: ComposerOption? {
        guard let selectedIndex else { return nil }
        let options = flattenedOptions
        return if selectedIndex < options.count {
            options[Int(selectedIndex)]
        } else {
            options.last
        }
    }

    /// D1 fix: the best-tier option across the WHOLE flattened list, not
    /// just index 0. RECENT → TEMPLATES → PROJECTS render in that fixed
    /// section order (`flattenedOptions`), and `SessionComposerRanking.sorted`
    /// only ranks WITHIN each section — so a `.substring` match on a
    /// Templates row's subtitle used to always beat an `.exactPrefix` match
    /// on a Projects row purely because Templates renders above Projects
    /// (e.g. typing "ghos" selected a preset template whose
    /// description mentions "Ghostties" over the "ghostties" project
    /// itself). Ties — including a blank query, where every option is
    /// untiered — keep index 0, i.e. current section order, so unambiguous
    /// queries and the empty-query default are unchanged.
    private func bestSelectionIndex(in options: [ComposerOption]) -> UInt? {
        // Composer variant G (Sean's ruling, 2026-08-31): a typed `>` is the
        // deliberate, formal way to declare a branch — once the field offers
        // a create-branch/create-worktree row for it (`typedBranchCreateOffer`),
        // that row leads the list outright, ahead of the `Run "X"` row
        // sitting right next to it and ahead of text ranking. Checked BEFORE
        // the resolved-operator-template override below: an armed, unresolved
        // branch position can never coexist with a resolved operator segment
        // in the same parse (the operator position isn't reachable until
        // branch is filled — see `parsePath`'s `filled` bookkeeping), so
        // there's no real ordering conflict between the two checks, only a
        // defensive one.
        if typedBranchCreateOffer != nil,
           let index = options.firstIndex(where: { $0.id == SessionComposerCommandParser.createWorktreeRowId }) {
            return UInt(index)
        }
        // Blocker 1 (round-3 review): a resolved operator template
        // (`effectiveCommandParse.resolvedTemplateId`) wins outright over
        // text ranking — the moment an operator resolves, its remainder is
        // EMPTY (see `ParseResult.resolvedTemplateId`'s doc comment), which
        // otherwise leaves every option tied and Return launching whatever
        // section order/most-recent-first happens to put at index 0, not
        // the template the user just named.
        if let resolvedTemplateId = effectiveCommandParse.resolvedTemplateId,
           let index = options.firstIndex(where: { $0.id == resolvedTemplateId }) {
            return UInt(index)
        }
        return Self.typedSelectionIndex(
            in: options,
            templateFilterQuery: templateFilterQuery,
            projectWordIndex: Self.projectWordIndex(
                in: options,
                projectIds: Set(filteredProjectOptions.map(\.id)),
                rawQuery: composerStore.searchText,
                currentProjectName: currentProject?.name
            )
        ).map { UInt($0) }
    }

    /// The text-driven half of `bestSelectionIndex`, a pure static so the
    /// Shell default is testable against a typed field.
    static func typedSelectionIndex(
        in options: [ComposerOption],
        templateFilterQuery: String,
        projectWordIndex: Int?
    ) -> Int? {
        if let projectWordIndex {
            return projectWordIndex
        }
        // Nothing typed ranks the templates — a blank field, or only a
        // project/branch ("repo " + Return, BACKLOG 2026-10-20): the default
        // is Shell, regardless of pins, recents or the project's own default
        // template (see `restStateSelectionIndex`). `bestMatchIndex` returns
        // 0 for an empty query, which committed whatever led the list.
        if templateFilterQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return restStateSelectionIndex(in: options)
        }
        // Text that matches nothing is the same as no text: `bestMatchIndex`
        // signals "no match" by returning 0, which committed whatever led the
        // list ("repo xyz" + Return opened a leading Browser). A remainder
        // that is only a session name (`-n "x"`) lands here too; Shell is
        // still the right default.
        let hasMatch = options.contains {
            SessionComposerRanking.matchTier(title: $0.title, subtitle: $0.subtitle, query: templateFilterQuery) != nil
        }
        guard hasMatch else { return restStateSelectionIndex(in: options) }
        return SessionComposerRanking.bestMatchIndex(in: options, query: templateFilterQuery, title: { $0.title }, subtitle: { $0.subtitle })
    }

    /// The first word sits in the grammar's project slot (`repo cco -n
    /// "x"`), so while it is the only word and prefixes a project's name,
    /// that project's row takes the highlight — and with it the ghost,
    /// which previews the highlighted row's path. Beta.26 bug: "Code" tied
    /// the "Codex" template (both exact prefix), the template ranked first,
    /// its ghost path ("atlas-api > … > Codex") didn't start with "Code",
    /// so no ghost showed and the project was unreachable by typing.
    ///
    /// Skipped when the word also prefixes the current project's name:
    /// template rows already ghost "<current project> > …" then, so the
    /// name completes without moving the highlight off the templates.
    ///
    /// Also skipped when the word IS a listed template's name ("codex",
    /// any casing): Return on a project row opens a shell there, so a
    /// project like "codex-fork" must not take "codex" + Return away from
    /// the Codex template. A mere prefix ("Code" vs "Codex") still goes to
    /// the project.
    static func projectWordIndex(
        in options: [ComposerOption],
        projectIds: Set<UUID>,
        rawQuery: String,
        currentProjectName: String?
    ) -> Int? {
        guard !rawQuery.isEmpty, rawQuery.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        if let currentProjectName,
           currentProjectName.range(of: rawQuery, options: [.caseInsensitive, .anchored]) != nil {
            return nil
        }
        if options.contains(where: { $0.template != nil && $0.title.caseInsensitiveCompare(rawQuery) == .orderedSame }) {
            return nil
        }
        return options.firstIndex { option in
            projectIds.contains(option.id)
                && option.title.range(of: rawQuery, options: [.caseInsensitive, .anchored]) != nil
        }
    }

    private var reduceMotionEnabled: Bool {
        #if DEBUG
        if CaptureFixture.reduceMotion { return true }
        #endif
        return NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    // MARK: - Body

    var body: some View {
        let scheme: ColorScheme = NSColor(Color(nsColor: .windowBackgroundColor)).isLightColor ? .light : .dark

        // The card always takes its own height and grows downward from its
        // top edge, which `SessionComposerOverlay` pins at `fieldTopY`.
        // Shake-clearance wrapper: an 8pt clear inset on all four sides
        // (DESIGN.md §5 Layout Tokens — the nearest valid step above the
        // ±6pt shake amplitude) so the lateral translation has room.
        singleLineComposerCard
            .fixedSize(horizontal: false, vertical: true)
            .padding(Self.shakeClearance)
            .environment(\.colorScheme, scheme)
            .onAppear {
                resumeState.reset()
                composerStore.open(projectBinding: request.projectBinding, workspaceStore: store)
                // S5: the legend reads "↵ start" — seed the selection so
                // Return isn't a dead key on first open. The query is blank
                // here, so `bestSelectionIndex` selects Shell (the default is
                // always Shell, whatever pins/recents/project default lead).
                selectedIndex = bestSelectionIndex(in: flattenedOptions)
                // R14: open beat. `onAppear` doesn't refire on a fast
                // re-open of an already-mounted palette — see the matching
                // `onChange(focusSearchFieldTrigger)` below.
                witnessBeat = witnessBeat.next(.open)
                #if DEBUG
                runCaptureHooks()
                #endif
            }
            .onChange(of: isPresented) { presented in
                if !presented {
                    composerStore.cancel()
                    // Blocker 2 fix (Slice B review round 2): a pending
                    // debounced refresh for whatever project was typed must
                    // not land after the composer has already closed.
                    commandProjectRefreshTask?.cancel()
                }
            }
            .onDisappear {
                // The only reliable teardown hook for popover content — the
                // row hosting this popover can leave the hierarchy (project
                // removed, sidebar view-mode switch, `windowDidResignKey` /
                // `mouseExited` closing the popover) without
                // `onChange(of: isPresented)` ever firing, which otherwise
                // latches `SessionComposerStore.isOpen` true forever (B3).
                composerStore.cancel()
                commandProjectRefreshTask?.cancel()
            }
            // Round-4 review, Blocker: was `.onChange(of: query)`. `query`
            // is the TRIMMED search text, so a typed trailing space (the
            // exact keystroke that resolves an implied project — see
            // `effectiveCommandParse`'s doc comment on Blocker 2) leaves
            // `query` byte-identical while `flattenedOptions` swaps to a
            // wholly different list underneath the still-stale
            // `selectedIndex`. Neither the N5 clamp (`selectedProjectId`
            // doesn't change on that keystroke) nor the F3 clamp
            // (`commandProject?.id` doesn't change when the typed token is a
            // branch, not a project name) fires either — this is the only
            // trigger that subsumes every case, since `searchText` changes
            // on every keystroke `query` does plus every one it drops.
            .onChange(of: composerStore.searchText) { text in
                themePicker.sync(text: text, projectNames: store.projects.map(\.name))
                reselectBestMatch()
                // Typing hands the keyboard back to the field: the top match is
                // what Return runs again, and what the ghost shows.
                resumeState.reset()
            }
            .onChange(of: composerStore.selectedProjectId) { _ in
                // A blank field re-seeds the Shell default for the NEW
                // project (searchText is unchanged, so its handler never
                // fires); clamping alone would keep a stale in-range index
                // that can land on Browser in the new list.
                if composerStore.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    reselectBestMatch()
                    return
                }
                // N5: changing the project via the dropdown or a project row
                // changes `flattenedOptions.count` with `query` unchanged, so
                // the query-only clamp above never ran — `selectedOption`
                // fell back to `options.last` and the highlight silently
                // jumped to the bottom of the list.
                clampSelectedIndex()
            }
            .onChange(of: commandProject?.id) { _ in
                // F3 fix (round-2 review): `query` is the TRIMMED search
                // text, so the keystroke that arms the sticky chip (typing
                // the space after a project name) leaves `query` byte-
                // identical, which is why this block exists as its own
                // trigger rather than relying on a `query`-keyed one (round-4
                // review later added `.onChange(of: composerStore.searchText)`
                // above, which now also fires on that keystroke, but the
                // `commandProjectRefreshTask` debounce below still needs its
                // own trigger keyed off `commandProject?.id` specifically).
                // `selectedProjectId` doesn't change on that keystroke
                // either, so N5's clamp above didn't fire. But
                // `commandProject` flips `nil` -> resolved on exactly that
                // keystroke, and `flattenedOptions` swaps to the resolved
                // project's templates wholesale underneath the still-unclamped
                // `selectedIndex` — if the new list is shorter, `selectedOption`
                // fell through to `options.last` and Return committed the
                // wrong row. Same fix as N5, triggered off the thing that
                // actually changes the list at that moment.
                clampSelectedIndex()

                // Blocker 2 fix (Slice B review round 2): the worktree cache
                // only ever refreshed on project-DROPDOWN changes, initial
                // open, and the branch picker opening — never when a TYPED
                // `<project> > <branch>` command resolved a DIFFERENT
                // project than whatever the composer opened on, so a typed
                // branch could match a STALE cache entry under the wrong
                // project (see `SessionComposerStore.worktreesProjectId`'s
                // doc comment for the exact bug). Debounced 300ms, not fired
                // per keystroke — `commandProject` only flips when the
                // project TOKEN match itself changes, but a fast typist can
                // still flip it more than once before settling.
                commandProjectRefreshTask?.cancel()
                if let project = commandProject {
                    commandProjectRefreshTask = _Concurrency.Task {
                        try? await _Concurrency.Task.sleep(for: .milliseconds(300))
                        guard !_Concurrency.Task.isCancelled else { return }
                        await composerStore.refreshWorktrees(for: project.rootPath, projectId: project.id)
                    }
                } else {
                    // SF-2 fix (Slice B review round 3): this `else` was
                    // missing entirely — a typed project name resolving,
                    // then being erased (one backspace past the match) left
                    // the cache STRANDED on whatever `commandProject` the
                    // debounce above had just refreshed it to.
                    // `currentProject` falls back to `selectedProjectId`'s
                    // project the instant `commandProject` goes `nil`, but
                    // nothing re-synced `worktrees`/`isGitRepo`/
                    // `worktreesProjectId` to match — the chip fell back to
                    // the dropdown's project while the branch picker kept
                    // showing the just-typed project's worktrees underneath
                    // it (BL-1's outcome again, reached without ever typing
                    // a branch). Immediate, not debounced: there's no
                    // fast-typing burst to coalesce here — this is the one
                    // moment the resolved project just disappeared.
                    if let project = currentProject {
                        _Concurrency.Task { await composerStore.refreshWorktrees(for: project.rootPath, projectId: project.id) }
                    } else {
                        _Concurrency.Task { await composerStore.refreshWorktrees(for: nil, projectId: nil) }
                    }
                }
            }
            .onChange(of: composerStore.worktrees) { _ in
                // Round-6 review, Defect: `commandKnownBranchNames` reads
                // `composerStore.worktrees`, which lands async (300ms
                // debounce + git shell-out above) with `searchText`,
                // `selectedProjectId`, and `commandProject?.id` all
                // unchanged — none of the other triggers on this modifier
                // chain fire. When it lands, `effectiveCommandParse`
                // genuinely re-parses against a different branch list (a
                // token that WAS a resolved branch under the stale cache
                // can stop being one), so `flattenedOptions` can reshape
                // out from under a stale `selectedIndex` the same way a
                // keystroke does. `reselectBestMatch()`, not a bare clamp:
                // this is a real re-parse of record, same as the
                // `searchText` trigger above, not just a shorter list.
                reselectBestMatch()
            }
            .onChange(of: composerStore.focusSearchFieldTrigger) { triggered in
                // R8 (Phase 3 review round 2): mirrors the S5 seed in
                // `onAppear` for the "re-open while already installed" path
                // (F4) — `onAppear` doesn't reliably re-fire there (observed,
                // see F4's comment in
                // `WorkspaceViewContainer.presentComposerOverlay`), so a
                // `selectedIndex` left `nil` by a just-completed commit
                // (S1's reset) never gets re-seeded, and Return goes dead on
                // a fast re-present. `focusSearchFieldTrigger` is exactly
                // `open()`'s "already open" signal (S7) — unlike `isOpen`
                // itself, which SwiftUI's `.onChange` won't re-fire on since
                // it stays `true` across the whole re-open.
                guard triggered else { return }
                resumeState.reset()
                clampSelectedIndex()
                // R14: open beat, fast-re-open path — mirrors `onAppear`'s
                // seed above for the same reason (`onAppear` doesn't
                // reliably re-fire on a fast re-present).
                witnessBeat = witnessBeat.next(.open)
            }
    }

    #if DEBUG
    /// `GHOSTTIES_CAPTURE_COMPOSER_RESUME` / `_PROJECT_SEQUENCE`
    /// (`CaptureFixture`): reveal the Resume list the way ↓ does, and set
    /// the typed project the way typing its name and a space does. Once per
    /// launch each.
    private func runCaptureHooks() {
        if CaptureFixture.composerResumeOpen, CaptureFixture.claimHook("composerResume") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                _ = routeToResume(.down)
            }
        }
        if let sequence = CaptureFixture.composerProjectSequence, CaptureFixture.claimHook("composerProjectSequence") {
            for (index, name) in sequence.projectNames.enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + sequence.interval * Double(index + 1)) {
                    composerStore.searchText = name + " "
                }
            }
        }
    }
    #endif

    // MARK: - Vertical position

    /// The clear inset around the card (see `body`): the card's top edge
    /// sits this far below the palette's own top edge.
    static let shakeClearance: CGFloat = Space.s8

    /// The y, from the overlay's top, of the field card's top edge — the
    /// tuned fraction of `containerHeight`, clamped so the field plus the
    /// ↓ list at its full height (`resumeListHeight`) stays on screen
    /// (`ComposerVerticalAnchor`). Reads nothing that typing, the status
    /// strip, or opening the list changes, so the field never moves.
    static func fieldTopY(containerHeight: CGFloat, titlebarBand: CGFloat, defaults: UserDefaults) -> CGFloat {
        let fieldSize = ComposerSingleLineTuning.fieldSize(defaults: defaults)
        let fieldHeight = ComposerSingleLineTuning.lineHeight(fieldSize: fieldSize)
            + 2 * ComposerSingleLineTuning.verticalPadding(fieldSize: fieldSize)
        let ghostClearance = ComposerWitnessSetting.isEnabled(defaults: defaults)
            ? ComposerWitnessSize.size(defaults: defaults) + ComposerWitnessGap.gap(defaults: defaults)
            : 0
        return ComposerVerticalAnchor.fieldTopY(
            containerHeight: containerHeight,
            fraction: CGFloat(ComposerFieldTopFraction.fraction(defaults: defaults)),
            titlebarBand: titlebarBand,
            ghostClearance: ghostClearance,
            fieldHeight: fieldHeight,
            listHeight: resumeListHeight(titleSize: ComposerSingleLineTuning.rowSize(defaults: defaults)),
            bottomMargin: ComposerVerticalAnchor.defaultBottomMargin
        )
    }

    /// A5's ↓ list at the tallest it grows (`ComposerDownListView
    /// .maxHeight`: six rows under two headers), with its hairline and
    /// inset (`resumeSurface`).
    static func resumeListHeight(titleSize: CGFloat) -> CGFloat {
        1 + 2 * resumeListInset + ComposerDownListView.maxHeight(titleSize: titleSize)
    }

    /// The field row's height: the card with the list closed and no status
    /// strip.
    private var fieldRowHeight: CGFloat {
        newStyleFieldLineHeight + 2 * singleLineVerticalPadding
    }

    /// The ↓ list's height cap: its full height, or less in a window too
    /// short to hold that under the field (`ComposerDownListView
    /// .viewportHeight` then shows whole rows only). Measured from the
    /// list's real top edge, so a status strip above it counts.
    private var downListMaxHeight: CGFloat {
        let full = ComposerDownListView.maxHeight(titleSize: rowTitleSize)
        guard let fit = containerFit else { return full }
        let top = downListTopY ?? (fit.fieldTopY + fieldRowHeight + 1 + Self.resumeListInset)
        return min(full, ComposerVerticalAnchor.listHeightLimit(
            containerHeight: fit.size.height,
            listTopY: top,
            listInset: Self.resumeListInset,
            bottomMargin: ComposerVerticalAnchor.defaultBottomMargin
        ))
    }

    /// Where the Witness sits for this window (`ComposerWitnessSideways`).
    private var witnessPlacement: ComposerWitnessSideways.Placement {
        guard let fit = containerFit else { return .standing }
        return ComposerWitnessSideways.placement(
            fieldTopY: fit.fieldTopY,
            titlebarBand: fit.titlebarBand,
            containerWidth: fit.size.width,
            cardWidth: composerCardWidth,
            size: ComposerWitnessSize.size(defaults: tuningDefaults),
            gap: ComposerWitnessGap.gap(defaults: tuningDefaults)
        )
    }

    // MARK: - Resume surfaces

    private static let resumeRowCap = 5
    private static let resumeListInset: CGFloat = Space.s8

    /// A5's resting hint: the newest past session and a ↓ key cap. Only on
    /// an empty field with the list closed.
    @ViewBuilder
    private var resumeHint: some View {
        if resumeLayout == .list, !resumeState.isRevealed, composerStore.searchText.isEmpty,
           let newest = resumeRows.first {
            ComposerResumeHint(entry: newest, now: resumeNow)
        }
    }

    private var rowTitleSize: CGFloat {
        ComposerSingleLineTuning.rowSize(defaults: tuningDefaults)
    }

    @ViewBuilder
    private var resumeSurface: some View {
        switch resumeLayout {
        case .list:
            if resumeState.isRevealed {
                ComposerCardHairline()
                    .padding(.horizontal, Self.resumeListInset + Space.s4)
                downListView
                    .background(GeometryReader { geo in
                        let top = geo.frame(in: .named(ComposerContainerFit.coordinateSpace)).minY
                        Color.clear
                            .onAppear { downListTopY = top }
                            .onChange(of: top) { downListTopY = $0 }
                            .onDisappear { downListTopY = nil }
                    })
                    .padding(Self.resumeListInset)
            }
        case .columns:
            ComposerCardHairline()
                .padding(.horizontal, Self.resumeListInset + Space.s4)
            HStack(alignment: .top, spacing: 0) {
                startColumn
                    .padding(Self.resumeListInset)
                    .frame(maxWidth: .infinity, alignment: .top)
                ComposerCardHairline(vertical: true)
                resumeListView(isFocused: resumeState.isResumeColumnFocused)
                    .padding(Self.resumeListInset)
                    .frame(maxWidth: .infinity, alignment: .top)
            }
            .fixedSize(horizontal: false, vertical: true)
            ComposerCardHairline()
            ComposerKeyLegend(
                items: resumeState.isResumeColumnFocused
                    ? [("↩", "Resume"), ("←", "Start column"), ("esc", "Close")]
                    : [("↩", "Start"), ("→", "Resume column"), ("esc", "Close")]
            )
        }
    }

    private func resumeListView(isFocused: Bool) -> some View {
        ComposerResumeListView(
            rows: resumeRows,
            selectedID: resumeState.selection(in: resumeKeyboardRowIDs),
            isFocused: isFocused,
            hasHistory: !historyEntries.isEmpty,
            cap: Self.resumeRowCap,
            titleSize: rowTitleSize,
            now: resumeNow,
            onResume: { resumeSession($0) }
        )
    }

    /// A5's ↓ list: RESUME, TEMPLATES, PROJECTS, scrolling as one.
    private var downListView: some View {
        ComposerDownListView(
            rows: resumeRows,
            templates: downListTemplateOptions.map(templateRow),
            projects: downListProjectOptions.map(templateRow),
            expanded: resumeState.expandedSections,
            selectedID: resumeState.selection(in: resumeKeyboardRowIDs),
            hasHistory: !historyEntries.isEmpty,
            titleSize: rowTitleSize,
            maxHeight: downListMaxHeight,
            now: resumeNow,
            onResume: { resumeSession($0) },
            onShowMore: { showMore($0) }
        )
    }

    /// A4's left column: the options Return starts, highlighted while the
    /// start column holds the keyboard.
    private var startColumn: some View {
        let options = flattenedOptions
        let selected = selectedIndex.map { min(Int($0), max(options.count - 1, 0)) }
        let window = ComposerResumeRows.window(count: options.count, selected: selected, cap: Self.resumeRowCap)
        return VStack(alignment: .leading, spacing: 0) {
            ComposerResumeSectionHeader(
                systemImage: "plus",
                title: currentProject.map { "Start in \($0.name)" } ?? "Start"
            )
            ForEach(Array(window), id: \.self) { index in
                let option = options[index]
                ComposerListRow(
                    systemImage: option.leadingIcon ?? "sparkle",
                    title: option.title,
                    meta: Self.startRowMeta(option),
                    isSelected: !resumeState.isResumeColumnFocused && selected == index,
                    showsReturnGlyph: true,
                    titleSize: rowTitleSize,
                    action: { (option.clickAction ?? option.action)() }
                )
            }
        }
    }

    /// A start row's trailing meta: the template command's first word.
    private static func startRowMeta(_ option: ComposerOption) -> String? {
        option.template?.command.flatMap { $0.split(separator: " ").first.map(String.init) }
    }

    /// A5's TEMPLATES section: the template rows the composer already
    /// offers for the current project (pinned, recent, then the rest),
    /// filtered by the typed text. Each row's action is the option's own
    /// `commit(template:)`. A4 keeps its start column instead.
    private var downListTemplateOptions: [ComposerOption] {
        guard resumeLayout == .list else { return [] }
        return (lane1Options + lane2Options).filter { $0.template != nil }
    }

    /// A5's PROJECTS section: the composer's own project rows, filtered by
    /// the typed text. Return runs the option's own action (a Shell in that
    /// project); a click runs its `clickAction` (scope to the project).
    private var downListProjectOptions: [ComposerOption] {
        guard resumeLayout == .list else { return [] }
        return filteredProjectOptions + verbOptions
    }

    private func templateRow(_ option: ComposerOption) -> ComposerTemplateRow {
        ComposerTemplateRow(
            id: option.id,
            systemImage: option.leadingIcon ?? "sparkle",
            title: option.title,
            meta: Self.startRowMeta(option),
            action: option.clickAction ?? option.action,
            accessibilityLabel: ComposerVerb.all.first(where: { $0.optionId == option.id })?.accessibilityLabel
        )
    }

    // MARK: - Single-line field

    /// The one-line field (brief §1): SF Pro Text at the tuned size, reusing
    /// the ghost text field and `handle(_:)` event routing.
    /// `ghostFullPath` is blanked at rest (`query.isEmpty`) so
    /// `ComposerDescriptorGhostText` owns the rest-state hint text instead
    /// of the field's own placeholder ghost (which would otherwise always
    /// show the chevron path first, the thing Sean's rule forbids). Field
    /// text size, row size, and container width are live dials
    /// (`ComposerSingleLineTuning`).
    private var tuningDefaults: UserDefaults {
        tuningDefaultsForTesting ?? AppDefaults.store
    }

    private var newStyleFieldFontSize: CGFloat {
        ComposerSingleLineTuning.fieldSize(defaults: tuningDefaults)
    }

    private var newStyleFieldLineHeight: CGFloat {
        ComposerSingleLineTuning.lineHeight(fieldSize: ComposerSingleLineTuning.fieldSize(defaults: tuningDefaults))
    }

    private var newStyleFieldWidth: CGFloat {
        ComposerSingleLineTuning.width(defaults: tuningDefaults)
    }

    /// R18 fix: the width `newStyleField` actually renders its content at.
    /// `singleLineComposerCard` wraps the field in
    /// `singleLineHorizontalPadding` on each side and then re-frames the
    /// WHOLE padded stack back to `newStyleFieldWidth` (the card's own
    /// tuned width) so the card itself never grows past that value.
    /// Framing the field at the FULL `newStyleFieldWidth` on top of that
    /// padding made the padding spill outside the card instead of insetting
    /// the text. Subtracting both paddings here is the ONE inner-content
    /// width that makes the padded stack's ideal width exactly
    /// `newStyleFieldWidth` again.
    private var newStyleFieldRenderWidth: CGFloat {
        composerCardWidth - (2 * singleLineHorizontalPadding)
    }

    /// The card's width: the width dial, widened by a quarter for A4's two
    /// columns so a resume row's title and meta both fit, and to the theme
    /// grid's width while it shows (three full rows of cards).
    private var composerCardWidth: CGFloat {
        if themePicker.isGridShown { return ComposerThemeGrid.cardWidth(available: composerAvailableWidth) }
        return resumeLayout == .columns && !themePicker.isActive ? (newStyleFieldWidth * 1.25).rounded() : newStyleFieldWidth
    }

    private var newStyleField: some View {
        ZStack(alignment: .leading) {
            ComposerDescriptorGhostText(
                descriptors: ComposerDescriptorCycle.descriptors(
                    mostRecentProjectName: currentProject?.name,
                    ghostPlaceholderPath: ghostPlaceholder
                ),
                query: query,
                opacity: 0.65,
                reduceMotion: reduceMotionEnabled
            )
            .typeRamp(.title, tuned: newStyleFieldFontSize)
            .allowsHitTesting(false)
            .frame(width: newStyleFieldRenderWidth, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)

            ComposerGhostTextField(
                query: searchTextBinding,
                fontSize: newStyleFieldFontSize,
                fontWeight: .regular,
                rowHeight: newStyleFieldLineHeight,
                focusTrigger: $composerStore.focusSearchFieldTrigger,
                hasSelection: fieldHasSelection,
                ghostFullPath: downListGhost
                    ?? themePicker.ghostFullPath(typed: composerStore.searchText)
                    ?? (query.isEmpty ? "" : ghostFullPathForField),
                horizontalArrowClaim: fieldHorizontalArrowClaim
            ) { event in
                handle(event)
            }
            .accessibilityLabel(ComposerGhostTextField.accessibilityFieldLabel)
        }
        .frame(width: newStyleFieldRenderWidth, height: newStyleFieldLineHeight)
    }

    /// ← / → move the theme grid's selection; otherwise the A4 column
    /// switch, else the caret.
    private var fieldHorizontalArrowClaim: ComposerGhostTextField.HorizontalArrowClaim {
        if themePicker.claimsHorizontalArrows { return .both }
        guard resumeLayout == .columns, !themePicker.isActive else { return .none }
        return resumeState.isResumeColumnFocused ? .left : .rightAtEnd
    }

    /// The classic "no worktree found" message says "Use the create-branch
    /// suggestion above" — wrong here, where there is no results list.
    /// Swaps in `SessionComposerCopy.unresolvedBranchMessageForNewStyles`
    /// ONLY when we can confirm this IS that specific message
    /// (`typedBranchResolution` is `.unresolved` for the same token
    /// `writeError` was set from) — every OTHER `writeError` string (e.g.
    /// the "still checking branches" pending message) passes through
    /// `statusStripMessage` unchanged.
    private var newStyleStatusStripMessage: String? {
        if composerStore.writeError != nil,
           case .unresolved(let token) = typedBranchResolution {
            return SessionComposerCopy.unresolvedBranchMessageForNewStyles(token: token)
        }
        return statusStripMessage
    }

    /// Status strip: the one thing that stays loud (brief §1) — rendered
    /// only when non-nil, red, directly beneath the field.
    @ViewBuilder
    private var newStyleStatusStrip: some View {
        if let newStyleStatusStripMessage {
            Text(newStyleStatusStripMessage)
                .typeRamp(.heading, tuned: ComposerSingleLineTuning.rowSize(defaults: tuningDefaults))
                .foregroundStyle(Color(nsColor: .systemRed))
        }
    }

    // MARK: - Single-line style (spike)

    /// Round 12: container padding scales off the field-size dial —
    /// `ComposerSingleLineTuning.verticalPadding`/`horizontalPadding`'s doc
    /// comment has the exact ratio this preserves from the shipped 8pt/16pt
    /// constants.
    private var singleLineVerticalPadding: CGFloat {
        ComposerSingleLineTuning.verticalPadding(fieldSize: ComposerSingleLineTuning.fieldSize(defaults: tuningDefaults))
    }

    private var singleLineHorizontalPadding: CGFloat {
        ComposerSingleLineTuning.horizontalPadding(fieldSize: ComposerSingleLineTuning.fieldSize(defaults: tuningDefaults))
    }

    /// Session-7 brief: the single-line card's OWN corner-radius dial —
    /// independent of `cornerRadius`/`composerClipShape` above, which stay
    /// exactly as they were. See `ComposerSingleLineTuning.defaultCornerRadius`
    /// for the default.
    private var singleLineCornerRadius: CGFloat {
        ComposerSingleLineTuning.cornerRadius(defaults: tuningDefaults)
    }

    private var singleLineClipShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: singleLineCornerRadius, style: .continuous)
    }

    /// Pure function extracted from the overlay modifier below so it's
    /// directly testable without rendering (`ComposerSingleLineStyleTests
    /// .witnessOverlayYOffsetIsSizePlusGap`) — `ghostGap` is the tunable
    /// space between the Witness sprite's bottom edge and the card's top
    /// edge, so the overlay must rise an additional `ghostGap` points
    /// beyond the sprite's own height. Round 14: the sprite's height is
    /// itself now a dial (`ComposerWitnessSize`), so this takes `size`
    /// rather than a hardcoded 24 — otherwise the gap would silently
    /// shrink or grow as Sean tunes the sprite bigger or smaller.
    static func witnessOverlayYOffset(size: CGFloat, ghostGap: CGFloat) -> CGFloat {
        -(size + ghostGap)
    }

    /// Current card chrome exactly as DESIGN.md §4 specifies
    /// (`.regularMaterial` + `windowBackgroundColor` blend, 12pt continuous
    /// radius, stroke, shadow tokens), sized to the field row only — no
    /// results list ever (brief §3). Reuses `singleLineClipShape` and the
    /// classic card's shadow tokens rather than re-deriving them. Round 12:
    /// width/padding are now dial-driven (see the two properties above and
    /// `newStyleFieldWidth`'s `.singleLine` case), and the whole chrome
    /// layer branches on `ComposerSingleLineTreatment` — `.material` is
    /// this same background/clip/stroke, byte-identical; `.glass` swaps in
    /// `NSGlassEffectView` (via `ComposerLiquidGlassBackground`) on macOS
    /// 26+ only, falling back to `.material` below that (never raising the
    /// macOS 13 floor for a fork feature, per
    /// `decision_align-to-upstream-degrade-gracefully`).
    private var singleLineComposerCard: some View {
        let backgroundColor = Color(nsColor: .windowBackgroundColor)
        let content = VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: Space.s8) {
                newStyleField
                    .overlay(alignment: .trailing) { resumeHint }
                if themePicker.isChipsShown {
                    ComposerThemeChips(model: themePicker, onCommit: dismissComposer)
                } else if !themePicker.isActive {
                    newStyleStatusStrip
                }
            }
            .padding(.vertical, singleLineVerticalPadding)
            .padding(.horizontal, singleLineHorizontalPadding)
            if themePicker.isGridShown {
                ComposerThemeGrid(
                    model: themePicker, width: composerCardWidth, onCommit: dismissComposer
                )
                .transition(.composerRevealDown)
            } else if !themePicker.isActive {
                resumeSurface
            }
        }
        .frame(width: composerCardWidth)
        // C2's expand (the grid grows down from the field); none under
        // Reduce Motion.
        .animation(
            reduceMotionEnabled ? nil : .timingCurve(0.2, 0.8, 0.2, 1, duration: 0.22),
            value: themePicker.isGridShown
        )

        let materialBackground = content
            .background(
                ZStack {
                    Rectangle().fill(.regularMaterial)
                    Rectangle().fill(backgroundColor).blendMode(.color)
                }
                .compositingGroup()
            )
            .clipShape(singleLineClipShape)
            .overlay(
                singleLineClipShape
                    .stroke(Color(nsColor: .tertiaryLabelColor).opacity(0.75))
            )

        return Group {
            #if compiler(>=6.2)
            if ComposerSingleLineBackgroundChoice.resolve(
                treatment: ComposerSingleLineTreatment.current(defaults: tuningDefaults),
                glassAvailable: isGlassTreatmentAvailable
            ) == .glass, #available(macOS 26.0, *) {
                content
                    .background(
                        ComposerLiquidGlassBackground(
                            cornerRadius: singleLineCornerRadius,
                            tintColor: ComposerSingleLineGlassTint.current(defaults: tuningDefaults).nsColor
                        )
                    )
                    .clipShape(singleLineClipShape)
            } else {
                materialBackground
            }
            #else
            materialBackground
            #endif
        }
        .shadow(
            color: .black.opacity(ComposerSingleLineShadowDials.opacity()),
            radius: ComposerSingleLineShadowDials.radius(),
            y: ComposerSingleLineShadowDials.yOffset()
        )
        .modifier(ShakeEffect(animatableData: shakeTrigger))
        // R14: AFTER `ShakeEffect` so the card's own no-match shake never
        // stacks a second shake onto the Witness (plan §1). Unclipped
        // because the glass/material `.clipShape` above only wraps `Group`
        // content, and `body`'s own `.padding(8)` doesn't clip either — see
        // `r14-witness-plan.md` §1 for the full unclipped-overlay reasoning.
        .overlay(alignment: .topLeading) {
            if showsWitness {
                ComposerWitnessView(
                    identity: witnessIdentity,
                    beatTrigger: witnessBeat,
                    reduceMotion: reduceMotionEnabled,
                    size: ComposerWitnessSize.size(defaults: tuningDefaults),
                    floatAmplitude: ComposerWitnessFloatAmplitude.amplitude(defaults: tuningDefaults),
                    floatHorizontalAmplitude: ComposerWitnessFloatHorizontal.amplitude(defaults: tuningDefaults),
                    floatPeriod: ComposerWitnessFloatPeriod.period(defaults: tuningDefaults),
                    opacity: ComposerWitnessOpacity.opacity(defaults: tuningDefaults),
                    beatSpeed: ComposerWitnessBeatSpeed.speed(defaults: tuningDefaults),
                    glowRadius: ComposerWitnessGlowRadius.radius(defaults: tuningDefaults),
                    glowStrength: ComposerWitnessGlowStrength.strength(defaults: tuningDefaults),
                    // Short windows: it lies beside the field instead; the
                    // offset below stays its standing spot.
                    isLying: witnessPlacement != .standing,
                    lyingTravel: ComposerWitnessSideways.travel(
                        horizontalPadding: singleLineHorizontalPadding,
                        fieldHeight: fieldRowHeight,
                        size: ComposerWitnessSize.size(defaults: tuningDefaults),
                        gap: ComposerWitnessGap.gap(defaults: tuningDefaults)
                    )
                )
                // R18 fix: was a hardcoded 20 — now the SAME
                // `singleLineHorizontalPadding` value the field's own text
                // is inset by (`newStyleFieldRenderWidth`'s doc comment),
                // so the ghost's leading edge lines up with the typed
                // text's leading edge instead of sitting ~10pt off it.
                // Session-7 brief: `y: -24` was flush against the sprite's
                // own bottom edge — `ComposerWitnessGap` adds the tunable
                // gap on top of the sprite's own (now dial-driven) height.
                // Both rounded to whole points so the sprite's cells land
                // on the pixel grid (the padding scales with field size).
                .offset(
                    x: singleLineHorizontalPadding.rounded(),
                    y: Self.witnessOverlayYOffset(
                        size: ComposerWitnessSize.size(defaults: tuningDefaults),
                        ghostGap: ComposerWitnessGap.gap(defaults: tuningDefaults)
                    ).rounded()
                )
                // No room above or beside the card: gone, never clipped.
                .opacity(witnessPlacement == .hidden ? 0 : 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }

    // MARK: - Actions

    /// Clamp `selectedIndex` into range rather than nil-ing out — the old
    /// logic only reset when the index was exactly 0, so a stale index from
    /// a shrunk list (e.g. RECENT reordering after a commit) survived a
    /// query or project change untouched. Shared by the `query` and
    /// `selectedProjectId` triggers (N5) — either can change
    /// `flattenedOptions.count`.
    private func clampSelectedIndex() {
        let options = flattenedOptions
        guard !options.isEmpty else {
            selectedIndex = nil
            return
        }
        if let current = selectedIndex {
            if current >= UInt(options.count) {
                selectedIndex = UInt(options.count - 1)
            }
        } else {
            selectedIndex = bestSelectionIndex(in: options)
        }
    }

    /// D1: query-driven reselection, distinct from `clampSelectedIndex`
    /// above. `clampSelectedIndex` deliberately PRESERVES a still-valid
    /// index (N5's fix, for the `selectedProjectId` trigger, where the list
    /// changing shape shouldn't discard a user's manual arrow selection).
    /// A query keystroke is different: every keystroke re-ranks the whole
    /// list, so the top match needs to be reselected live even when the old
    /// index is still in bounds — that's the D1 bug itself (a stale index-0
    /// silently stayed valid while the query changed underneath it).
    private func reselectBestMatch() {
        let options = flattenedOptions
        guard !options.isEmpty else {
            selectedIndex = nil
            return
        }
        selectedIndex = bestSelectionIndex(in: options)
    }

    private func commit(template: AgentTemplate) {
        // Blocker 2 fix (Slice B review round 1): reject an unresolvable
        // typed branch loudly, checked FIRST and before touching ANY of
        // this function's other state — see `typedBranchResolution`'s doc
        // comment for why silently falling through to the picker's last
        // pick is exactly the bug this closes. `selectedIndex` is
        // deliberately left alone here (unlike the N4 failed-precommit path
        // below) — the row that triggered this was never actually about to
        // commit into the wrong project or session; only the branch
        // segment is broken, and the user is still mid-typing it.
        // SF-1 fix (Slice B review round 3): `.pending` used to fall
        // through this guard entirely — it wasn't in the switch — so
        // `selectedIndex = nil` and the `selectedProjectId` write below both
        // ran before the LATER switch (line ~1349) finally rejected it,
        // silently repointing the dropdown at a project the user never
        // selected before the commit failed. `.pending` gets the exact same
        // treatment as `.unresolved` here: rejected first, before touching
        // ANY of this function's other state — matching this guard's own
        // doc comment below, which already promised that for every
        // unresolvable typed-branch case.
        switch typedBranchResolution {
        case .unresolved(let token):
            composerStore.rejectUnresolvedBranch(token: token)
            // R14: unknown-branch beat, fired at THIS call site (not
            // `onChange(writeError)` — a second Enter on the same
            // unresolved token would write the same string and never fire
            // `onChange` again). `.pending` (below) doesn't count.
            witnessBeat = witnessBeat.next(.unknownBranch)
            return
        case .pending:
            composerStore.rejectUnresolvedBranch(message: "Still checking branches for this project — try again in a moment.")
            return
        case .notTyped, .resolved, .isDefaultBranch:
            break
        }

        selectedIndex = nil

        // BLOCKER fix (command grammar slice 1): a resolved command project
        // must win over whatever `selectedProjectId` still reads, for EVERY
        // row that reaches `commit(template:)` — not just the synthesized
        // Run row. Before this, `precommit` resolved the write target from
        // `composerStore.selectedProjectId`, which typing a command never
        // changes (see `currentProject`), so a `.exactPrefix` template row
        // auto-selected under a command like `ghostties codex` would
        // commit into whatever project the dropdown was still showing.
        // Setting `selectedProjectId` directly here, rather than via
        // `selectProject(_:)`, is deliberate: `selectProject` also clears
        // `searchText`, which would blank the command mid-commit.
        composerStore.selectedProjectId = SessionComposerCommandParser.resolveCommitProjectId(
            commandProjectId: commandProject?.id,
            selectedProjectId: composerStore.selectedProjectId
        )

        // B3: same precedence for the branch segment — a typed branch
        // (`> main > cco`) wins over whatever the branch chip's picker
        // currently has selected, for every row that reaches this
        // function. `precommit` reads `selectedWorktreePath` directly (it
        // has no view-layer access to resolve `typedWorktreePath` itself —
        // that lookup needs `composerStore.worktrees`, which this view
        // already has via `@ObservedObject`).
        //
        // Blocker 2: routed through the STRICT commit-time resolver, not
        // the plain-optional `resolveCommitWorktreePath` the picker's
        // "already shown" comparisons still use — `.unresolved` AND
        // `.pending` (SF-1 fix, Slice B review round 3) are both already
        // handled by the early-return guard above, so `.success` is the
        // only case this switch can reach; the `.failure` arm exists only
        // so this stays exhaustive and safe if that invariant ever breaks.
        switch SessionComposerCommandParser.resolveCommitWorktreePathForCommit(
            typedBranch: typedBranchResolution,
            selectedWorktreePath: composerStore.selectedWorktreePath
        ) {
        case .success(let path):
            composerStore.selectedWorktreePath = path
        case .failure(let error):
            composerStore.rejectUnresolvedBranch(message: error.message)
            selectedIndex = bestSelectionIndex(in: flattenedOptions)
            return
        }

        // F1 (Phase 3 review): capture the target project BEFORE precommit
        // runs — `.locked`'s enforced project can differ from whatever
        // `selectedProjectId` reads after `precommit` records the recent
        // pair and closes the store, and this notification exists
        // specifically to auto-expand the project the session actually
        // landed in.
        let targetProject = currentProject

        // N1: `precommit` is synchronous — it validates, records the
        // recent pair, and dispatches the actual session spawn from a
        // detached `Task` it does not wait on. Dismissing here, on that
        // synchronous result, is what keeps the popover from lingering
        // over the newly-created session while `createQuickSession`
        // resolves the binary path (a 3s-timeout shell-out).
        let success = composerStore.precommit(template: template, coordinator: coordinator, workspaceStore: store)
        if success {
            // R14: launch beat, before `isPresented = false` — the fade/
            // removal that follows truncates the lift, but the beat itself
            // must fire while the Witness is still mounted.
            witnessBeat = witnessBeat.next(.launch)
            isPresented = false
            // F1: without this, a session created via the composer into a
            // collapsed project spawns with no visible sidebar row — see
            // `WorkspaceLayout.workspaceDidCreateSessionInProject`.
            if let targetProject {
                NotificationCenter.default.post(
                    name: .workspaceDidCreateSessionInProject,
                    object: coordinator.containerView?.window,
                    userInfo: ["projectId": targetProject.id]
                )
            }
        } else {
            // N4: precommit failed — the composer stays open with
            // `writeError` showing. `selectedIndex` was just nil'd above,
            // so Return is dead until the user types or arrows; re-seed the
            // best match (D1) so Return works again immediately.
            selectedIndex = bestSelectionIndex(in: flattenedOptions)
        }
    }

    /// Return on a PROJECTS row: a Shell session in THAT project, at its
    /// root. Not routed through `commit(template:)` — that resolves the
    /// target from the typed command (`commandProject`) and validates the
    /// typed branch, and neither belongs to the highlighted project: a
    /// query like "ghostties web" parses "ghostties" as the command
    /// project while the row being committed is "ghostties web".
    /// `precommit(atRootOf:)` targets the project and ignores the branch
    /// pick, even for the current project — the row says the project, so
    /// the shell starts at its root — without writing the composer's
    /// selected project or branch, so a failed commit leaves them as they
    /// were.
    ///
    /// Double-fire: `selectedIndex = nil` first (N1/F1, same as every
    /// other row action), and `precommit`'s own `guard isOpen` rejects a
    /// second same-keystroke call after the first one closes the store.
    private func commitShell(in project: Project) {
        selectedIndex = nil
        let success = composerStore.precommit(
            template: .shell, coordinator: coordinator, workspaceStore: store, atRootOf: project
        )
        if success {
            witnessBeat = witnessBeat.next(.launch)
            isPresented = false
            NotificationCenter.default.post(
                name: .workspaceDidCreateSessionInProject,
                object: coordinator.containerView?.window,
                userInfo: ["projectId": project.id]
            )
        } else {
            selectedIndex = bestSelectionIndex(in: flattenedOptions)
        }
    }

    /// Return and ⌥+Return are identical: both start the session, which
    /// already reveals/focuses it (`SessionCoordinator.createSession` makes
    /// the new surface "the sole occupant of the terminal area"), then
    /// close the composer like any other commit. An earlier version of this
    /// file invented a "commit but keep composer open" meaning for ⌥+Return
    /// that contradicted the plan's own legend (`↵ start · ⌥↵ start +
    /// reveal · esc cancel`) — deleted, not kept as a fallback.
    private func handle(_ event: ComposerGhostTextField.KeyboardEvent) {
        // The theme picker owns the keys while the text is `theme …`.
        if themePicker.isActive, handleTheme(event) { return }

        // `browser <target>` + Return opens a standalone browser.
        if event.isSubmit,
           case .open(let argument) = ComposerBrowserCommand.parse(
               composerStore.searchText, projectNames: store.projects.map(\.name)
           ) {
            commitBrowser(argument: argument)
            return
        }

        // Resume keys first (↓ reveals the list, Return on a resume row
        // resumes it); anything the resume state passes through falls to
        // the start handling below, unchanged.
        if let key = ComposerResumeState.Key(event), routeToResume(key) { return }

        switch event {
        case .exit:
            dismissComposer()

        case .submit:
            selectedOption?.action()

        case .submitNoMatch:
            triggerNoMatchFeedback()

        case .move(.up):
            if flattenedOptions.isEmpty { break }
            let current = selectedIndex ?? UInt(flattenedOptions.count)
            selectedIndex = (current == 0) ? UInt(flattenedOptions.count - 1) : current - 1

        case .move(.down):
            if flattenedOptions.isEmpty { break }
            let current = selectedIndex ?? UInt.max
            selectedIndex = (current >= UInt(flattenedOptions.count - 1)) ? 0 : current + 1

        // Model A rebuild: there is no chip to focus with left-arrow (D5's
        // dead-code note about `NSTextView.moveLeft:` applied to the
        // now-deleted chip specifically), and no `.backspaceAtStart` event
        // either — the field has no non-editable segment for backspace to
        // pop back to text, so ordinary `NSTextField` backspace already
        // does the right thing on every macOS version with no handler
        // needed here at all.
        case .move:
            break

        case .acceptedGhost:
            witnessBeat = witnessBeat.next(.tabAccept)
        }
    }

    /// `browser [target]` + Return: a standalone full-canvas browser in the
    /// current project (else the first), blank or at the resolved target.
    /// Relative paths resolve against that project's folder. A target that
    /// resolves to nothing shakes the field instead of opening.
    private func commitBrowser(argument: String?) {
        // Same double-Return guard as `commitShell(in:)`: no highlighted row
        // survives the first Return.
        selectedIndex = nil
        guard let project = currentProject ?? store.projects.first else {
            triggerNoMatchFeedback()
            return
        }
        let target: BrowserControl.Target?
        do {
            target = try ComposerBrowserCommand.target(argument: argument, directory: project.rootPath)
        } catch {
            triggerNoMatchFeedback()
            return
        }
        let opened = openBrowserForTesting?(project, target) ?? coordinator.openComposerBrowser(in: project, target: target)
        guard opened else {
            selectedIndex = bestSelectionIndex(in: flattenedOptions)
            triggerNoMatchFeedback()
            return
        }
        witnessBeat = witnessBeat.next(.launch)
        composerStore.searchText = ""
        dismissComposer()
    }

    /// Theme mode: arrows move (and preview), Return stores the pick and
    /// closes (on the All themes tile it opens All themes in place), Esc
    /// reverts: from All themes back to the grid, from the grid out of
    /// theme mode with the composer open. False for keys it leaves to
    /// `handle(_:)` (Tab's ghost-accept beat).
    private func handleTheme(_ event: ComposerGhostTextField.KeyboardEvent) -> Bool {
        switch event {
        case .exit:
            if themePicker.isBrowsing {
                let hadQuery = !themePicker.query.isEmpty
                themePicker.closeBrowse()
                if hadQuery { composerStore.searchText = ComposerThemeCommand.word + " " }
            } else {
                themePicker.reset()
                composerStore.searchText = ""
            }
        case .submit, .submitNoMatch:
            switch themePicker.activate() {
            case .committed: dismissComposer()
            case .openedBrowse: break
            case .none: triggerNoMatchFeedback()
            }
        case .move(let direction):
            _ = themePicker.move(direction, columns: ComposerThemeGrid.columns(cardWidth: composerCardWidth))
        case .acceptedGhost:
            return false
        }
        return true
    }

    // MARK: - Resume

    private var resumeLayout: ComposerResumeLayout {
        ComposerResumeLayout.current(defaults: tuningDefaults)
    }

    private var resumeNow: Date { nowForTesting ?? .now }

    /// Every past session — the set the sidebar's History row stood for —
    /// built the way the history browser builds it.
    private var historyEntries: [HistoryEntry] {
        let sections = SidebarSessionSections.make(
            sessions: store.sessions,
            statuses: store.globalStatuses,
            sessionIdsStartedThisLaunch: coordinator.sessionIdsStartedThisLaunch
        )
        return HistoryEntry.entries(from: sections, projects: store.projects)
    }

    private var resumeRows: [HistoryEntry] {
        ComposerResumeRows.rows(entries: historyEntries, query: composerStore.searchText)
    }

    /// The rows ↓/↑ walk: A5's resume rows, template rows, then project
    /// rows; A4's resume column alone.
    private var resumeKeyboardRowIDs: [UUID] {
        guard resumeLayout == .list else { return resumeRows.map(\.id) }
        return ComposerDownList.keyboardIDs(ComposerDownList.items(
            resume: resumeRows.map(\.id),
            templates: downListTemplateOptions.map(\.id),
            projects: downListProjectOptions.map(\.id),
            expanded: resumeState.expandedSections
        ))
    }

    /// "Show N more" (Return or click): expands the section in place and
    /// highlights the first row it revealed.
    private func showMore(_ section: ComposerDownList.Section) {
        let ids: [UUID]
        switch section {
        case .resume: ids = resumeRows.map(\.id)
        case .templates: ids = downListTemplateOptions.map(\.id)
        case .projects: ids = downListProjectOptions.map(\.id)
        }
        resumeState.expand(section, selecting: ComposerDownList.firstRevealed(in: ids))
    }

    /// Feeds one key to the resume state. `true` when it took the key.
    /// Return on a template row runs that option's own start action; on a
    /// project row, the option's own action, which opens a Shell there.
    private func routeToResume(_ key: ComposerResumeState.Key) -> Bool {
        switch resumeState.handle(key, layout: resumeLayout, rowIDs: resumeKeyboardRowIDs) {
        case .passThrough:
            return false
        case .handled:
            return true
        case .resume(let id):
            if let section = ComposerDownList.showMoreSection(for: id) {
                showMore(section)
            } else if let template = downListTemplateOptions.first(where: { $0.id == id }) {
                template.action()
            } else if let project = downListProjectOptions.first(where: { $0.id == id }) {
                resumeState.reset()
                project.action()
            } else {
                resumeSession(id)
            }
            return true
        }
    }

    /// The existing relaunch flow (`SessionCoordinator.resumeFromHistory`,
    /// via `HistoryActions`), the same one the history browser resumes
    /// through. The composer closes first so the relaunched session takes
    /// focus after it.
    private func resumeSession(_ id: UUID) {
        let actions = HistoryActions.make(store: store, coordinator: coordinator, relaunch: resumeRelaunchForTesting)
        resumeState.reset()
        isPresented = false
        actions.resume(id)
    }

    /// Return is live whenever whichever list owns the keyboard has a row.
    private var fieldHasSelection: Bool {
        if themePicker.isActive { return themePicker.hasSelection }
        if resumeState.ownsKeyboard {
            return resumeState.selection(in: resumeKeyboardRowIDs) != nil
        }
        return selectedOption != nil
    }

    /// Esc dismisses the composer. Guarded against a same-turn double-fire,
    /// the same pattern as `isHandlingNoMatchFeedback` below.
    private func dismissComposer() {
        guard !isHandlingExitCommand else { return }
        isHandlingExitCommand = true
        DispatchQueue.main.async { isHandlingExitCommand = false }
        isPresented = false
    }

    /// Enter with no row highlighted (empty results, or a dead-key press
    /// before selection is seeded) used to be a silent no-op. 3 cycles /
    /// 6pt over 0.25s via `ShakeEffect`; under reduce-motion, a 400ms red
    /// border pulse instead.
    private func triggerNoMatchFeedback() {
        guard !isHandlingNoMatchFeedback else { return }
        isHandlingNoMatchFeedback = true
        DispatchQueue.main.async { isHandlingNoMatchFeedback = false }

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            showNoMatchBorder = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                showNoMatchBorder = false
            }
        } else {
            withAnimation(.linear(duration: 0.25)) {
                shakeTrigger += 1
            }
        }
    }
}

/// Standard sine-wave shake: `amount` pt of lateral travel, `shakesPerUnit`
/// full cycles per unit of `animatableData`. Driving `animatableData` by +1
/// with a 0.25s linear animation and `shakesPerUnit = 3` produces exactly
/// 3 cycles / 6pt / 0.25s (the no-match Enter spec) — SwiftUI interpolates
/// `animatableData` continuously across the animation's duration, and one
/// unit of `animatableData` sweeps the sine through `shakesPerUnit` full
/// periods (argument spans `2π · shakesPerUnit`).
private struct ShakeEffect: GeometryEffect {
    var animatableData: CGFloat
    var amount: CGFloat = 6
    var shakesPerUnit: CGFloat = 3

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(
            translationX: amount * sin(animatableData * 2 * .pi * shakesPerUnit),
            y: 0
        ))
    }
}

// MARK: - ComposerOption

/// Analog of `CommandOption` with an INJECTABLE id (derived from the
/// underlying template/project id), fixing the churn `CommandOption.id =
/// UUID()` causes on every keystroke recompute.
///
/// `template`/`templateGroup` are non-nil only for options backed by a
/// template; project options and other rows carry neither.
struct ComposerOption: Identifiable, Hashable {
    /// Trailing meta rendered on the right edge of a composer row (Composer
    /// UI 11, Step 2, board `V02Quieted222.dc.html`): a pin glyph for a
    /// pinned template, or the literal string `recent` for a non-pinned
    /// recent — never a timestamp (`lastUsedAt` was cut, G-F18).
    enum TrailingMeta: Equatable {
        case pinned
        case recent
    }

    let id: UUID
    let title: String
    let subtitle: String?
    let leadingIcon: String?
    let action: () -> Void
    let template: AgentTemplate?
    let templateGroup: SessionTemplateResolver.Group?
    let trailingMeta: TrailingMeta?
    /// What a pointer click runs instead of `action` (Return), when the
    /// two differ. Only project rows set it: Return opens a shell there,
    /// a click scopes the composer to the project.
    let clickAction: (() -> Void)?

    init(
        id: UUID,
        title: String,
        subtitle: String?,
        leadingIcon: String?,
        action: @escaping () -> Void,
        template: AgentTemplate? = nil,
        templateGroup: SessionTemplateResolver.Group? = nil,
        trailingMeta: TrailingMeta? = nil,
        clickAction: (() -> Void)? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.leadingIcon = leadingIcon
        self.action = action
        self.template = template
        self.templateGroup = templateGroup
        self.trailingMeta = trailingMeta
        self.clickAction = clickAction
    }

    /// Returns a copy with `trailingMeta` replaced — every other field
    /// (including `id`, so `==`/`hash` are unaffected) untouched. Used by
    /// the pinned/recent lane builders to tag an otherwise-identical option
    /// after the fact rather than threading a meta parameter through every
    /// `makeOption` call site.
    func withTrailingMeta(_ meta: TrailingMeta?) -> ComposerOption {
        ComposerOption(
            id: id,
            title: title,
            subtitle: subtitle,
            leadingIcon: leadingIcon,
            action: action,
            template: template,
            templateGroup: templateGroup,
            trailingMeta: meta,
            clickAction: clickAction
        )
    }

    static func == (lhs: ComposerOption, rhs: ComposerOption) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
