import SwiftUI
import GhosttiesMCPClient

/// Settings > MCP Sources: external MCP sources (Linear, Sentry, GitHub...).
///
/// Lists currently-configured sources with a status dot, exposes "Add MCP
/// Source" that opens a sheet, and allows per-row delete. Non-secret config is
/// written to `.ghostties/mcp-sources.json`; API keys go to the Keychain.
@MainActor
struct MCPSourceSettingsView: View {
    @StateObject private var store = MCPSourceSettingsStore()
    @State private var showAddSheet = false
    @State private var editingSource: MCPSource?
    @State private var pendingDelete: MCPSource?

    var body: some View {
        Form {
            if let loadError = store.loadError {
                Section {
                    errorBanner(loadError)
                }
            }

            Section {
                if store.sources.isEmpty {
                    emptyState
                } else {
                    ForEach(store.sources) { source in
                        MCPSourceRow(
                            source: source,
                            status: store.status(for: source.id),
                            onEdit: { editingSource = source },
                            onDelete: { pendingDelete = source }
                        )
                    }
                }
            } header: {
                Text("Sources")
            } footer: {
                HStack(alignment: .top) {
                    Text("Connect external services (Linear, Sentry, GitHub Issues) so their tickets appear in your Inbox lane.")
                        .typeRamp(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: Space.s8)
                    Button("Add MCP Source\u{2026}") {
                        showAddSheet = true
                    }
                    .keyboardShortcut("n", modifiers: .command)
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showAddSheet) {
            AddMCPSourceSheet(
                store: store,
                existing: nil,
                onClose: { showAddSheet = false }
            )
        }
        .sheet(item: $editingSource) { source in
            AddMCPSourceSheet(
                store: store,
                existing: source,
                onClose: { editingSource = nil }
            )
        }
        .confirmationDialog(
            pendingDelete.map { "Remove \"\($0.name)\"?" } ?? "",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { source in
            Button("Remove", role: .destructive) {
                delete(source)
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: { _ in
            Text("This removes the configuration and any stored API key from your Keychain. You can re-add the source later.")
        }
    }

    // MARK: - Sections

    private var emptyState: some View {
        VStack(spacing: Space.s12) {
            Image(systemName: "link.badge.plus")
                .font(.icon(28, weight: .light))
                .foregroundStyle(.tertiary)
            Text("No MCP sources yet")
                .typeRamp(.body, .medium)
            Text("Add a source to pull real tickets into your sidebar.")
                .typeRamp(.label)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Space.s24)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: Space.s8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text("Couldn't load mcp-sources.json: \(message)")
                .typeRamp(.label)
                .foregroundStyle(.secondary)
            Spacer()
        }
    }

    // MARK: - Actions

    private func delete(_ source: MCPSource) {
        do {
            try store.delete(id: source.id)
        } catch {
            // Surface via loadError banner — reload() will set it if save fails.
            store.reload()
        }
        pendingDelete = nil
    }
}

// MARK: - Row

@MainActor
private struct MCPSourceRow: View {
    let source: MCPSource
    let status: MCPSourceSettingsStore.SourceStatus
    let onEdit: () -> Void
    let onDelete: () -> Void

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: Space.s12) {
            statusDot

            VStack(alignment: .leading, spacing: Space.s2) {
                Text(source.name)
                    .typeRamp(.body, .medium)
                Text(subtitle)
                    .typeRamp(.monoLabel)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            if isHovering {
                Button("Edit", action: onEdit)
                    .buttonStyle(.borderless)
                    .typeRamp(.label)
                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("Remove source")
            }
        }
        .padding(.vertical, Space.s2)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onTapGesture(count: 2, perform: onEdit)
    }

    private var statusDot: some View {
        Circle()
            .fill(dotColor)
            .frame(width: 8, height: 8)
            .help(dotHelp)
    }

    private var dotColor: Color {
        switch status {
        case .untested: return Color.secondary.opacity(0.5)
        case .connected: return .green
        case .error: return .red
        }
    }

    private var dotHelp: String {
        switch status {
        case .untested: return "Not tested yet"
        case .connected: return "Connected"
        case .error(let reason): return "Error: \(reason)"
        }
    }

    private var subtitle: String {
        var parts: [String] = [source.transport.rawValue]
        parts.append(source.endpoint)
        if let args = source.args, !args.isEmpty {
            parts.append(args.joined(separator: " "))
        }
        return parts.joined(separator: "  ·  ")
    }
}
