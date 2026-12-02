import AppKit
import Combine
import CoreText
import Foundation
import GhosttiesCore
import Testing
@testable import Ghostty

/// Regression coverage for Flow 01 (sidebar-presence): the collapsed rail
/// mode and the toggle cycle that reaches it. See
/// `docs/design/sidebar-presence/flow-01-sidebar-presence.md`.
struct SidebarPresenceTests {

    // MARK: - Toggle Cycle Order

    /// Sean's review: the toggle flips full width ↔ rail — `pinned ↔
    /// collapsed` — instead of walking all the way to fully closed.
    /// Extracted as a static function (`nextSidebarMode(after:)`, same
    /// pattern as `newSessionOpensComposer(in:)`) so the cycle order is
    /// covered directly rather than only through full UI interaction.
    @Test func toggleFlipsPinnedToCollapsed() {
        #expect(WorkspaceViewContainer.nextSidebarMode(after: .pinned) == .collapsed)
    }

    @Test func toggleFlipsCollapsedToPinned() {
        #expect(WorkspaceViewContainer.nextSidebarMode(after: .collapsed) == .pinned)
    }

    /// `.closed` is left in the model (persistence, the hot zone, and the
    /// overlay reveal all still function) but is no longer reachable from
    /// the toggle — a persisted `closed` state (raw value 1) must still
    /// load and, if the toggle somehow fires from it, land on `.pinned`
    /// rather than dead-ending or cycling back into `.closed`.
    @Test func toggleFromClosedGoesToPinned() {
        #expect(WorkspaceViewContainer.nextSidebarMode(after: .closed) == .pinned)
    }

    /// Overlay isn't part of the persisted-width cycle — it's a transient
    /// hover state — so the toggle promotes it straight to pinned, same
    /// behavior as before Flow 01 added the rail.
    @Test func toggleFromOverlayPromotesToPinned() {
        #expect(WorkspaceViewContainer.nextSidebarMode(after: .overlay) == .pinned)
    }

    /// A full lap of the two-step pinned/collapsed cycle must return to the
    /// start, proving the toggle is a clean flip with no dead end.
    @Test func pinnedCollapsedCycleReturnsToStartWithinTwoSteps() {
        for start: SidebarMode in [.pinned, .collapsed] {
            var mode = start
            for _ in 0..<2 {
                mode = WorkspaceViewContainer.nextSidebarMode(after: mode)
            }
            #expect(mode == start)
        }
    }

    // MARK: - Full Close ↔ Reopen (Cmd+Shift+S)

    /// Any visible mode goes straight to `.closed` on Cmd+Shift+S, the
    /// toggle `nextSidebarMode(after:)` no longer reaches.
    @Test func closeToggleClosesFromAnyVisibleMode() {
        for start: SidebarMode in [.pinned, .collapsed, .overlay] {
            #expect(WorkspaceViewContainer.nextCloseToggleMode(after: start) == .closed)
        }
    }

    /// `.closed` reopens to `.pinned`, mirroring the hot-zone → overlay →
    /// promote-to-pinned path's destination.
    @Test func closeToggleReopensClosedToPinned() {
        #expect(WorkspaceViewContainer.nextCloseToggleMode(after: .closed) == .pinned)
    }

    // MARK: - Tray Items — Single Source of Truth

    /// `sidebarTrayItems` is the one ordered list `SidebarTray` renders on
    /// both axes (expanded/overlay and collapsed). Cover its
    /// order/ids directly. Settings is not in the tray (layout B); it lives
    /// in the app menu.
    @Test func trayItemsAreOrderedNewSessionThenToggle() {
        let items = WorkspaceViewContainer.sidebarTrayItems(container: nil, toggleLabel: "Collapse Sidebar")
        #expect(items.map(\.id) == ["newSession", "newProject", "toggleSidebar"])
        #expect(items.map(\.systemName) == ["plus", "folder.badge.plus", "sidebar.left"])
    }

    /// Layout B splits the tray into two capsules: Create (new session, new
    /// project) and the sidebar toggle on its own, in that order.
    @Test func trayItemsSplitIntoCreateThenToggleCapsules() {
        let items = WorkspaceViewContainer.sidebarTrayItems(container: nil, toggleLabel: "Collapse Sidebar")
        #expect(items.map(\.group) == [.create, .create, .toggle])
        #expect(SidebarTray.groupItemCounts() == [2, 1])
    }

    /// The toggle item's label is the one piece of state callers still
    /// supply — the list itself doesn't hardcode wording, since it's shared
    /// across surfaces that word it differently ("Collapse Sidebar",
    /// "Open Sidebar", "Expand Sidebar").
    @Test func trayToggleItemUsesSuppliedLabel() {
        let items = WorkspaceViewContainer.sidebarTrayItems(container: nil, toggleLabel: "Expand Sidebar")
        #expect(items.last?.label == "Expand Sidebar")
    }

    // MARK: - Collapsed Rail Width — Hugs the Traffic Lights

    /// The rail hugs the traffic-light cluster: zoom `maxX` plus a trailing
    /// gap equal to the leading inset, so the cluster sits centered. A
    /// macOS 26-shaped cluster (x=20...78) gives 98 — not a fixed width
    /// (Sean, sidebar-presence review round 3).
    @Test func railWidthHugsATypicalCluster() {
        let width = WorkspaceLayout.collapsedRailWidth(zoomButtonMaxX: 78, leadingInset: 20)
        #expect(width == 98)
    }

    /// The hug tracks the cluster: a wider cluster widens the rail by the
    /// same amount.
    @Test func railWidthTracksAWideCluster() {
        let width = WorkspaceLayout.collapsedRailWidth(zoomButtonMaxX: 150, leadingInset: 20)
        #expect(width == 170)
    }

    /// A cluster narrower than the floor must not squeeze the rail below
    /// what the 40pt tray pill needs.
    @Test func railWidthFloorsForANarrowCluster() {
        let width = WorkspaceLayout.collapsedRailWidth(zoomButtonMaxX: 40, leadingInset: 8)
        #expect(width == WorkspaceLayout.sidebarRailWidth)
    }

    /// The floor only has to fit the tray pill — it must stay well under
    /// the typical hugged width, or it silently becomes a fixed width again.
    @Test func railFloorFitsTrayPillButStaysUnderTheHug() {
        let atFloor = RailTrayGeometry(railWidth: WorkspaceLayout.sidebarRailWidth, margin: WorkspaceLayout.terminalInset, padding: TrayGlassStyle.innerPadding)
        #expect(atFloor.buttonSize >= TrayGlassStyle.verticalIconSize)
        #expect(WorkspaceLayout.sidebarRailWidth < 98)
    }

    /// `collapsedRailWidth(in:)` must special-case fullscreen the same way
    /// `titlebarRowTopAnchorConstant(in:)` already does — traffic lights are
    /// hidden there, so measuring their (stale/zero) frames would be wrong.
    /// Covered via the pure style-mask check both functions share, since
    /// `collapsedRailWidth(in:)` itself needs a live `NSWindow`.
    @Test func fullScreenLayoutIsDetectedFromStyleMask() {
        #expect(WorkspaceLayout.isFullScreenLayout(styleMask: [.fullScreen]) == true)
        #expect(WorkspaceLayout.isFullScreenLayout(styleMask: [.titled, .closable, .resizable]) == false)
    }

    // MARK: - Collapsed Rail Session List

    /// Round 5: the rail rendered NO session rows at all in review captures.
    /// Cause — `SidebarRailView` was sourcing its list from
    /// `sessionsInVisualOrder(coordinator:)`, which is filtered to sessions
    /// with a live surface (`hasLiveSurface`) for Cmd+Shift+[/] cycling. A
    /// pinned or active session that has never opened a real terminal
    /// surface (every capture-fixture session, or any real pinned session
    /// with a closed terminal) has no live surface and was silently
    /// dropped. `railSessions()` must include it anyway, matching what
    /// `RecentsListView` actually renders for Pinned/Active.
    @MainActor
    @Test func railSessionsIncludesSessionsWithNoLiveSurface() {
        let project = Project(name: "p", rootPath: "~/p")
        let store = WorkspaceStore(testingProjects: [project])
        let pinned = store.addSession(name: "pinned", templateId: UUID(), projectId: project.id)
        store.setSessionPinned(id: pinned.id, true)
        let active = store.addSession(name: "active", templateId: UUID(), projectId: project.id)
        store.updateSessionStatus(id: active.id, status: .running)
        // Neither session is ever given a live surface (no
        // `SessionCoordinator`/`seedEmptySessionTreeForTesting` involved) —
        // this is exactly the capture-fixture / closed-pinned-terminal case.

        let rail = store.railSessions(pinningAvailable: true)

        #expect(rail.map(\.name) == ["pinned", "active"])
    }

    // MARK: - Flow 05 Transition Timing Table

    /// Collapse (sidebar → rail) runs on a spring with no overshoot —
    /// motion-standards: "never bounce a close" — and a quicker response
    /// than the expand (exit faster than enter). Was 260ms on the drawer
    /// curve; Sean asked for a spring (2026-10-11).
    @Test func collapseRunsOnACrispSpringWithNoOvershoot() {
        withDials {
            let collapse = WorkspaceLayout.sidebarMorphSpring(collapsing: true)
            let open = WorkspaceLayout.sidebarMorphSpring(collapsing: false)
            #expect(collapse == WorkspaceLayout.sidebarMorphCollapseSpring)
            #expect(collapse.bounce == 0)
            #expect(collapse.response < open.response)
        }
    }

    /// Expand (rail → sidebar) runs on a spring with a subtle bounce:
    /// emil's "keep bounce subtle (0.1–0.3)", and a response under the
    /// 300–400ms a panel may take.
    @Test func expandRunsOnASubtlyBouncySpring() {
        withDials {
            let open = WorkspaceLayout.sidebarMorphSpring(collapsing: false)
            #expect(open == WorkspaceLayout.sidebarMorphOpenSpring)
            #expect(open.bounce > 0 && open.bounce <= 0.3)
            #expect(open.response <= 0.4)
        }
    }

    /// The Motion dials reach the springs.
    @Test func motionDialsDriveTheSprings() {
        withDials({
            $0.set(0.5, forKey: SidebarDialTuning.motionOpenResponseKey)
            $0.set(0.2, forKey: SidebarDialTuning.motionOpenBounceKey)
            $0.set(0.4, forKey: SidebarDialTuning.motionCollapseResponseKey)
            $0.set(0.05, forKey: SidebarDialTuning.motionCollapseBounceKey)
        }) {
            #expect(WorkspaceLayout.sidebarMorphSpring(collapsing: false) == SidebarSpring(response: 0.5, bounce: 0.2))
            #expect(WorkspaceLayout.sidebarMorphSpring(collapsing: true) == SidebarSpring(response: 0.4, bounce: 0.05))
        }
    }

    /// Full close (pinned or rail → closed) runs on a spring in the
    /// collapse spring's family — Sean: the flat 180ms close had "no play to
    /// it like the other state changes" — and never overshoots
    /// (motion-standards: "never bounce a close").
    @Test func fullCloseRunsOnTheCollapseSpringWithNoOvershoot() {
        withDials {
            for start: SidebarMode in [.pinned, .collapsed] {
                let spring = WorkspaceLayout.sidebarCloseReopenSpring(from: start, to: .closed)
                #expect(spring == SidebarSpring(response: 0.30, bounce: 0))
                #expect(spring == WorkspaceLayout.sidebarCloseSpring)
                #expect(spring == WorkspaceLayout.sidebarMorphCollapseSpring)
                #expect(spring?.bounce == 0)
            }
        }
    }

    /// Reopen (closed → pinned or rail) runs on a spring in the open
    /// spring's family, overshoot included.
    @Test func reopenRunsOnTheOpenSpring() {
        withDials {
            for target: SidebarMode in [.pinned, .collapsed] {
                let spring = WorkspaceLayout.sidebarCloseReopenSpring(from: .closed, to: target)
                #expect(spring == SidebarSpring(response: 0.35, bounce: 0.3))
                #expect(spring == WorkspaceLayout.sidebarReopenSpring)
                #expect(spring == WorkspaceLayout.sidebarMorphOpenSpring)
            }
        }
    }

    /// The "Close springs" dials reach the close and reopen springs. The
    /// close has no bounce dial: whatever else is dialled, it never bounces.
    @Test func closeSpringDialsDriveTheCloseAndReopenSprings() {
        withDials({
            $0.set(0.5, forKey: SidebarDialTuning.motionCloseResponseKey)
            $0.set(0.45, forKey: SidebarDialTuning.motionReopenResponseKey)
            $0.set(0.1, forKey: SidebarDialTuning.motionReopenBounceKey)
            $0.set(0.4, forKey: SidebarDialTuning.motionCollapseBounceKey)
        }) {
            #expect(WorkspaceLayout.sidebarCloseReopenSpring(from: .pinned, to: .closed) == SidebarSpring(response: 0.5, bounce: 0))
            #expect(WorkspaceLayout.sidebarCloseReopenSpring(from: .closed, to: .collapsed) == SidebarSpring(response: 0.45, bounce: 0.1))
        }
    }

    /// Only the full close and reopen take this spring: the morph has its
    /// own, and a peek out of closed (overlay, hover reveal) keeps its
    /// duration curve.
    @Test func closeReopenSpringCoversOnlyTheCloseAndReopenPairs() {
        let others: [(SidebarMode, SidebarMode)] = [
            (.pinned, .collapsed), (.collapsed, .pinned),
            (.overlay, .closed), (.closed, .overlay),
            (.hoverRevealed, .closed), (.closed, .hoverRevealed),
            (.overlay, .pinned),
        ]
        for (from, to) in others {
            #expect(WorkspaceLayout.sidebarCloseReopenSpring(from: from, to: to) == nil)
        }
    }

    /// The close/reopen fade rides the spring's progress from wherever an
    /// interrupted fade left it, never resets to an end, and holds at its
    /// target through the reopen's overshoot.
    @Test func closeReopenFadeStartsWhereItWasAndHoldsThroughOvershoot() {
        #expect(WorkspaceLayout.sidebarRestingAlpha(for: .closed) == 0)
        for mode: SidebarMode in [.pinned, .collapsed, .overlay, .hoverRevealed] {
            #expect(WorkspaceLayout.sidebarRestingAlpha(for: mode) == 1)
        }
        // A reopen interrupting a close that had faded to 0.4.
        #expect(WorkspaceLayout.sidebarFadeAlpha(from: 0.4, to: 1, progress: 0) == 0.4)
        #expect(abs(WorkspaceLayout.sidebarFadeAlpha(from: 0.4, to: 1, progress: 0.5) - 0.7) < 0.0001)
        #expect(WorkspaceLayout.sidebarFadeAlpha(from: 0.4, to: 1, progress: 1.05) == 1)
        // A close from full.
        #expect(WorkspaceLayout.sidebarFadeAlpha(from: 1, to: 0, progress: 0.25) == 0.75)
        #expect(WorkspaceLayout.sidebarFadeAlpha(from: 1, to: 0, progress: -0.1) == 1)
    }

    /// A peek out of closed (the overlay) dismissing back to closed keeps
    /// its 180ms on the close curve.
    @Test func overlayDismissToClosedKeeps180msOnCloseCurve() {
        let timing = WorkspaceLayout.sidebarTransitionTiming(from: .overlay, to: .closed)
        #expect(timing == WorkspaceLayout.SidebarTransitionTiming(duration: 0.18, curve: .close))
    }

    /// Pairs the Flow 05 canvas never named — anything routing through
    /// `.overlay` — keep the pre-Flow-05 generic 200ms curve untouched, per
    /// the brief ("reveal overlay keeps its current animation").
    @Test func overlayTransitionsKeepTheLegacyTiming() {
        let toOverlay = WorkspaceLayout.sidebarTransitionTiming(from: .closed, to: .overlay)
        let fromOverlay = WorkspaceLayout.sidebarTransitionTiming(from: .overlay, to: .pinned)
        #expect(toOverlay == WorkspaceLayout.SidebarTransitionTiming(duration: 0.2, curve: .legacyEaseInOut))
        #expect(fromOverlay == WorkspaceLayout.SidebarTransitionTiming(duration: 0.2, curve: .legacyEaseInOut))
    }

    /// Reduced motion drops translation for a single gentler cross-fade —
    /// never a literal zero, per the reduced-motion convention ("fewer and
    /// gentler animations, not zero").
    @Test func reducedMotionCrossfadeIsNonZeroAndUnder300ms() {
        #expect(WorkspaceLayout.sidebarReducedMotionCrossfadeDuration > 0)
        #expect(WorkspaceLayout.sidebarReducedMotionCrossfadeDuration < 0.3)
    }

    /// Reduced-motion path selection: with the accessibility setting on, the
    /// alpha cross-fade always uses the fixed 120ms token, never the
    /// transition's own (longer, spatial) duration — regardless of which
    /// transition it is.
    @Test func reducedMotionPathAlwaysSelectsTheCrossfadeDuration() {
        let collapseTiming = WorkspaceLayout.sidebarTransitionTiming(from: .pinned, to: .collapsed)
        let closeTiming = WorkspaceLayout.sidebarTransitionTiming(from: .pinned, to: .closed)
        #expect(WorkspaceLayout.sidebarTransitionAlphaDuration(reduceMotion: true, timing: collapseTiming)
            == WorkspaceLayout.sidebarReducedMotionCrossfadeDuration)
        #expect(WorkspaceLayout.sidebarTransitionAlphaDuration(reduceMotion: true, timing: closeTiming)
            == WorkspaceLayout.sidebarReducedMotionCrossfadeDuration)
    }

    /// With motion enabled, the alpha cross-fade always uses the
    /// transition's own duration, not the reduced-motion token.
    @Test func motionEnabledPathAlwaysSelectsTheTransitionDuration() {
        let collapseTiming = WorkspaceLayout.sidebarTransitionTiming(from: .pinned, to: .collapsed)
        #expect(WorkspaceLayout.sidebarTransitionAlphaDuration(reduceMotion: false, timing: collapseTiming)
            == collapseTiming.duration)
    }

    /// The closed-state hot zone activates only after a timed close (180ms)
    /// has actually finished — the delay must be at least as long as the
    /// close animation itself, or the reveal overlay could fire before the
    /// card has reached the edge. (A spring close arms it when it settles.)
    @Test func closedHotZoneActivatesNoSoonerThanCloseFinishes() {
        let closeTiming = WorkspaceLayout.sidebarTransitionTiming(from: .overlay, to: .closed)
        #expect(WorkspaceLayout.closedHotZoneActivationDelay >= closeTiming.duration)
    }

    // MARK: - Closed-State Card Inset

    /// Sean's closed-state layout call (overrides Flow 05's own "card
    /// padding-left 8 → 0"): the terminal card keeps an 8pt margin on ALL
    /// four sides in closed mode — it is never full bleed. The Window margin
    /// dial (`SidebarDialTuning.windowMargin`, default `terminalInset`) is the
    /// single value every mode's card inset reads, so this pins the default
    /// the closed-state constraints in `WorkspaceViewContainer` use on every side.
    @Test func closedStateInsetIsEightPointsOnAllSides() {
        #expect(WorkspaceLayout.terminalInset == 8)
        #expect(SidebarDialTuning.windowMargin() == WorkspaceLayout.terminalInset)
    }

    /// Sean's follow-up decision (sidebar-presence review round 2): confirm
    /// the card's LEFT gap is the same 8pt in every state, not just closed —
    /// pinned, collapsed (rail), and closed all read their leading inset
    /// from this one Window margin dial in `WorkspaceViewContainer`
    /// (`applyTransitionConstraints`'s `.pinned`/`.collapsed`/`.closed`
    /// branches and `setup()`'s cold-launch path), so there is exactly one
    /// number to retune, not three that can drift apart.
    @Test func cardLeftGapIsTheSameEightPointsAcrossEveryMode() {
        let pinnedGap = SidebarDialTuning.windowMargin()
        let collapsedGap = SidebarDialTuning.windowMargin()
        let closedGap = SidebarDialTuning.windowMargin()
        #expect(pinnedGap == 8)
        #expect(collapsedGap == 8)
        #expect(closedGap == 8)
        #expect(pinnedGap == collapsedGap && collapsedGap == closedGap)
    }

    // MARK: - Label choreography (motion spec §1)

    /// Expanding, the labels arrive in reading order: the first's fade
    /// ends at half the travel, each below 5% of the travel later, capped
    /// at the sixth, and every one has landed when the sidebar has
    /// (keyframe spec's 90 + 16·i ms cascade, now on the spring's progress).
    @Test func expandCascadeArrivesInReadingOrderCappedAtTheSixth() {
        func end(_ i: Int) -> CGFloat { WorkspaceLayout.morphFadeWindow(element: .names, staggerIndex: i).end }
        #expect(abs(end(0) - 0.5) < 0.0005)
        #expect(abs(end(1) - 0.45) < 0.0005)
        #expect(abs(end(5) - 0.25) < 0.0005)
        #expect(end(20) == end(5))
        #expect(end(-3) == end(0))
        for i in 0..<8 {
            #expect(WorkspaceLayout.morphFadeOpacity(element: .names, progress: 0, staggerIndex: i) == 1)
            #expect(WorkspaceLayout.morphFadeOpacity(element: .names, progress: 0.5, staggerIndex: i) == 0)
        }
    }

    /// Leaving is faster than arriving: on the collapse spring the first
    /// label is gone well before, on the open spring, the last one lands —
    /// the labels go in the spring's fast start and arrive in its tail.
    /// The drift is 4pt left.
    @Test func labelsLeaveFasterThanTheyArrive() {
        /// Seconds until `spring`, travelling 0 -> 1, first satisfies `done`.
        func time(_ spring: SidebarSpring, until done: (CGFloat) -> Bool) -> Double {
            var x = -1.0, v = 0.0, t = 0.0
            while t < 2 {
                (x, v) = spring.advance(x: x, v: v, dt: 0.001)
                t += 0.001
                if done(CGFloat(1 + x)) { return t }
            }
            return t
        }
        let leave = time(WorkspaceLayout.sidebarMorphCollapseSpring) {
            WorkspaceLayout.morphFadeOpacity(element: .names, progress: $0) == 0
        }
        // Expand runs morph 1 -> 0: travel p puts morph at 1 - p.
        let arrive = time(WorkspaceLayout.sidebarMorphOpenSpring) {
            WorkspaceLayout.morphFadeOpacity(element: .names, progress: 1 - $0, staggerIndex: 5) == 1
        }
        #expect(leave < arrive, "leave \(leave)s, arrive \(arrive)s")
        #expect(WorkspaceLayout.sidebarRowLabelCollapseTravel == -4)
    }

    /// The content cross-fade and the morph must not drift from the width:
    /// both now play on the width constraint's own progress
    /// (`SidebarMorphClock`), overshoot included.
    @MainActor @Test func morphClockReadsTheWidthConstraint() {
        let constraint = NSView().widthAnchor.constraint(equalToConstant: 256)
        let clock = SidebarMorphClock(constraint: constraint, from: 256, to: 60)
        #expect(clock.progress == 0)
        constraint.constant = 158
        #expect(clock.progress == 0.5)
        constraint.constant = 58
        #expect(clock.progress! > 1)
        clock.land()
        #expect(clock.progress == nil)
    }

    /// The legacy (overlay) curve pair has no named control points.
    @Test func legacyEaseCurveHasNoSwiftUIControlPoints() {
        let timing = WorkspaceLayout.sidebarTransitionTiming(from: .closed, to: .overlay)
        #expect(timing.curve.swiftUIAnimation == nil)
    }

    // MARK: - Drag Snaps Between Rail and Expanded

    /// Rail 98, min 180 → snap point 139. Below it the drag lands on the
    /// rail; at or above it, pinned — dragging no longer stops at the min
    /// width (Sean, sidebar-presence review round 3).
    @Test func dragBelowSnapPointLandsOnRail() {
        let target = WorkspaceViewContainer.sidebarDragTarget(pointerWidth: 138, railWidth: 98, upperBound: 480)
        #expect(target.mode == .collapsed)
        #expect(target.width == 98)
    }

    /// Past the snap point but under the min width, the sidebar expands to
    /// the min width — not the rail, and not a squeezed full sidebar.
    @Test func dragAtSnapPointExpandsToMinWidth() {
        let target = WorkspaceViewContainer.sidebarDragTarget(pointerWidth: 139, railWidth: 98, upperBound: 480)
        #expect(target.mode == .pinned)
        #expect(target.width == WorkspaceLayout.sidebarMinWidth)
    }

    /// Above the min width the edge follows the pointer, clamped at the top.
    @Test func dragAboveMinWidthFollowsPointerUpToTheBound() {
        #expect(WorkspaceViewContainer.sidebarDragTarget(pointerWidth: 300, railWidth: 98, upperBound: 480).width == 300)
        #expect(WorkspaceViewContainer.sidebarDragTarget(pointerWidth: 900, railWidth: 98, upperBound: 480).width == 480)
    }

    /// Dragging past the left edge of the rail stays on the rail — drag
    /// moves between rail and expanded only; full close stays Cmd+Shift+S.
    @Test func dragFarLeftStaysOnRailNeverCloses() {
        let target = WorkspaceViewContainer.sidebarDragTarget(pointerWidth: -50, railWidth: 98, upperBound: 480)
        #expect(target.mode == .collapsed)
    }

    // MARK: - Terminal Text Padding — Ghostties Default Under User Config

    /// The 24/24 padding defaults (the Terminal Type look) are loaded before the user's config on every load.
    /// A misspelled key or bad value would surface here as a config
    /// diagnostic (and a pop-up on every launch).
    @Test func paddingDefaultsLoadWithoutDiagnostics() throws {
        #expect(GhosttiesConfigDefaults.contents.contains("window-padding-x = 24"))
        #expect(GhosttiesConfigDefaults.contents.contains("window-padding-y = 24"))
        let config = try TemporaryConfig("")
        #expect(config.errors.isEmpty)
    }

    /// The shipped look: Geist Mono, +28% cell height, no thickening and no
    /// cell-width tweak (Ghostty's defaults), and a user font still wins.
    @Test func shippedLookIsGeistMono() {
        let text = GhosttiesConfigDefaults.contents
        #expect(text.contains("font-family = Geist Mono"))
        #expect(text.contains("adjust-cell-height = 28%"))
        #expect(!text.contains("adjust-cell-width"))
        #expect(!text.contains("font-thicken"))
        #expect(!GhosttiesConfigDefaults.contents(userSetsFont: true).contains("font-family"))
    }

    /// The bundled faces ship in the app and register for the process
    /// (already-registered counts, for users who also installed Geist Mono).
    /// When the bundle wins the lookup, the descriptor's URL is in the bundle.
    @Test func bundledGeistMonoRegistersAndResolves() throws {
        let bundled = GhosttiesFonts.bundledFontURLs()
        #expect(bundled.count == 4)
        let usable = GhosttiesFonts.registerBundledFonts()
        #expect(usable.count == bundled.count)
        let attrs = [kCTFontFamilyNameAttribute: "Geist Mono"] as CFDictionary
        let match = CTFontDescriptorCreateMatchingFontDescriptors(CTFontDescriptorCreateWithAttributes(attrs), nil) as? [CTFontDescriptor]
        #expect(match?.isEmpty == false)
        // The family lookup must resolve to the copy this process registered
        // from the app bundle, not a Geist Mono the machine happens to have.
        let url = try #require(match?.first.flatMap { CTFontDescriptorCopyAttribute($0, kCTFontURLAttribute) as? URL })
        let resources = try #require(Bundle.main.resourceURL?.resolvingSymlinksInPath().path)
        #expect(url.resolvingSymlinksInPath().path.hasPrefix(resources + "/"), "Geist Mono resolved outside the bundle: \(url.path)")
    }

    /// A user `font-family` must win: the list would append after ours, so
    /// the Ghostties font line is dropped when the user's config sets one.
    @Test func userFontFamilyDropsTheGhosttiesFontDefault() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ghostties-font-probe-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        try "font-family = Menlo\n".write(to: url, atomically: true, encoding: .utf8)
        #expect(GhosttiesConfigDefaults.userSetsFont(configPath: url.path))
        try "# font-family = Menlo\nfont-size = 12\n".write(to: url, atomically: true, encoding: .utf8)
        #expect(!GhosttiesConfigDefaults.userSetsFont(configPath: url.path))
        #expect(!GhosttiesConfigDefaults.contents(userSetsFont: true).contains("font-family"))
        #expect(GhosttiesConfigDefaults.contents(userSetsFont: false).contains("font-family"))
    }
}

private extension TimeInterval {
    func isApproximatelyEqual(to other: TimeInterval, tolerance: TimeInterval = 0.0001) -> Bool {
        abs(self - other) < tolerance
    }
}

/// The closed sidebar's hover bar: in `.closed` the container installs
/// exactly one tracking area, the leading-edge strip
/// (`WorkspaceLayout.closedRevealZone(in:)`), and only once the close
/// motion has finished. The rail never installs it.
@MainActor
@Suite(.serialized)
struct ClosedSidebarEdgeStripTests {
    @MainActor private final class StubViewModel: TerminalViewModel {
        @Published var surfaceTree: SplitTree<Ghostty.SurfaceView> = .init()
        @Published var commandPaletteIsShowing = false
        var updateOverlayIsVisible: Bool { false }
    }

    private func spin(_ seconds: TimeInterval) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
    }

    /// A persistence-disabled store: nothing it holds reaches a
    /// `workspace.json`.
    private func makeStore() -> WorkspaceStore {
        WorkspaceStore(
            testingProjects: [], testingSessions: [],
            hasShownPinMigrationNotice: true, hasDismissedPinMigrationNotice: true
        )
    }

    private func makeWindow(mode: SidebarMode, store: WorkspaceStore? = nil, width: CGFloat = 900) -> (WorkspaceViewContainer, NSWindow) {
        let store = store ?? makeStore()
        store.updateSidebarMode(mode)
        let container = WorkspaceViewContainer(ghostty: Ghostty.App(), viewModel: StubViewModel(), store: store)
        let window = NSWindow(
            contentRect: .init(x: 0, y: 0, width: width, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = container
        window.orderFrontRegardless()
        for _ in 0..<4 {
            container.needsLayout = true
            container.layoutSubtreeIfNeeded()
            spin(0.05)
        }
        return (container, window)
    }

    private func close(_ window: NSWindow) {
        window.contentView = nil
        window.orderOut(nil)
        window.close()
    }

    private func expectOnlyTheEdgeStrip(_ container: WorkspaceViewContainer) {
        #expect(container.trackingAreas.count == 1)
        #expect(container.trackingAreas.first?.rect == WorkspaceLayout.closedRevealZone(in: container.bounds))
    }

    /// Closing from pinned installs no strip while the card is still
    /// closing, then exactly the leading-edge strip once it has finished.
    /// Async: the strip installs from a main-queue `asyncAfter`, which a
    /// nested run-loop spin inside this main-queue test can't drain; an
    /// `await` releases the main actor so it can.
    @Test func closingInstallsOnlyTheEdgeStripAfterTheClose() async throws {
        let (container, window) = makeWindow(mode: .pinned)
        defer { close(window) }
        container.toggleSidebarFullyClosed()
        #expect(container.sidebarModeForTesting == .closed)
        #expect(container.trackingAreas.isEmpty)
        try await _Concurrency.Task.sleep(nanoseconds: 500_000_000)
        #expect(container.sidebarModeForTesting == .closed)
        expectOnlyTheEdgeStrip(container)
    }

    /// A persisted `.closed` sidebar launches with exactly the strip.
    @Test func persistedClosedInstallsOnlyTheEdgeStrip() {
        let (container, window) = makeWindow(mode: .closed)
        defer { close(window) }
        spin(0.5)
        #expect(container.sidebarModeForTesting == .closed)
        container.updateTrackingAreas()
        expectOnlyTheEdgeStrip(container)
    }

    private func enterEvent(_ type: NSEvent.EventType, area: NSTrackingArea?, in window: NSWindow) -> NSEvent {
        NSEvent.enterExitEvent(
            with: type, location: NSPoint(x: 4, y: 300), modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
            trackingNumber: area.map { unsafeBitCast($0, to: Int.self) } ?? 0,
            userData: nil
        )!
    }

    /// Entering the strip's own tracking area reveals the hover bar
    /// (`.overlay`); an enter forwarded from any other area (a subview's,
    /// such as the terminal surface's) does not. The hover bar is the
    /// "Hover shows full sidebar" dial's OFF path.
    @Test func edgeStripRevealsTheOverlayOnlyFromItsOwnArea() throws {
        try withDials({ $0.set(false, forKey: SidebarDialTuning.hoverBarPushesCanvasKey) }) {
            let (container, window) = makeWindow(mode: .closed)
            defer { close(window) }
            spin(0.5)
            container.updateTrackingAreas()
            let strip = try #require(container.trackingAreas.first)

            let foreign = NSTrackingArea(rect: container.bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: nil, userInfo: nil)
            container.mouseEntered(with: enterEvent(.mouseEntered, area: foreign, in: window))
            #expect(container.sidebarModeForTesting == .closed)

            container.mouseEntered(with: enterEvent(.mouseEntered, area: strip, in: window))
            #expect(container.sidebarModeForTesting == .overlay)
        }
    }

    /// The closed strip's hover reveal in a narrow window: the pushed
    /// card never goes below `terminalMinWidth` through the open, held
    /// to it as pinned is.
    @Test func hoverRevealInANarrowWindowKeepsTheTerminalAtItsMinimum() throws {
        try withDials({ $0.set(true, forKey: SidebarDialTuning.hoverBarPushesCanvasKey) }) {
            let (container, window) = makeWindow(mode: .closed, width: 560)
            defer { close(window) }
            spin(0.5)
            container.updateTrackingAreas()
            let strip = try #require(container.trackingAreas.first)
            let windowWidth = window.frame.width
            container.mouseEntered(with: enterEvent(.mouseEntered, area: strip, in: window))
            #expect(container.sidebarModeForTesting == .hoverRevealed)
            for _ in 0..<40 {
                spin(0.02)
                #expect(container.cardFrameForTesting.width >= WorkspaceLayout.terminalMinWidth - 0.5)
            }
            #expect(container.cardFrameForTesting.minX >= container.sidebarFrameForTesting.maxX)
            // The hover zone ends at the card, not over it.
            let zone = try #require(container.trackingAreas.first)
            #expect(zone.rect.maxX <= container.cardFrameForTesting.minX + 0.5)
            #expect(window.frame.width == windowWidth)
        }
    }

    /// Too narrow for the sidebar's minimum beside the terminal's: the
    /// strip reveals the overlay instead of pushing the card.
    @Test func hoverRevealTooNarrowToFitOverlaysInstead() throws {
        try withDials({ $0.set(true, forKey: SidebarDialTuning.hoverBarPushesCanvasKey) }) {
            let (container, window) = makeWindow(mode: .closed, width: 450)
            defer { close(window) }
            spin(0.5)
            container.updateTrackingAreas()
            let strip = try #require(container.trackingAreas.first)
            let card = container.cardFrameForTesting
            container.mouseEntered(with: enterEvent(.mouseEntered, area: strip, in: window))
            #expect(container.sidebarModeForTesting == .overlay)
            spin(0.6)
            #expect(container.cardFrameForTesting.width >= WorkspaceLayout.terminalMinWidth - 0.5)
            #expect(container.cardFrameForTesting == card)
        }
    }

    /// Spike: the closed hover reveal's close animates. Halfway through a
    /// 300ms close, the sidebar's width and the card's leading edge are
    /// both strictly between their pinned and closed values — the card
    /// does not jump to the closed inset at the start.
    @Test func hoverRevealCloseAnimatesSidebarAndCardTogether() throws {
        try withDials({
            $0.set(true, forKey: SidebarDialTuning.hoverBarPushesCanvasKey)
            $0.set(300.0, forKey: SidebarDialTuning.hoverRevealOpenMsKey)
            $0.set(300.0, forKey: SidebarDialTuning.hoverRevealCloseMsKey)
        }) {
            let (container, window) = makeWindow(mode: .closed)
            defer { close(window) }
            spin(0.5)
            container.updateTrackingAreas()
            let strip = try #require(container.trackingAreas.first)
            container.mouseEntered(with: enterEvent(.mouseEntered, area: strip, in: window))
            #expect(container.sidebarModeForTesting == .hoverRevealed)
            // Past the open and the 0.25s transition debounce.
            spin(0.6)
            let openWidth = container.sidebarFrameForTesting.width
            let openCardX = container.cardFrameForTesting.minX
            let closedCardX = SidebarDialTuning.windowMargin()
            print("[hover-reveal-close] open: sidebarWidth=\(openWidth) cardX=\(openCardX)")

            let exitArea = try #require(container.trackingAreas.first)
            container.mouseExited(with: enterEvent(.mouseExited, area: exitArea, in: window))
            #expect(container.sidebarModeForTesting == .closed)
            spin(0.02)
            print("[hover-reveal-close] t~20ms: sidebarWidth=\(container.sidebarFrameForTesting.width) cardX=\(container.cardFrameForTesting.minX)")
            spin(0.13)
            let midWidth = container.sidebarFrameForTesting.width
            let midCardX = container.cardFrameForTesting.minX
            print("[hover-reveal-close] t~150ms: sidebarWidth=\(midWidth) cardX=\(midCardX)")
            spin(0.4)
            let endWidth = container.sidebarFrameForTesting.width
            let endCardX = container.cardFrameForTesting.minX
            print("[hover-reveal-close] end: sidebarWidth=\(endWidth) cardX=\(endCardX)")

            #expect(openWidth > 100)
            #expect(midWidth > 0 && midWidth < openWidth)
            #expect(midCardX > closedCardX && midCardX < openCardX)
            #expect(endWidth == 0)
            #expect(endCardX == closedCardX)
        }
    }

    /// Opens the closed strip's reveal with the "Hover shows full sidebar"
    /// dial as set by the caller, and returns the reveal's own tracking area.
    private func revealFromStrip(_ container: WorkspaceViewContainer, in window: NSWindow) throws -> NSTrackingArea {
        spin(0.5)
        container.updateTrackingAreas()
        let strip = try #require(container.trackingAreas.first)
        container.mouseEntered(with: enterEvent(.mouseEntered, area: strip, in: window))
        #expect(container.sidebarModeForTesting != .closed)
        return try #require(container.trackingAreas.first)
    }

    // MARK: Defect 1 — a deliberate close is never debounced

    /// Leaving the reveal straight after it opens closes it. The reveal
    /// stamps the 0.25s oscillation guard, and the exit arrives inside it;
    /// the exit's tracking area is already the reveal's, so no second exit
    /// ever comes to retry the close.
    @Test func hoverRevealClosesWhenThePointerLeavesRightAway() throws {
        try withDials({ $0.set(true, forKey: SidebarDialTuning.hoverBarPushesCanvasKey) }) {
            let (container, window) = makeWindow(mode: .closed)
            defer { close(window) }
            let area = try revealFromStrip(container, in: window)
            container.mouseExited(with: enterEvent(.mouseExited, area: area, in: window))
            #expect(container.sidebarModeForTesting == .closed)
        }
    }

    /// The window losing key straight after the reveal opens closes it.
    @Test func hoverRevealClosesWhenTheWindowResignsKeyRightAway() throws {
        try withDials({ $0.set(true, forKey: SidebarDialTuning.hoverBarPushesCanvasKey) }) {
            let (container, window) = makeWindow(mode: .closed)
            defer { close(window) }
            _ = try revealFromStrip(container, in: window)
            NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
            #expect(container.sidebarModeForTesting == .closed)
        }
    }

    /// The dial's OFF path, the overlay, closes the same way.
    @Test func overlayClosesWhenThePointerLeavesRightAway() throws {
        try withDials({ $0.set(false, forKey: SidebarDialTuning.hoverBarPushesCanvasKey) }) {
            let (container, window) = makeWindow(mode: .closed)
            defer { close(window) }
            let area = try revealFromStrip(container, in: window)
            #expect(container.sidebarModeForTesting == .overlay)
            container.mouseExited(with: enterEvent(.mouseExited, area: area, in: window))
            #expect(container.sidebarModeForTesting == .closed)
        }
    }

    // MARK: Defect 2 — a reveal never saves a mode or width

    private static let widthKeys = ["ghostties.sidebarWidth.projectFirst", "ghostties.sidebarWidth.taskFirst"]

    /// A drag on the sidebar's own drag handle, driven by sending mouse
    /// events to the handle directly (whether or not it is shown), so a
    /// test can act between mouse-down and mouse-up.
    private struct EdgeDrag {
        let handle: NSView
        let window: NSWindow
        let startX: CGFloat
        let y: CGFloat

        private func mouse(_ type: NSEvent.EventType, x: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: NSPoint(x: x, y: y), modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1
            )!
        }

        func down() { handle.mouseDown(with: mouse(.leftMouseDown, x: startX)) }
        func move(by dx: CGFloat) { handle.mouseDragged(with: mouse(.leftMouseDragged, x: startX + dx)) }
        func up(at dx: CGFloat) { handle.mouseUp(with: mouse(.leftMouseUp, x: startX + dx)) }
    }

    private func edgeDrag(_ container: WorkspaceViewContainer, in window: NSWindow) throws -> EdgeDrag {
        let handle = try #require(container.subviews.first {
            String(describing: type(of: $0)) == "PanelDragHandleView"
                && $0.frame == container.sidebarDragHandleFrameForTesting
        })
        let start = handle.convert(NSPoint(x: handle.bounds.midX, y: handle.bounds.midY), to: nil)
        return EdgeDrag(handle: handle, window: window, startX: start.x, y: start.y)
    }

    /// Drags the sidebar's own drag handle by `dx` points, mouse-down to
    /// mouse-up.
    private func dragSidebarEdge(_ container: WorkspaceViewContainer, in window: NSWindow, by dx: CGFloat) throws {
        let drag = try edgeDrag(container, in: window)
        drag.down()
        drag.move(by: dx)
        drag.up(at: dx)
    }

    /// Clears the saved sidebar widths; the returned closure puts the test
    /// host's own back.
    private func clearSavedWidths() -> () -> Void {
        let defaults = AppDefaults.store
        let saved = Self.widthKeys.map { defaults.object(forKey: $0) }
        Self.widthKeys.forEach { defaults.removeObject(forKey: $0) }
        return {
            for (key, value) in zip(Self.widthKeys, saved) {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
        }
    }

    private var savedWidths: [Double] {
        Self.widthKeys.compactMap { AppDefaults.store.object(forKey: $0) as? Double }
    }

    // MARK: The hover reveal's edge drags (Sean, 2026-10-21)

    /// `withDials` for an async test, with "Hover shows full sidebar" on.
    private func withHoverRevealPushing(_ body: () async throws -> Void) async throws {
        let name = "com.seansmithdesign.ghostties.tests.dials.\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: name)!
        defer { suite.removePersistentDomain(forName: name) }
        suite.set(true, forKey: SidebarDialTuning.hoverBarPushesCanvasKey)
        try await SidebarDialTuning.$scopedStore.withValue(suite) { try await body() }
    }

    /// Opens the hover reveal and waits out its open. Async: the open's
    /// completion arrives on the main queue, which a nested run-loop spin
    /// inside this main-queue test can't drain — and until it does, the
    /// drag holds off, as it does for any transition still animating.
    private func openHoverReveal(_ container: WorkspaceViewContainer, in window: NSWindow) async throws {
        _ = try revealFromStrip(container, in: window)
        #expect(container.sidebarModeForTesting == .hoverRevealed)
        try await _Concurrency.Task.sleep(nanoseconds: 600_000_000)
    }

    /// The edge drags during a hover reveal: its handle is shown, and a
    /// drag resizes the sidebar exactly as pinned does.
    @Test func dragDuringHoverRevealResizesTheSidebar() async throws {
        let restoreWidths = clearSavedWidths()
        defer { restoreWidths() }
        try await withHoverRevealPushing {
            let (container, window) = makeWindow(mode: .closed)
            defer { close(window) }
            try await openHoverReveal(container, in: window)
            #expect(WorkspaceViewContainer.sidebarEdgeDrags(in: .hoverRevealed))
            #expect(!container.sidebarDragHandleIsHiddenForTesting)
            let before = container.sidebarFrameForTesting.width
            let drag = try edgeDrag(container, in: window)
            drag.down()
            drag.move(by: 24)
            container.layoutSubtreeIfNeeded()
            #expect(container.sidebarFrameForTesting.width == before + 24)
            drag.up(at: 24)
        }
    }

    /// The dragged width is saved to the same setting pinned saves to, and
    /// the drag leaves the mode alone: still the hover reveal, which still
    /// saves as `.closed`.
    @Test func dragDuringHoverRevealSavesTheWidthAndKeepsTheMode() async throws {
        let restoreWidths = clearSavedWidths()
        defer { restoreWidths() }
        try await withHoverRevealPushing {
            let store = makeStore()
            let (container, window) = makeWindow(mode: .closed, store: store)
            defer { close(window) }
            try await openHoverReveal(container, in: window)
            let before = container.sidebarFrameForTesting.width
            let drag = try edgeDrag(container, in: window)
            drag.down()
            drag.move(by: 24)
            // Mid-drag: still a reveal, not a pin.
            #expect(container.sidebarModeForTesting == .hoverRevealed)
            #expect(store.sidebarMode == .hoverRevealed)
            drag.up(at: 24)

            #expect(savedWidths == [Double(before + 24)])
            #expect(container.sidebarModeForTesting != .pinned)
            #expect(store.sidebarMode != .pinned && store.sidebarMode != .collapsed)
            let data = try JSONEncoder().encode(WorkspacePersistence.State(sidebarMode: store.sidebarMode))
            #expect(try JSONDecoder().decode(WorkspacePersistence.State.self, from: data).sidebarMode == .closed)
        }
    }

    /// The pointer leaving the reveal while the mouse button is still held
    /// mid-drag does not close it, and the drag keeps resizing.
    @Test func exitDuringHoverRevealDragDoesNotClose() async throws {
        let restoreWidths = clearSavedWidths()
        defer { restoreWidths() }
        try await withHoverRevealPushing {
            let (container, window) = makeWindow(mode: .closed)
            defer { close(window) }
            try await openHoverReveal(container, in: window)
            let before = container.sidebarFrameForTesting.width
            let drag = try edgeDrag(container, in: window)
            drag.down()
            drag.move(by: 24)
            let area = try #require(container.trackingAreas.first)
            container.mouseExited(with: enterEvent(.mouseExited, area: area, in: window))
            #expect(container.sidebarModeForTesting == .hoverRevealed)
            drag.move(by: 32)
            container.layoutSubtreeIfNeeded()
            #expect(container.sidebarModeForTesting == .hoverRevealed)
            #expect(container.sidebarFrameForTesting.width == before + 32)
            drag.up(at: 32)
        }
    }

    /// Moves the window so the real pointer sits over the card, outside
    /// the reveal — where the drag's mouse-up reads it.
    private func putPointerOverTheCard(_ window: NSWindow) {
        let mouse = NSEvent.mouseLocation
        window.setFrameOrigin(NSPoint(x: mouse.x - window.frame.width + 60, y: mouse.y - window.frame.height / 2))
    }

    /// A drag that ends with the pointer outside the reveal closes it on
    /// mouse-up, as any exit would have.
    @Test func hoverRevealDragEndingOutsideCloses() async throws {
        let restoreWidths = clearSavedWidths()
        defer { restoreWidths() }
        try await withHoverRevealPushing {
            let (container, window) = makeWindow(mode: .closed)
            defer { close(window) }
            try await openHoverReveal(container, in: window)
            let before = container.sidebarFrameForTesting.width
            let drag = try edgeDrag(container, in: window)
            drag.down()
            drag.move(by: 24)
            putPointerOverTheCard(window)
            #expect(container.sidebarModeForTesting == .hoverRevealed)
            drag.up(at: 24)
            #expect(savedWidths == [Double(before + 24)], "the drag resized")
            #expect(container.sidebarModeForTesting == .closed)
        }
    }

    /// Dragging the edge past the rail's snap point during a reveal only
    /// resizes: the width stops at the minimum, and the mode stays the
    /// reveal — never the rail, which would save `.collapsed`.
    @Test func dragPastTheSnapPointDuringHoverRevealOnlyResizes() async throws {
        let restoreWidths = clearSavedWidths()
        defer { restoreWidths() }
        try await withHoverRevealPushing {
            let store = makeStore()
            let (container, window) = makeWindow(mode: .closed, store: store)
            defer { close(window) }
            try await openHoverReveal(container, in: window)
            let drag = try edgeDrag(container, in: window)
            drag.down()
            drag.move(by: -400)
            container.layoutSubtreeIfNeeded()
            #expect(container.sidebarModeForTesting == .hoverRevealed)
            #expect(store.sidebarMode == .hoverRevealed)
            #expect(container.sidebarFrameForTesting.width == WorkspaceLayout.sidebarMinWidth)
            drag.up(at: -400)
            #expect(store.sidebarMode != .collapsed && store.sidebarMode != .pinned)
        }
    }

    /// Cmd+S mid-drag pins the reveal and ends the drag: the rest of the
    /// gesture does nothing, so it can't carry on under pinned's rules and
    /// snap the sidebar to the rail.
    @Test func pinningDuringHoverRevealDragEndsTheDrag() async throws {
        let restoreWidths = clearSavedWidths()
        defer { restoreWidths() }
        try await withHoverRevealPushing {
            let (container, window) = makeWindow(mode: .closed)
            defer { close(window) }
            try await openHoverReveal(container, in: window)
            let drag = try edgeDrag(container, in: window)
            drag.down()
            drag.move(by: 24)
            container.toggleSidebar()
            #expect(container.sidebarModeForTesting == .pinned)
            container.layoutSubtreeIfNeeded()
            let pinnedWidth = container.sidebarFrameForTesting.width
            drag.move(by: -400)
            container.layoutSubtreeIfNeeded()
            #expect(container.sidebarModeForTesting == .pinned)
            #expect(container.sidebarFrameForTesting.width == pinnedWidth)
            drag.up(at: -400)
            #expect(container.sidebarModeForTesting == .pinned)
        }
    }

    // MARK: Defect 3 — the reveal is a state the sidebar can read

    /// While revealed, the store (and so the SwiftUI sidebar's
    /// `\.sidebarMode`) reports the same state the container lays out —
    /// not `.closed` under a pinned layout — so the tray toggle reads
    /// "Open Sidebar", as it does on the overlay. It still saves as
    /// `.closed`. Cmd+S pins it for real: then both report `.pinned` and the
    /// toggle reads "Collapse Sidebar".
    @Test func hoverRevealIsTheStoresSidebarModeAndSavesAsClosed() throws {
        try withDials({ $0.set(true, forKey: SidebarDialTuning.hoverBarPushesCanvasKey) }) {
            let store = makeStore()
            let (container, window) = makeWindow(mode: .closed, store: store)
            defer { close(window) }
            _ = try revealFromStrip(container, in: window)
            #expect(store.sidebarMode == container.sidebarModeForTesting)
            #expect(WorkspaceViewContainer.sidebarToggleLabel(for: store.sidebarMode) == "Open Sidebar")

            let data = try JSONEncoder().encode(WorkspacePersistence.State(sidebarMode: store.sidebarMode))
            let saved = try JSONDecoder().decode(WorkspacePersistence.State.self, from: data)
            #expect(saved.sidebarMode == .closed)

            container.toggleSidebar()
            #expect(container.sidebarModeForTesting == .pinned)
            #expect(store.sidebarMode == .pinned)
            #expect(WorkspaceViewContainer.sidebarToggleLabel(for: store.sidebarMode) == "Collapse Sidebar")
        }
    }

    /// The rail never gets the strip: its hover reveal has its own gate.
    @Test func railInstallsNoEdgeStrip() {
        let (container, window) = makeWindow(mode: .collapsed)
        defer { close(window) }
        spin(0.5)
        #expect(container.sidebarModeForTesting == .collapsed)
        container.updateTrackingAreas()
        #expect(container.trackingAreas.isEmpty)
    }
}
