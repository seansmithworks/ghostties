import SwiftUI

/// A dismissible inline callout card for the sidebar.
///
/// Visual treatment matches `PinMigrationNoticeBanner` — terracotta-tinted
/// rounded rect, icon column left-aligned with sidebar row icons, body text,
/// trailing X dismiss button with hover feedback.
///
/// Use for one-off contextual notices that the user can dismiss permanently.
struct SidebarCalloutCard: View {
    let iconName: String
    let message: String
    let onDismiss: () -> Void

    @State private var isCloseHovered = false

    var body: some View {
        HStack(alignment: .top, spacing: WorkspaceLayout.sidebarIconLabelSpacing) {
            Image(systemName: iconName)
                .font(.icon(12, weight: .semibold))
                .foregroundStyle(WorkspaceLayout.waitingTerracotta)
                .frame(width: WorkspaceLayout.sidebarIconColumnWidth, alignment: .center)
                .padding(.top, 1)

            Text(message)
                .typeRamp(.label)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.icon(8, weight: .semibold))
                    .frame(width: 16, height: 16)
                    .background(
                        RoundedRectangle(cornerRadius: Radius.r4)
                            .fill(isCloseHovered ? Color.primary.opacity(0.10) : .clear)
                    )
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .onHover { isCloseHovered = $0 }
            .accessibilityLabel("Dismiss notice")
        }
        .padding(.leading, WorkspaceLayout.sidebarRowLeadingPadding)
        .padding(.trailing, Space.s8)
        .padding(.vertical, Space.s8)
        .background(
            RoundedRectangle(cornerRadius: Radius.r8)
                .fill(WorkspaceLayout.waitingTerracotta.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: Radius.r8)
                .stroke(WorkspaceLayout.waitingTerracotta.opacity(0.18), lineWidth: 0.5)
        )
        .accessibilityElement(children: .combine)
    }
}
