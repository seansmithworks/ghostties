import AppKit
import GhosttiesCore

/// A clip as one picture: the frames that tell it, in order, each with its
/// time. An agent can look at a picture and not at a video.
enum PointClipSheet {
    private static let columns = 4
    private static let frameWidth: CGFloat = 480
    private static let gap = Space.s12
    private static let captionHeight: CGFloat = 28

    /// Where clips are kept: a cache, so macOS clears it when space runs low.
    /// Until then they go after a week.
    static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent(Bundle.main.bundleIdentifier ?? "Ghostties", isDirectory: true)
        .appendingPathComponent("Clips", isDirectory: true)

    /// Draws and saves the sheet. Its path, or nil when there is nothing to
    /// draw or nowhere to put it.
    ///
    /// Not for the main thread: a long clip takes a while to draw.
    static func write(_ frames: [PointRecorder.Frame], for clip: PointNote.Clip, to folder: URL = folder) -> String? {
        guard let jpeg = draw(PointRecorder.telling(frames, moments: clip.moments.map(\.at))) else { return nil }
        let file = folder.appendingPathComponent("clip-\(UUID().uuidString.prefix(8).lowercased()).jpg")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            prune(folder)
            try jpeg.write(to: file, options: .atomic)
            return file.path
        } catch {
            NSLog("[BrowserPoint] could not save a clip: %@", error.localizedDescription)
            return nil
        }
    }

    static func prune(_ folder: URL, now: Date = Date()) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where file.lastPathComponent.hasPrefix("clip-") && file.pathExtension == "jpg" {
            guard let made = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  now.timeIntervalSince(made) > 7 * 24 * 60 * 60 else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    static func draw(_ frames: [PointRecorder.Frame]) -> Data? {
        let pictures = frames.compactMap { frame in NSBitmapImageRep(data: frame.jpeg).map { (frame.at, $0) } }
        guard let first = pictures.first?.1, first.pixelsWide > 0 else { return nil }
        let height = (frameWidth * CGFloat(first.pixelsHigh) / CGFloat(first.pixelsWide)).rounded()
        let across = min(columns, pictures.count)
        let down = (pictures.count + across - 1) / across
        let cell = CGSize(width: frameWidth + gap, height: height + captionHeight + gap)
        guard let sheet = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(cell.width * CGFloat(across) + gap), pixelsHigh: Int(cell.height * CGFloat(down) + gap),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: sheet) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: sheet.pixelsWide, height: sheet.pixelsHigh).fill()
        let caption: [NSAttributedString.Key: Any] = [
            .font: TypeRole.heading.nsFont(.medium),
            .foregroundColor: NSColor.black,
        ]
        for (index, (at, picture)) in pictures.enumerated() {
            let x = gap + CGFloat(index % across) * cell.width
            // From the top: AppKit counts up from the bottom.
            let top = CGFloat(sheet.pixelsHigh) - gap - CGFloat(index / across) * cell.height
            ("\(index + 1)   \(String(format: "%.1f s", at))" as NSString)
                .draw(at: NSPoint(x: x, y: top - captionHeight + 4), withAttributes: caption)
            // A page that was resized mid-clip keeps its shape.
            let scale = min(frameWidth / CGFloat(picture.pixelsWide), height / CGFloat(picture.pixelsHigh))
            let size = CGSize(width: CGFloat(picture.pixelsWide) * scale, height: CGFloat(picture.pixelsHigh) * scale)
            picture.draw(in: NSRect(x: x, y: top - captionHeight - size.height, width: size.width, height: size.height))
        }
        context.flushGraphics()
        return sheet.representation(using: .jpeg, properties: [.compressionFactor: 0.8])
    }
}
