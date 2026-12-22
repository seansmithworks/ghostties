import XCTest
import AppKit
import GhosttyKit
@testable import Ghostty

/// The pointer drives the hover card: what it looks up, when, and what it
/// fetches. The last test goes through a live terminal surface.
@MainActor
final class LinkHoverPreviewTests: XCTestCase {
    private static var apps: [Ghostty.App] = []
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LinkHoverPreviewTests-\(UUID().uuidString)")
            .standardizedFileURL
        try FileManager.default.createDirectory(at: root.appendingPathComponent("shots"), withIntermediateDirectories: true)
        try Self.png().write(to: root.appendingPathComponent("shots/graph-1440-light.png"))
        RecordingProtocol.reset()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    private static func png() throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 40, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    private func waitUntil(_ timeout: TimeInterval = 10, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { return false }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return true
    }

    private func settle(_ seconds: Double = 0.3) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    // MARK: Model

    private final class Screen {
        var link: String?
        var lookups = 0
    }

    private func makeModel() -> LinkHoverPreviewModel {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RecordingProtocol.self]
        return LinkHoverPreviewModel(dwell: 0.05, loader: LinkPreviewLoader(configuration: config))
    }

    private func move(_ model: LinkHoverPreviewModel, _ screen: Screen, x: CGFloat = 1, commandHeld: Bool = false) {
        let pwd = root.path
        model.pointerMoved(to: CGPoint(x: x, y: 1), cellSize: CGSize(width: 10, height: 20), commandHeld: commandHeld) { held in
            screen.lookups += 1
            guard let link = screen.link,
                  let target = LinkPreviewTarget.resolve(link, pwd: pwd, allowWeb: held) else { return nil }
            return .init(link: link, target: target, footer: "")
        }
    }

    func testMovingInsideOneCellLooksUpOnceAfterTheRest() async {
        let model = makeModel()
        let screen = Screen()
        for x in 0..<9 { move(model, screen, x: CGFloat(x)) }
        XCTAssertEqual(screen.lookups, 0)
        await settle()
        XCTAssertEqual(screen.lookups, 1)
    }

    func testNonexistentPathGivesNoCard() async {
        let model = makeModel()
        let screen = Screen()
        screen.link = "shots/missing.png"
        move(model, screen)
        await settle()
        XCTAssertNil(model.presentation)
    }

    func testWebLinkWithoutCommandMakesNoCardAndNoRequest() async {
        let model = makeModel()
        let screen = Screen()
        screen.link = "https://example.com/docs"
        move(model, screen)
        await settle(0.6)
        XCTAssertNil(model.presentation)
        XCTAssertEqual(RecordingProtocol.requests, [])
    }

    func testWebLinkWithCommandFetchesAndShowsTheTitle() async {
        let model = makeModel()
        let screen = Screen()
        screen.link = "https://example.com/docs"
        move(model, screen)
        await settle()
        model.commandChanged(true)
        let shown = await waitUntil { model.presentation?.content == .page(title: "Stub", host: "example.com") }
        XCTAssertTrue(shown, "got \(String(describing: model.presentation?.content))")
        XCTAssertEqual(RecordingProtocol.requests, ["https://example.com/docs"])

        model.commandChanged(false)
        XCTAssertNil(model.presentation, "releasing Command drops the web card")
    }

    func testCardClosesOffTheLinkOnDismissAndWhenTheTextChanges() async {
        let model = makeModel()
        let screen = Screen()
        screen.link = "shots/graph-1440-light.png"
        move(model, screen)
        var shown = await waitUntil { model.presentation != nil }
        XCTAssertTrue(shown)

        move(model, screen, x: 25)
        XCTAssertNotNil(model.presentation, "another cell of the same link keeps the card")

        screen.link = nil
        move(model, screen, x: 45)
        XCTAssertNil(model.presentation, "off the link")

        screen.link = "shots/graph-1440-light.png"
        move(model, screen, x: 1)
        shown = await waitUntil { model.presentation != nil }
        XCTAssertTrue(shown)
        model.dismiss()
        XCTAssertNil(model.presentation)

        move(model, screen)
        shown = await waitUntil { model.presentation != nil }
        XCTAssertTrue(shown)
        screen.link = nil
        let gone = await waitUntil(3) { model.presentation == nil }
        XCTAssertTrue(gone, "content changed under a still pointer")
    }

    // MARK: Live surface

    /// The regression: with mouse reporting on (as Claude Code leaves it) and
    /// no modifiers, the pointer resting on an image path opens an image card.
    /// `hoverUrl` stays nil in that state.
    func testPointerOnAnImagePathUnderMouseReportingShowsTheImage() async throws {
        let absolute = root.appendingPathComponent("shots/graph-1440-light.png")
        // Row 0: relative path. Row 1: OSC 8 file link with shorter text.
        // Row 2 on: a path long enough to soft-wrap.
        let wrapped = "shots/" + String(repeating: "./", count: 80) + "graph-1440-light.png"
        let output = "\u{1b}]7;file://localhost\(root.path)\u{07}"
            + "\u{1b}[?1003h\u{1b}[?1006h\u{1b}[2J\u{1b}[H"
            + "shots/graph-1440-light.png\r\n"
            + "\u{1b}]8;;\(absolute.absoluteString)\u{1b}\\open\u{1b}]8;;\u{1b}\\\r\n"
            + wrapped
        let outputFile = root.appendingPathComponent("output")
        try output.write(to: outputFile, atomically: true, encoding: .utf8)
        let script = root.appendingPathComponent("s.sh")
        try "cat '\(outputFile.path)'; sleep 60\n".write(to: script, atomically: true, encoding: .utf8)
        let conf = root.appendingPathComponent("config.ghostty")
        try "confirm-close-surface = false\n".write(to: conf, atomically: true, encoding: .utf8)

        let app = Ghostty.App(configPath: conf.path)
        Self.apps.append(app)
        var config = Ghostty.SurfaceConfiguration()
        config.command = "/bin/sh \(script.path)"
        config.workingDirectory = root.path
        let view = Ghostty.SurfaceView(try XCTUnwrap(app.app), baseConfig: config)
        view.sizeDidChange(CGSize(width: 800, height: 600))
        let surface = try XCTUnwrap(view.surface)
        let ready = await waitUntil { ghostty_surface_mouse_captured(surface) && view.cellSize.height > 0 && view.pwd == self.root.path }
        XCTAssertTrue(ready, "setup: mouse reporting never came on")
        await settle(0.5)

        // Where the engine puts each row: probe down the left edge.
        var rows: [(link: String, y: CGFloat)] = []
        for y in stride(from: 3.0, to: 120.0, by: 2.0) {
            ghostty_surface_mouse_pos(surface, 16, y, GHOSTTY_MODS_NONE)
            guard let link = view.terminalText(ghostty_surface_link_at_cursor) else { continue }
            if rows.last?.link != link { rows.append((link, y + 4)) }
        }
        XCTAssertEqual(rows.map(\.link), ["shots/graph-1440-light.png", absolute.absoluteString, wrapped])

        for row in rows {
            view.linkPreview.dismiss()
            // What `mouseMoved` does with a plain event.
            ghostty_surface_mouse_pos(surface, 16, row.y, GHOSTTY_MODS_NONE)
            view.linkPreviewPointerMoved(to: CGPoint(x: 16, y: view.frame.height - row.y), modifiers: [])
            let shown = await waitUntil {
                if case .image = view.linkPreview.presentation?.content { return true }
                return false
            }
            XCTAssertTrue(shown, "no image card for \(row.link)")
            XCTAssertNil(view.hoverUrl)
            XCTAssertEqual(view.linkPreview.presentation?.hit.footer, "⇧⌘-click to open")
        }
    }
}

private final class RecordingProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var seen: [String] = []

    static var requests: [String] { lock.withLock { seen } }
    static func reset() { lock.withLock { seen = [] } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        Self.lock.withLock { Self.seen.append(url.absoluteString) }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("<title>Stub</title>".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
