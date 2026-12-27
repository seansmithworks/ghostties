import QuickLookUI

/// The hover card's file in the system's Quick Look panel, zoomed out of the
/// card.
@MainActor
final class LinkQuickLook: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    /// What the panel shows, from Expand until it closes. The panel itself
    /// holds neither its data source nor its delegate.
    private(set) static var current: LinkQuickLook?

    /// The terminal it was opened from.
    private weak var view: Ghostty.SurfaceView?
    private let file: URL
    /// The card, on screen.
    private let source: NSRect
    /// Holds a web image's copy, which goes when this does.
    private let copyFolder: URL?

    /// Any local file, or a web image the card has fetched.
    static func canShow(_ shown: LinkHoverPreviewModel.Presentation) -> Bool {
        shown.hit.target.url.isFileURL || shown.content.pixelSize != nil
    }

    /// Copies of web images, this app's own.
    nonisolated static let copies = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(Bundle.main.bundleIdentifier ?? "ghostties").quick-look")

    /// Removes the copies left by a quit with the panel open. For launch.
    nonisolated static func removeOldCopies() { try? FileManager.default.removeItem(at: copies) }

    /// Nil when `canShow` is false, or there is no writing the copy.
    init?(_ shown: LinkHoverPreviewModel.Presentation, from source: NSRect, view: Ghostty.SurfaceView? = nil) {
        self.source = source
        self.view = view
        let url = shown.hit.target.url
        if url.isFileURL {
            file = url
            copyFolder = nil
        } else {
            guard case let .image(preview) = shown.content, let data = preview.data else { return nil }
            let folder = Self.copies.appendingPathComponent(UUID().uuidString)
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

    /// Opens the panel on this, or turns an open one to it.
    fileprivate func show(from view: Ghostty.SurfaceView, in panel: QLPreviewPanel) {
        // Alive until the panel has let go of it.
        let last = Self.current
        Self.current = self
        // The panel looks for its controller up from the first responder, and
        // closing it gives the keyboard back to the same view.
        view.window?.makeFirstResponder(view)
        panel.makeKeyAndOrderFront(nil)
        // Already up: it won't ask the same view again, nor another until later.
        panel.updateController()
        if panel.currentController as AnyObject? === view {
            control(panel)
            panel.reloadData()
        }
        withExtendedLifetime(last) {}
    }

    fileprivate func isFrom(_ view: Ghostty.SurfaceView) -> Bool { self.view === view }

    fileprivate func control(_ panel: QLPreviewPanel) {
        panel.dataSource = self
        panel.delegate = self
    }

    /// Lets the panel go of this and closes it, unless it is showing another.
    fileprivate static func end(_ panel: QLPreviewPanel, for view: Ghostty.SurfaceView) {
        panel.dataSource = nil
        panel.delegate = nil
        guard current?.isFrom(view) == true else { return }
        current = nil
        if panel.isVisible { panel.orderOut(nil) }
    }
}

extension Ghostty.SurfaceView {
    /// The card's Expand button, and Command-Y.
    func expandLinkPreview() {
        guard let window, let shown = linkPreview.presentation,
              let look = LinkQuickLook(
                shown, from: linkPreview.cardFrame().map(window.convertToScreen) ?? .zero, view: self),
              let panel = QLPreviewPanel.shared()
        else { return }
        look.show(from: self, in: panel)
        linkPreview.dismiss()
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        LinkQuickLook.current?.isFrom(self) == true
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { LinkQuickLook.current?.control(panel) }

    /// The panel closed, or the keyboard went to something with no preview.
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { LinkQuickLook.end(panel, for: self) }
}
