import SwiftUI

/// Review zone — work completed by an agent, awaiting human sign-off.
///
/// Renders tasks whose status is `.review`: the agent has finished but the
/// human hasn't approved. This zone is always visible as a thin header when
/// empty; the body collapses so the sidebar does not thrash as tasks move
/// through the review gate (spatial stability, brief §4).
///
/// Promoted from a sub-lane of ArchiveZoneView in the six-zone parity layout
/// (feat/six-zone-parity). Now a first-class zone between Needs You and Graveyard.
struct ReviewZoneView: View {
    @ObservedObject var taskStore: TaskStore
    /// SEA-213: observe at zone level so individual TaskRowViews don't each
    /// hold an independent @ObservedObject on the singleton.
    @ObservedObject private var router = RowClickRouter.shared

    private var rows: [TaskItem] {
        taskStore.review
    }

    @ChromeScheme private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header

            if !rows.isEmpty {
                VStack(spacing: 0) {
                    ForEach(rows) { task in
                        TaskRowView(
                            task: task,
                            style: .compact,
                            isHitTestBlocked: router.hitTestingBlockedTaskIds.contains(task.id),
                            rowError: router.taskRowErrors[task.id]
                        )
                        Divider()
                            .overlay(Color.primary.opacity(0.06))
                    }
                }
            }
        }
        .padding(.vertical, Space.s4)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: Space.s8) {
            Image(systemName: "checkmark.circle")
                .font(.icon(10, weight: .semibold))
                .foregroundStyle(Color(nsColor: .tertiaryLabelColor))

            Text("Review".uppercased())
                .typeRamp(.label, .medium)
                .foregroundStyle(ChromeTheme.active(colorScheme).inkSecondaryColor)

            Text("· \(rows.count)")
                .typeRamp(.monoLabel)
                .foregroundStyle(ChromeTheme.active(colorScheme).inkSecondaryColor)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, TaskRowMetrics.horizontalPadding)
        .padding(.vertical, Space.s4)
    }
}
