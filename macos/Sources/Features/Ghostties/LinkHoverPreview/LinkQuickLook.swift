import QuickLookUI

/// The hover card's file in the system's Quick Look panel, zoomed out of the
/// card. Lives from Expand until the panel closes.
@MainActor
final class LinkQuickLook: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    private let file: URL
    /// The card, on screen.
    private let source: NSRect
    /// Holds a web image's copy, which goes when this does.
    private let copyFolder: URL?

    /// Any local file, or a web image the card has fetched.
    static func canShow(_ shown: LinkHoverPreviewModel.Presentation) -> Bool {
        shown.hit.target.url.isFileURL || shown.content.pixelSize != nil
    }

    /// Nil when `canShow` is false, or there is no writing the copy.
    init?(_ shown: LinkHoverPreviewModel.Presentation, from source: NSRect) {
        self.source = source
        let url = shown.hit.target.url
        if url.isFileURL {
            file = url
            copyFolder = nil
        } else {
            guard case let .image(preview) = shown.content, let data = preview.data else { return nil }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ghostties-\(UUID().uuidString)")
            // The panel's title. A name can decode to a path, or be too long.
            let name = url.lastPathComponent.replacingOccurrences(of: "/", with: "-").suffix(60)
            file = folder.appendingPathComponent(String(name))
            copyFolder = folder
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try data.write(to: file)
            } catch {
                try? FileManager.default.removeItem(at: folder)
                return nil
            }
        }
    }

    deinit {
        if let copyFolder { try? FileManager.default.removeItem(at: copyFolder) }
    }

    /// Command keys pressed in the panel. AppKit offers those it doesn't take
    /// to the main window as well, where Command-V would paste into the
    /// terminal behind and Command-W close it. True when `event` stops here.
    func consumes(_ event: NSEvent) -> Bool {
        guard let panel = event.window as? QLPreviewPanel, event.modifierFlags.contains(.command) else { return false }
        switch event.type {
        case .keyUp:
            return true
        case .keyDown:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "q", "h":
                return false
            case "y", "w":
                if !event.isARepeat { panel.close() }
            default:
                _ = panel.performKeyEquivalent(with: event)
            }
            return true
        default:
            return false
        }
    }

    // MARK: Panel

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { 1 }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! { file as NSURL }

    /// Zero fades the panel instead.
    func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: QLPreviewItem!) -> NSRect {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .zero : source
    }
}

extension Ghostty.SurfaceView {
    /// The card's Expand button, and Command-Y.
    func expandLinkPreview() {
        guard let window, let shown = linkPreview.presentation,
              let look = LinkQuickLook(shown, from: linkPreview.cardFrame().map(window.convertToScreen) ?? .zero),
              let panel = QLPreviewPanel.shared()
        else { return }
        linkQuickLook = look
        // The panel looks for its controller up from the first responder, and
        // closing it gives the keyboard back to the same view.
        window.makeFirstResponder(self)
        panel.makeKeyAndOrderFront(nil)
        // Already up, and ours: it won't ask again.
        if panel.currentController as AnyObject? === self {
            beginPreviewPanelControl(panel)
            panel.reloadData()
        }
        linkPreview.dismiss()
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { linkQuickLook != nil }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = linkQuickLook
        panel.delegate = linkQuickLook
    }

    /// The panel closed, or the keyboard went to something with no preview.
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        linkQuickLook = nil
        if panel.isVisible { panel.orderOut(nil) }
    }
}
