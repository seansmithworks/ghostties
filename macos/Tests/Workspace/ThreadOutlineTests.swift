import XCTest
import SwiftUI
import GhosttiesCore
@testable import Ghostty

/// Nested dispatcher threads (`ThreadOutline`): the parent link and its
/// backward-compatible decode, the two-level rule, the outline's order, fold
/// and cap, the folded summary, and how the one-view list lays it out.
@MainActor
final class ThreadOutlineTests: XCTestCase {
    private let switchboard = Project(name: "switchboard", rootPath: "~/Code/switchboard")
    private let atlas = Project(name: "atlas-api", rootPath: "~/Code/atlas-api")

    private func session(_ name: String, _ project: Project, parent: AgentSession? = nil) -> AgentSession {
        AgentSession(name: name, templateId: UUID(), projectId: project.id, parentSessionId: parent?.id)
    }

    /// The outline as short words: a name, "› name" for a thread, a
    /// dispatcher's summary in brackets, "+N" for "+N more".
    private func words(_ lines: [ThreadOutline.Line]) -> [String] {
        lines.map { line in
            switch line {
            case .session(let s, .flat): return s.name
            case .session(let s, .child): return "› \(s.name)"
            case .session(let s, .dispatcher(let summary)):
                return "\(s.name) [\(summary.label)\(summary.isCollapsed ? ", folded" : "")]"
            case .more(_, let count): return "+\(count)"
            }
        }
    }

    // MARK: - Guide rail and card

    /// A selected thread's card starts past the guide rail with a seam
    /// between, for every tile size and row padding the dials reach, and
    /// only the card moves: the content's leading edge is the indent plus
    /// the row padding, as it was before the card moved.
    func testAThreadsCardStartsRightOfTheGuideRail() {
        for padding: CGFloat in [0, 4, 8, 12] {
            for tile: CGFloat in [0, 16, 24, 32, 40] {
                let shift = ThreadOutline.cardShift(rowLeadingPadding: padding, tileSize: tile)
                let cardLeading = ThreadOutline.indent + shift
                let railTrailing = ThreadOutline.guideX(rowLeadingPadding: padding, tileSize: tile) + ThreadOutline.guideWidth
                XCTAssertGreaterThan(cardLeading, railTrailing, "padding \(padding), tile \(tile)")
                XCTAssertGreaterThanOrEqual(cardLeading - railTrailing, ThreadOutline.cardGap, "padding \(padding), tile \(tile)")
                XCTAssertGreaterThanOrEqual(shift, 0)
                let contentLeading = cardLeading + (padding - shift)
                XCTAssertEqual(contentLeading, ThreadOutline.indent + padding, accuracy: 0.001)
            }
        }
    }

    // MARK: - Model

    func testParentIdIsTheCallerOrItsDispatcher() {
        let dispatcher = session("dispatch", switchboard)
        let thread = session("thread", switchboard, parent: dispatcher)
        XCTAssertEqual(ThreadOutline.parentId(forChildOpenedBy: dispatcher), dispatcher.id)
        // A thread's thread lands beside it: two levels by construction.
        XCTAssertEqual(ThreadOutline.parentId(forChildOpenedBy: thread), dispatcher.id)
    }

    func testOldWorkspaceSessionDecodesWithNoParent() throws {
        let json = """
        {"id":"\(UUID().uuidString)","name":"old","templateId":"\(UUID().uuidString)","projectId":"\(UUID().uuidString)"}
        """
        let decoded = try JSONDecoder().decode(AgentSession.self, from: Data(json.utf8))
        XCTAssertNil(decoded.parentSessionId)
    }

    func testParentRoundTripsAndATopLevelSessionEncodesNoKey() throws {
        let dispatcher = session("dispatch", switchboard)
        let thread = session("thread", switchboard, parent: dispatcher)
        let decoded = try JSONDecoder().decode(AgentSession.self, from: JSONEncoder().encode(thread))
        XCTAssertEqual(decoded.parentSessionId, dispatcher.id)
        // Nothing new lands in workspace.json for a session with no parent.
        let topLevel = try XCTUnwrap(String(data: JSONEncoder().encode(dispatcher), encoding: .utf8))
        XCTAssertFalse(topLevel.contains("parentSessionId"))
    }

    // MARK: - Two levels

    func testThreadsNestUnderTheirDispatcher() {
        let a = session("a", switchboard)
        let d = session("dispatch", switchboard)
        let t1 = session("t1", switchboard, parent: d)
        let b = session("b", switchboard)
        let t2 = session("t2", switchboard, parent: d)
        XCTAssertEqual(
            words(ThreadOutline.lines([a, d, t1, b, t2])),
            ["a", "dispatch [2 threads]", "› t1", "› t2", "b"]
        )
    }

    func testAThreadShowsFlatWhenItsParentIsMissingElsewhereOrNested() {
        let gone = session("gone", switchboard)
        let orphan = session("orphan", switchboard, parent: gone)
        let other = session("other-project", atlas)
        let crossProject = session("cross", switchboard, parent: other)
        let d = session("dispatch", switchboard)
        let t = session("t", switchboard, parent: d)
        let grandchild = session("grandchild", switchboard, parent: t)
        XCTAssertEqual(
            words(ThreadOutline.lines([orphan, crossProject, d, t, grandchild])),
            ["orphan", "cross", "dispatch [1 thread]", "› t", "grandchild"]
        )
    }

    func testWithNoParentsTheOutlineIsTheRowsAsTheyWere() {
        let rows = [session("a", switchboard), session("b", switchboard)]
        XCTAssertEqual(ThreadOutline.lines(rows), rows.map { .session($0, .flat) })
    }

    // MARK: - Extras, fold, cap

    func testInactiveThreadsJoinOnlyUnderAListedDispatcher() {
        let d = session("dispatch", switchboard)
        let live = session("live", switchboard, parent: d)
        let stopped = session("stopped", switchboard, parent: d)
        let loose = session("loose", switchboard)
        let context = ThreadOutline.Context(extras: [stopped, loose])
        XCTAssertEqual(
            words(ThreadOutline.lines([d, live], context: context)),
            ["dispatch [2 threads]", "› live", "› stopped"]
        )
    }

    func testAFoldedDispatcherHidesItsThreadsAndSummarisesThem() {
        let d = session("dispatch", switchboard)
        let t1 = session("t1", switchboard, parent: d)
        let t2 = session("t2", switchboard, parent: d)
        let t3 = session("t3", switchboard, parent: d)
        let context = ThreadOutline.Context(collapsed: [d.id], needsYou: { $0.id == t2.id })
        let lines = ThreadOutline.lines([d, t1, t2, t3], context: context)
        XCTAssertEqual(words(lines), ["dispatch [3 threads · 1 needs you, folded]"])
        if case .session(_, let role) = lines[0] {
            XCTAssertEqual(role.collapsedSubtitle, "3 threads · 1 needs you")
        }
    }

    func testSummaryOmitsNeedsYouAtZeroAndAgreesInNumber() {
        XCTAssertEqual(ThreadOutline.Summary(threads: 1, needYou: 0, isCollapsed: true).label, "1 thread")
        XCTAssertEqual(ThreadOutline.Summary(threads: 4, needYou: 2, isCollapsed: true).label, "4 threads · 2 need you")
        XCTAssertNil(ThreadOutline.Role.dispatcher(ThreadOutline.Summary(threads: 4, needYou: 0, isCollapsed: false)).collapsedSubtitle)
    }

    func testCapShowsFiveWithThoseThatNeedYouFirstThenMore() {
        let d = session("dispatch", switchboard)
        let threads = (1...8).map { session("t\($0)", switchboard, parent: d) }
        let needing: Set<String> = ["t6", "t8"]
        let context = ThreadOutline.Context(needsYou: { needing.contains($0.name) })
        XCTAssertEqual(
            words(ThreadOutline.lines([d] + threads, context: context)),
            ["dispatch [8 threads · 2 need you]", "› t6", "› t8", "› t1", "› t2", "› t3", "+3"]
        )
    }

    func testMoreExpandsToEveryThreadThenShowLessCollapsesBack() {
        let d = session("dispatch", switchboard)
        let threads = (1...8).map { session("t\($0)", switchboard, parent: d) }
        let needing: Set<String> = ["t6", "t8"]
        var context = ThreadOutline.Context(needsYou: { needing.contains($0.name) })
        var expanded: Set<UUID> = []
        let binding = Binding(get: { expanded }, set: { expanded = $0 })

        // "+3 more" clicked: all eight, same order, the toggle last.
        ThreadOutline.toggleCap(d.id, expanded: binding)
        context.expanded = expanded
        XCTAssertEqual(
            words(ThreadOutline.lines([d] + threads, context: context)),
            ["dispatch [8 threads · 2 need you]", "› t6", "› t8", "› t1", "› t2", "› t3", "› t4", "› t5", "› t7", "+3"]
        )
        // "Show less": capped again.
        ThreadOutline.toggleCap(d.id, expanded: binding)
        context.expanded = expanded
        XCTAssertEqual(
            words(ThreadOutline.lines([d] + threads, context: context)),
            ["dispatch [8 threads · 2 need you]", "› t6", "› t8", "› t1", "› t2", "› t3", "+3"]
        )
        // Per dispatcher: another dispatcher's expansion changes nothing here.
        context.expanded = [UUID()]
        XCTAssertEqual(words(ThreadOutline.lines([d] + threads, context: context)).last, "+3")
        // At or under the cap there is no toggle, expanded or not.
        context.expanded = [d.id]
        XCTAssertEqual(words(ThreadOutline.lines([d] + Array(threads.prefix(5)), context: context)).last, "› t5")
    }

    func testTheToggleReadsAsAButtonLabel() {
        XCTAssertEqual(ThreadOutline.moreLabel(count: 4), "+4 more")
        XCTAssertEqual(ThreadOutline.moreLabel(count: 4, isExpanded: true), "Show less")
        XCTAssertEqual(ThreadOutline.moreAccessibilityLabel(count: 4, isExpanded: false), "Show 4 more threads")
        XCTAssertEqual(ThreadOutline.moreAccessibilityLabel(count: 1, isExpanded: false), "Show 1 more thread")
        XCTAssertEqual(ThreadOutline.moreAccessibilityLabel(count: 4, isExpanded: true), "Show fewer threads")
    }

    func testASelectedThreadPastTheCapShowsInItsPlace() {
        let d = session("dispatch", switchboard)
        let threads = (1...8).map { session("t\($0)", switchboard, parent: d) }
        let context = ThreadOutline.Context(selectedId: threads[6].id)
        XCTAssertEqual(
            words(ThreadOutline.lines([d] + threads, context: context)),
            ["dispatch [8 threads]", "› t1", "› t2", "› t3", "› t4", "› t5", "› t7", "+2"]
        )
    }

    func testAFoldedDispatcherWithTheSelectedThreadDrawsUnfolded() {
        let d = session("dispatch", switchboard)
        let t1 = session("t1", switchboard, parent: d)
        let t2 = session("t2", switchboard, parent: d)
        var context = ThreadOutline.Context(collapsed: [d.id], selectedId: t2.id)
        XCTAssertEqual(words(ThreadOutline.lines([d, t1, t2], context: context)), ["dispatch [2 threads]", "› t1", "› t2"])
        // Selecting the dispatcher itself, or nothing, keeps it folded.
        context.selectedId = d.id
        XCTAssertEqual(words(ThreadOutline.lines([d, t1, t2], context: context)), ["dispatch [2 threads, folded]"])
        context.selectedId = nil
        XCTAssertEqual(words(ThreadOutline.lines([d, t1, t2], context: context)), ["dispatch [2 threads, folded]"])
    }

    func testToggleFoldsAndUnfoldsThroughTheStoredSet() {
        let id = UUID()
        var raw = ""
        let binding = Binding(get: { raw }, set: { raw = $0 })
        ThreadOutline.toggle(id, collapsedRaw: binding)
        XCTAssertEqual(ProjectAccordionState.decode(raw), [id])
        ThreadOutline.toggle(id, collapsedRaw: binding)
        XCTAssertEqual(ProjectAccordionState.decode(raw), [])
    }

    // MARK: - List items

    func testListItemsNestThreadsAndEndACappedFolderWithMore() {
        let d = session("dispatch", switchboard)
        let threads = (1...6).map { session("t\($0)", switchboard, parent: d) }
        let a = session("a", atlas)
        let groups = SidebarProjectGroup.make(active: [d] + threads + [a], projects: [atlas, switchboard])
        let items = SidebarProjectGroupItem.items(groups, collapsed: [])
        let shape: [String] = items.map {
            switch $0 {
            case .spacer: return "-"
            case .header(let g, _): return g.name
            case .row(let s, _, .child): return "› \(s.name)"
            case .row(let s, _, _): return s.name
            case .threadMore(_, let count, _): return "+\(count)"
            case .idleFold: return "idle"
            }
        }
        XCTAssertEqual(shape, ["atlas-api", "a", "-", "switchboard", "dispatch", "› t1", "› t2", "› t3", "› t4", "› t5", "+1"])
        // "+M more" is no project drop slot, and takes no cascade index.
        let slots = ProjectDragReflow.slots(groups: groups, items: items)
        XCTAssertNil(slots[items.last!.id])
        XCTAssertEqual(slots["header-\(switchboard.id.uuidString)"]?.slotCount, 7)
        XCTAssertEqual(SidebarProjectGroupItem.cascade(items, start: 0).rows.count, 7)

        // With a two-line "needs you" header, the header slot grows and the
        // threads keep their slots under it; "+M more" still takes none.
        let tall = ProjectAccordionHeader.height(.sidebar, needYouCount: 1)
        let tallSlots = ProjectDragReflow.slots(groups: groups, items: items) { _ in SessionDragReflow.rowHeight } headerHeight: {
            $0.projectId == self.switchboard.id ? tall : ProjectAccordionHeader.height(.sidebar)
        }
        XCTAssertGreaterThan(tall, ProjectAccordionHeader.height(.sidebar))
        XCTAssertEqual(tallSlots["header-\(switchboard.id.uuidString)"]?.height, tall)
        XCTAssertEqual(tallSlots["header-\(switchboard.id.uuidString)"]?.slotCount, 7)
        XCTAssertEqual(tallSlots[threads[4].id.uuidString].map { [$0.slot, $0.slotCount] }, [6, 7])
        XCTAssertNil(tallSlots[items.last!.id])
    }
}

/// The "Demo threads" toggle (`DispatcherDemo`) draws an invented dispatcher
/// in the list only: the store, and so workspace.json, never sees it.
@MainActor
final class DispatcherDemoTests: XCTestCase {
    private func encoded(_ store: WorkspaceStore) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(WorkspacePersistence.State(projects: store.projects, sessions: store.sessions))
    }

    func testDemoNeverReachesTheStoreOrItsFile() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dispatcher-demo-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let project = Project(name: "switchboard", rootPath: "~/Code/switchboard")
        let thread = AgentSession(name: "reconnect race", templateId: AgentTemplate.claudeCode.id, projectId: project.id)
        WorkspacePersistence.save(WorkspacePersistence.State(projects: [project], sessions: [thread]), to: dir)
        let file = dir.appendingPathComponent("workspace.json")

        // The store's own load-time write lands first; the baseline is the
        // file as it settles.
        let store = WorkspaceStore(testingStateDirectory: dir)
        await store.flushPersistenceForTesting()
        let fileBefore = try Data(contentsOf: file)
        let before = try encoded(store)
        let persistsBefore = store.persistCallCount

        // The demo toggle on, in an isolated suite, and the list's own
        // transform applied the way `RecentsListView` applies it.
        let suiteName = "dispatcher-demo-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(true, forKey: DispatcherDemo.key)
        XCTAssertTrue(DispatcherDemo.isOn(defaults: defaults))
        let sections = SidebarSessionSections(pinned: [], active: store.sessions, inactive: [], archived: [])
        let shown = DispatcherDemo.apply(to: sections, projects: store.projects, collapsedProjects: [])

        // Drawn: a dispatcher with six threads, under the project with threads.
        XCTAssertEqual(shown.active.count, 1 + 7)
        XCTAssertTrue(shown.active.dropFirst().allSatisfy { $0.projectId == project.id })
        let lines = ThreadOutline.lines(shown.active)
        XCTAssertTrue(lines.contains(.more(dispatcherId: DispatcherDemo.dispatcherId, count: 1)))

        // Stored: nothing changed, nothing was written.
        await store.flushPersistenceForTesting()
        XCTAssertEqual(try encoded(store), before)
        XCTAssertEqual(store.persistCallCount, persistsBefore)
        XCTAssertEqual(try Data(contentsOf: file), fileBefore)
        XCTAssertFalse(store.sessions.contains { DispatcherDemo.indicator(for: $0.id) != nil })
    }
}
