import XCTest
import SwiftUI
import AppKit
@testable import Ghostty

/// The Settings preview strip is as tall as the rows it shows: at every
/// Icons option, in both Text options, it is at least as tall as the sidebar
/// content plus the traffic-light header, so no row is cut.
@MainActor
final class SettingsPreviewStripHeightTests: XCTestCase {
    /// Traffic lights: 12 above, 9 tall, 10 below (`SettingsPreviewStrip`).
    private let headerHeight: CGFloat = 12 + 9 + 10

    private func fixtureProjects() -> [SettingsPreviewProject] {
        let kinds: [SessionStatusGlyphKind] = [.needsInput, .working, .done]
        let threads = kinds.enumerated().map {
            SettingsPreviewProject.Thread(id: UUID(), name: "Thread \($0.offset + 1)", kind: $0.element)
        }
        return [
            SettingsPreviewProject(id: UUID(), name: "Alpha", monogram: "A", icon: nil, isSelected: true, threads: threads),
            SettingsPreviewProject(id: UUID(), name: "Beta", monogram: "B", icon: nil, isSelected: false, threads: []),
            SettingsPreviewProject(id: UUID(), name: "Gamma", monogram: "G", icon: nil, isSelected: false, threads: []),
        ]
    }

    private func fittingHeight<V: View>(_ view: V) -> CGFloat {
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 640, height: 2000)
        host.layoutSubtreeIfNeeded()
        return host.fittingSize.height
    }

    func testStripIsAtLeastAsTallAsItsRowsAtEveryIconSize() {
        let projects = fixtureProjects()
        let palette = SettingsPreviewStrip<SettingsPreviewSidebar>.Palette(chrome: .gray, canvas: .black, text: .white, accents: [])
        for icons in SidebarRowIcons.allCases {
            for text in SidebarRowText.allCases {
                let sidebar = SettingsPreviewSidebar(projects: projects, icons: icons, text: text)
                let content = headerHeight + fittingHeight(sidebar)
                let strip = fittingHeight(SettingsPreviewStrip(palette: palette) {
                    SettingsPreviewSidebar(projects: projects, icons: icons, text: text)
                })
                XCTAssertGreaterThanOrEqual(strip, content, "strip \(strip)pt is shorter than its content \(content)pt at icons=\(icons) text=\(text)")
            }
        }
    }
}
