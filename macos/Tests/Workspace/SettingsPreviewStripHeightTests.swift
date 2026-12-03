import XCTest
import SwiftUI
import AppKit
@testable import Ghostty

/// The Settings preview strip is one constant height, the tallest content
/// across every Icons x Text option: no option cuts a row, and the controls
/// below the strip never move. The Appearance sketch gets the same rule.
@MainActor
final class SettingsPreviewStripHeightTests: XCTestCase {
    private typealias Strip<V: View> = SettingsPreviewStrip<V>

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

    private func fittingHeight<V: View>(_ view: V, width: CGFloat) -> CGFloat {
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: width, height: 2000)
        host.layoutSubtreeIfNeeded()
        return host.fittingSize.height
    }

    private func palette<V: View>(_: V.Type) -> SettingsPreviewStrip<V>.Palette {
        .init(chrome: .gray, canvas: .black, text: .white, accents: [])
    }

    func testStripHeightIsConstantAndNeverShorterThanItsRows() {
        let projects = fixtureProjects()
        let contentHeight = SettingsPreviewSidebar.tallestHeight()
        XCTAssertEqual(contentHeight, SettingsPreviewSidebar.tallestHeight(projects: projects), "fixture is not the fullest sample")
        let expected = Strip<SettingsPreviewSidebar>.height(contentHeight: contentHeight)
        var heights = Set<CGFloat>()
        for icons in SidebarRowIcons.allCases {
            for text in SidebarRowText.allCases {
                let strip = fittingHeight(
                    SettingsPreviewStrip(palette: palette(SettingsPreviewSidebar.self), contentHeight: contentHeight) {
                        SettingsPreviewSidebar(projects: projects, icons: icons, text: text)
                    },
                    width: 640
                )
                let rows = fittingHeight(
                    SettingsPreviewSidebar(projects: projects, icons: icons, text: text),
                    width: Strip<SettingsPreviewSidebar>.sidebarWidth
                )
                let needed = Strip<SettingsPreviewSidebar>.height(contentHeight: rows)
                XCTAssertGreaterThanOrEqual(strip, needed, "strip \(strip)pt is shorter than its content \(needed)pt at icons=\(icons) text=\(text)")
                XCTAssertEqual(
                    SettingsPreviewSidebar.height(projects: projects, icons: icons, text: text), rows, accuracy: 0.5,
                    "row metrics disagree with the rendered rows at icons=\(icons) text=\(text)"
                )
                heights.insert(strip)
            }
        }
        XCTAssertEqual(heights, [expected], "strip height varies with the options: \(heights.sorted())")
        print("STRIP HEIGHT \(expected)pt (content \(contentHeight)pt)")
    }

    func testAppearanceSketchFitsTheSameWayWithBottomPadding() {
        let sketch = SettingsPreviewSidebarSketch(ink: .black, inkSecondary: .gray)
        let rendered = fittingHeight(sketch, width: Strip<SettingsPreviewSidebarSketch>.sidebarWidth)
        XCTAssertGreaterThanOrEqual(SettingsPreviewSidebar.tallestHeight(), SettingsPreviewSidebarSketch.height)
        XCTAssertEqual(SettingsPreviewSidebarSketch.height, rendered, accuracy: 0.5, "sketch metrics disagree with the render")
        let contentHeight = SettingsPreviewSidebar.tallestHeight()
        let strip = fittingHeight(
            SettingsPreviewStrip(palette: palette(SettingsPreviewSidebarSketch.self), contentHeight: contentHeight) { sketch },
            width: 640
        )
        XCTAssertEqual(strip, Strip<SettingsPreviewSidebar>.height(contentHeight: contentHeight), "Appearance strip differs from the other panes")
        XCTAssertGreaterThanOrEqual(strip - Strip<SettingsPreviewSidebarSketch>.height(contentHeight: rendered), Strip<SettingsPreviewSidebarSketch>.bottomPadding, "no bottom padding under the last bar")
        print("SKETCH STRIP HEIGHT \(strip)pt")
    }
}
