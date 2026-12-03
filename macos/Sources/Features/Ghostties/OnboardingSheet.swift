import AppKit
import SwiftUI

/// First-launch welcome sheet. Presented once, on fresh install, over the
/// sidebar in any mode (`onboardingSheet()`). Dismissed via the "Get started" button, after which
/// `ghostties.hasSeenOnboarding` is set so it never appears again.
@MainActor
struct OnboardingSheet: View {
    let onDismiss: () -> Void

    @ChromeScheme private var colorScheme

    private let buildVersion: String = {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
    }()

    private let buildNumber: String = {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
    }()

    private let buildDate: String = {
        guard let execPath = Bundle.main.executablePath,
              let attrs = try? FileManager.default.attributesOfItem(atPath: execPath),
              let modDate = attrs[.modificationDate] as? Date else {
            return "Unknown"
        }
        let fmt = DateFormatter()
        fmt.dateStyle = .medium
        fmt.timeStyle = .none
        fmt.locale = Locale(identifier: "en_US")
        return fmt.string(from: modDate)
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: Space.s12) {
                    Text("Use the sidebar to manage multiple repos, agent threads, and terminals, all in one window.")
                        .typeRamp(.body)
                        .foregroundStyle(.primary)

                    Text("Built on top of Ghostty.")
                        .typeRamp(.body)
                        .foregroundStyle(.secondary)

                    Text("Ghostties is in active development. Features may change.")
                        .typeRamp(.label)
                        .foregroundStyle(.secondary)

                    VStack(alignment: .leading, spacing: Space.s4) {
                        HStack(spacing: Space.s4) {
                            Text("Feedback:")
                                .typeRamp(.label)
                                .foregroundStyle(.secondary)
                            Link("Report an issue", destination: URL(string: "https://github.com/SeanSmithWorks/ghostties/issues")!)
                                .typeRamp(.label)
                        }

                        HStack(spacing: Space.s4) {
                            Text("GitHub:")
                                .typeRamp(.label)
                                .foregroundStyle(.secondary)
                            Link("github.com/SeanSmithWorks/ghostties", destination: URL(string: "https://github.com/SeanSmithWorks/ghostties")!)
                                .typeRamp(.label)
                        }
                    }

                    Text("Version \(buildVersion) (build \(buildNumber)) · Updated \(buildDate)")
                        .typeRamp(.caption)
                        .foregroundStyle(ChromeTheme.active(colorScheme).inkSecondaryColor)
                }
                .padding(Space.s24)
            }

            Divider()

            footer
        }
        .frame(width: 420, height: 480)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            Text("Welcome to Ghostties")
                .typeRamp(.heading, .semibold)

            Text("Ghostty + workspace + agents")
                .typeRamp(.label)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, Space.s24)
        .padding(.vertical, Space.s12)
    }

    private var footer: some View {
        HStack {
            Spacer()
            Button("Get started") {
                onDismiss()
            }
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, Space.s24)
        .padding(.vertical, Space.s12)
    }
}

extension View {
    /// Presents `OnboardingSheet` until `ghostties.hasSeenOnboarding` is set.
    /// Applied to the sidebar in every mode (project-first and task-first), so
    /// first run never depends on which mode the sidebar is in. Builds that
    /// must not show it set `ghostties.hasSeenOnboarding` first: the demo seed
    /// via `defaults write`, UI tests via `-ghostties.hasSeenOnboarding YES`.
    func onboardingSheet() -> some View {
        modifier(OnboardingSheetModifier())
    }
}

private struct OnboardingSheetModifier: ViewModifier {
    @AppStorage("ghostties.hasSeenOnboarding", store: AppDefaults.store) private var hasSeenOnboarding = false

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(
            get: { !hasSeenOnboarding },
            set: { _ in }
        )) {
            OnboardingSheet {
                hasSeenOnboarding = true
            }
        }
    }
}
