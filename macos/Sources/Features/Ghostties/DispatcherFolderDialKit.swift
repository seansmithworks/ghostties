import SwiftUI
#if DEBUG
import DialkitmacOS
#endif

// MARK: - "Dispatcher folder" panel (DEBUG only)
//
// One toggle, "Demo threads", so the dispatcher outline (`ThreadOutline`) can
// be seen in Dev before anything opens a real nested thread. On, the one-view
// list draws an invented dispatcher with six threads under the first project
// that has threads. The demo lives only in the list's drawn sections
// (`RecentsListView`): it is never added to `WorkspaceStore`, so it can never
// reach workspace.json. A Release build has none of it.
#if DEBUG
enum DispatcherDemo {
    /// The toggle, in `SidebarDialTuning.store`.
    static let key = "ghostties.sidebar.dispatcherDemo"

    static func isOn(defaults: UserDefaults = SidebarDialTuning.store) -> Bool {
        defaults.bool(forKey: key)
    }

    /// Fixed ids, so the rows keep their identity across redraws.
    private static func id(_ tail: Int) -> UUID {
        UUID(uuidString: String(format: "0D15C0DE-0000-4000-8000-%012ld", tail))!
    }

    static let dispatcherId = id(1)

    /// The dispatcher and its threads: one needs you, two working, three
    /// done, so the cap shows "+1 more".
    private static let cast: [(name: String, indicator: SessionIndicatorState)] = [
        ("dispatch: beta.29", .processing),
        ("sparkle feed fix", .processing),
        ("notarize step", .needsAttention),
        ("changelog draft", .idle),
        ("appcast diff", .processing),
        ("dmg background", .idle),
        ("release checklist", .idle),
    ]

    private static let indicators: [UUID: SessionIndicatorState] = Dictionary(
        uniqueKeysWithValues: cast.enumerated().map { (id($0.offset + 1), $0.element.indicator) }
    )

    /// A demo thread's indicator; nil for every real session.
    static func indicator(for id: UUID) -> SessionIndicatorState? {
        indicators[id]
    }

    /// The demo's sessions, in `projectId`.
    static func sessions(projectId: UUID) -> [AgentSession] {
        cast.enumerated().map { index, entry in
            AgentSession(
                id: id(index + 1),
                name: entry.name,
                templateId: AgentTemplate.claudeCode.id,
                projectId: projectId,
                isNamePinned: true,
                parentSessionId: index == 0 ? nil : dispatcherId
            )
        }
    }

    /// The project the demo draws under: the first listed project with
    /// threads, preferring an unfolded one; else the first project; else
    /// one no project has, which the list shows as its own "Unknown" group.
    static func hostProjectId(active: [AgentSession], projects: [Project], collapsedProjects: Set<UUID>) -> UUID {
        let withThreads = SidebarProjectGroup.make(active: active, projects: projects)
            .filter { !$0.isEmpty }
            .compactMap(\.projectId)
        return withThreads.first { !collapsedProjects.contains($0) }
            ?? withThreads.first
            ?? projects.first?.id
            ?? id(0)
    }

    /// `sections` with the demo added to Active. Pure: `sections` and the
    /// store behind it are untouched.
    static func apply(
        to sections: SidebarSessionSections, projects: [Project], collapsedProjects: Set<UUID>
    ) -> SidebarSessionSections {
        let host = hostProjectId(active: sections.active, projects: projects, collapsedProjects: collapsedProjects)
        return SidebarSessionSections(
            pinned: sections.pinned,
            active: sections.active + sessions(projectId: host),
            inactive: sections.inactive,
            archived: sections.archived
        )
    }
}

@available(macOS 14, *)
struct DispatcherFolderDialKitTuningModel: Codable, Equatable {
    var demoThreads: Bool
}

@available(macOS 14, *)
@MainActor
enum DispatcherFolderDialPanel: FocusedDialPanel {
    typealias Model = DispatcherFolderDialKitTuningModel

    static let name = "Dispatcher folder"
    static let resetLabel = "Reset dispatcher folder"
    static var resetKeys: [String] { [DispatcherDemo.key] }

    static func read(_ defaults: UserDefaults) -> Model {
        Model(demoThreads: DispatcherDemo.isOn(defaults: defaults))
    }

    static func write(_ defaults: UserDefaults, from old: Model, to new: Model) {
        guard old.demoThreads != new.demoThreads else { return }
        defaults.set(new.demoThreads, forKey: DispatcherDemo.key)
    }

    static var controls: [DialControl<Model>] {
        [.toggle("demoThreads", keyPath: \.demoThreads, label: "Demo threads")]
    }
}
#endif
