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

    private static func png(width: Int = 64, height: Int = 40) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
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

    /// Records the filesystem checks, and can hold them like a stalled volume.
    private final class Checks {
        private let lock = NSLock()
        private var links: [String] = []
        private var mainThread = 0
        var stall: DispatchSemaphore?

        var started: [String] { lock.withLock { links } }
        var onMainThread: Int { lock.withLock { mainThread } }

        func resolve(_ query: LinkPreviewQuery) -> LinkPreviewResolution? {
            lock.withLock {
                links.append(query.link ?? "")
                if Thread.isMainThread { mainThread += 1 }
            }
            stall?.wait()
            return LinkPreviewResolution.resolve(query)
        }
    }

    private func makeModel(_ checks: Checks = Checks(), queue: LinkPreviewCheckQueue? = nil) -> LinkHoverPreviewModel {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RecordingProtocol.self]
        return LinkHoverPreviewModel(
            dwell: 0.05,
            loader: LinkPreviewLoader(configuration: config),
            checks: queue ?? LinkPreviewCheckQueue(),
            resolve: checks.resolve)
    }

    private func move(_ model: LinkHoverPreviewModel, _ screen: Screen, x: CGFloat = 1, commandHeld: Bool = false) {
        let pwd = root.path
        model.pointerMoved(to: CGPoint(x: x, y: 1), cellSize: CGSize(width: 10, height: 20), commandHeld: commandHeld) { held in
            screen.lookups += 1
            guard let link = screen.link else { return nil }
            return LinkPreviewQuery(
                link: link, word: nil, pwd: pwd, commandHeld: held, opensOnClick: false, mouseCaptured: false)
        }
    }

    private static let image = "shots/graph-1440-light.png"

    func testMovingInsideOneCellLooksUpOnceAfterTheRest() async {
        let model = makeModel()
        let screen = Screen()
        for x in 0..<9 { move(model, screen, x: CGFloat(x)) }
        XCTAssertEqual(screen.lookups, 0)
        await settle()
        XCTAssertEqual(screen.lookups, 1)
    }

    func testFilesAreCheckedOffTheMainThreadOnceForAnUnchangedLink() async {
        let checks = Checks()
        let model = makeModel(checks)
        let screen = Screen()
        screen.link = Self.image
        move(model, screen)
        let shown = await waitUntil { model.presentation != nil }
        XCTAssertTrue(shown)
        for x in stride(from: 15, to: 100, by: 10) { move(model, screen, x: CGFloat(x)) }
        await settle(1.2)
        XCTAssertNotNil(model.presentation)
        XCTAssertEqual(checks.started, [Self.image], "cells and ticks don't re-check")
        XCTAssertEqual(checks.onMainThread, 0)
    }

    func testAStalledVolumeHoldsOneCheckAndStaleResultsAreDropped() async {
        let checks = Checks()
        checks.stall = DispatchSemaphore(value: 0)
        let queue = LinkPreviewCheckQueue()
        let model = makeModel(checks, queue: queue)
        let screen = Screen()
        screen.link = Self.image
        move(model, screen)
        let stalled = await waitUntil { checks.started.count == 1 }
        XCTAssertTrue(stalled)

        // Five more rests while the first check hangs.
        for i in 1...5 {
            screen.link = "shots/\(i).png"
            move(model, screen, x: CGFloat(i * 10 + 1))
            await settle(0.15)
        }
        XCTAssertEqual(checks.started.count, 1, "nothing starts behind a stalled check")

        for _ in 0..<6 { checks.stall?.signal() }
        await settle(0.5)
        XCTAssertEqual(checks.started, [Self.image, "shots/5.png"], "only the newest waits")
        XCTAssertNil(model.presentation, "the first result is stale and the newest file is missing")
    }

    func testAnOverwrittenImageShowsTheNewPicture() async throws {
        let model = makeModel()
        let screen = Screen()
        screen.link = Self.image
        func shownWidth() async -> CGFloat? {
            move(model, screen)
            _ = await waitUntil { model.presentation != nil }
            defer { model.dismiss() }
            guard case let .image(picture) = model.presentation?.content else { return nil }
            return picture.size.width
        }
        let before = await shownWidth()
        XCTAssertEqual(before, 32)
        try Self.png(width: 200, height: 100).write(to: root.appendingPathComponent(Self.image))
        let after = await shownWidth()
        XCTAssertEqual(after, 100)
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

    func testCardClosesOffTheLinkAndWhenTheTextChanges() async {
        let model = makeModel()
        let screen = Screen()
        screen.link = Self.image
        move(model, screen)
        var shown = await waitUntil { model.presentation != nil }
        XCTAssertTrue(shown)

        move(model, screen, x: 25)
        XCTAssertNotNil(model.presentation, "another cell of the same link keeps the card")
        model.commandChanged(true)
        XCTAssertNotNil(model.presentation, "Command keeps a local card")

        screen.link = nil
        move(model, screen, x: 45)
        XCTAssertNil(model.presentation, "off the link")

        screen.link = Self.image
        move(model, screen, x: 1)
        shown = await waitUntil { model.presentation != nil }
        XCTAssertTrue(shown)
        screen.link = nil
        let gone = await waitUntil(3) { model.presentation == nil }
        XCTAssertTrue(gone, "content changed under a still pointer")
    }

    // MARK: Live surface

    /// A terminal with mouse reporting on, as Claude Code leaves it, showing
    /// `lines` from the top left, its working directory the fixture root.
    private func makeSurface(_ lines: [String]) async throws -> Ghostty.SurfaceView {
        let output = "\u{1b}]7;file://localhost\(root.path)\u{07}"
            + "\u{1b}[?1003h\u{1b}[?1006h\u{1b}[2J\u{1b}[H"
            + lines.joined(separator: "\r\n")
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
        let ready = await waitUntil {
            ghostty_surface_mouse_captured(surface) && view.cellSize.height > 0 && view.pwd == self.root.path
        }
        XCTAssertTrue(ready, "setup: mouse reporting never came on")
        await settle(0.5)
        return view
    }

    /// Where the engine puts each link, probing down the left edge; `y` is
    /// from the top.
    private func linkRows(_ view: Ghostty.SurfaceView) throws -> [(link: String, y: CGFloat)] {
        let surface = try XCTUnwrap(view.surface)
        var rows: [(link: String, y: CGFloat)] = []
        for y in stride(from: 3.0, to: 140.0, by: 2.0) {
            ghostty_surface_mouse_pos(surface, 16, y, GHOSTTY_MODS_NONE)
            guard let link = view.terminalText(ghostty_surface_link_at_cursor) else { continue }
            if rows.last?.link != link { rows.append((link, y + 4)) }
        }
        return rows
    }

    private func mouseEvent(
        _ type: NSEvent.EventType, at point: CGPoint = .zero, modifiers: NSEvent.ModifierFlags = []
    ) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: modifiers, timestamp: 1, windowNumber: 0,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
    }

    private func keyEvent(
        _ type: NSEvent.EventType, _ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []
    ) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: modifiers, timestamp: 1, windowNumber: 0,
            context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: keyCode))
    }

    private func showsImage(_ view: Ghostty.SurfaceView) async -> Bool {
        await waitUntil {
            if case .image = view.linkPreview.presentation?.content { return true }
            return false
        }
    }

    /// The regression: with mouse reporting on and no modifiers, the pointer
    /// resting on an image path opens an image card. `hoverUrl` stays nil in
    /// that state.
    func testPointerOnAnImagePathUnderMouseReportingShowsTheImage() async throws {
        let absolute = root.appendingPathComponent(Self.image)
        // A relative path, an OSC 8 file link with shorter text, a path with a
        // line number, and a path long enough to soft-wrap.
        let numbered = Self.image + ":12"
        let wrapped = "shots/" + String(repeating: "./", count: 80) + "graph-1440-light.png"
        let view = try await makeSurface([
            Self.image,
            "\u{1b}]8;;\(absolute.absoluteString)\u{1b}\\open\u{1b}]8;;\u{1b}\\",
            numbered,
            wrapped,
        ])
        let rows = try linkRows(view)
        XCTAssertEqual(rows.map(\.link), [Self.image, absolute.absoluteString, numbered, wrapped])

        for row in rows {
            view.linkPreview.dismiss()
            let point = CGPoint(x: 16, y: view.frame.height - row.y)
            view.mouseMoved(with: try mouseEvent(.mouseMoved, at: point))
            let shown = await showsImage(view)
            XCTAssertTrue(shown, "no image card for \(row.link)")
            XCTAssertNil(view.hoverUrl)
            // No thread here: the engine can't open the numbered one.
            XCTAssertEqual(
                view.linkPreview.presentation?.hit.footer, row.link == numbered ? "" : "⇧⌘-click to open")
        }
    }

    /// Every event that should take the card down, through the view's own
    /// handlers with in-process events. Not covered: `mouseMoved` with a
    /// button held, which reads the hardware button state.
    func testViewEventsDismissTheCard() async throws {
        let view = try await makeSurface([Self.image])
        let row = try XCTUnwrap(try linkRows(view).first)
        let point = CGPoint(x: 16, y: view.frame.height - row.y)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false

        let scroll = try XCTUnwrap(CGEvent(
            scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0)
            .flatMap(NSEvent.init(cgEvent:)))
        let exit = try XCTUnwrap(NSEvent.enterExitEvent(
            with: .mouseExited, location: .zero, modifierFlags: [], timestamp: 1, windowNumber: 0,
            context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        let letter = try keyEvent(.keyDown, "a", keyCode: 0)
        // Unbound, so it stops at `performKeyEquivalent` and never reaches
        // `keyDown`.
        let shortcut = try keyEvent(.keyDown, "y", keyCode: 16, modifiers: [.command, .control])
        let left = try mouseEvent(.leftMouseDown, at: point)
        let right = try mouseEvent(.rightMouseDown, at: point)
        let other = try mouseEvent(.otherMouseDown, at: point)

        let hooks: [(String, () -> Void)] = [
            ("scroll", { view.scrollWheel(with: scroll) }),
            ("exit", { view.mouseExited(with: exit) }),
            ("key press", { view.keyDown(with: letter) }),
            ("shortcut", { _ = view.performKeyEquivalent(with: shortcut) }),
            ("left button", { view.mouseDown(with: left) }),
            ("right button", { view.rightMouseDown(with: right) }),
            ("other button", { view.otherMouseDown(with: other) }),
            ("app resigns", {
                NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
            }),
            ("window resigns", {
                window.contentView?.addSubview(view)
                NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
                view.removeFromSuperview()
            }),
        ]
        for (name, hook) in hooks {
            view.linkPreview.dismiss()
            view.mouseMoved(with: try mouseEvent(.mouseMoved, at: point))
            let shown = await showsImage(view)
            XCTAssertTrue(shown, "setup: no card before \(name)")
            hook()
            XCTAssertNil(view.linkPreview.presentation, "\(name) left the card up")
        }
    }

    /// Command released reaches a surface that isn't first responder.
    func testCommandReleaseReachesAnUnfocusedSurface() async throws {
        // `.invalid` never resolves, so the shared loader reaches no one.
        let view = try await makeSurface(["https://preview.invalid/docs"])
        let row = try XCTUnwrap(try linkRows(view).first)
        let surface = try XCTUnwrap(view.surface)
        ghostty_surface_mouse_pos(surface, 16, row.y, GHOSTTY_MODS_NONE)
        view.linkPreview.pointerMoved(
            to: CGPoint(x: 16, y: view.frame.height - row.y), cellSize: view.cellSize, commandHeld: true
        ) { held in view.linkPreviewQuery(commandHeld: held) }
        let shown = await waitUntil { view.linkPreview.presentation != nil }
        XCTAssertTrue(shown)
        NSApp.sendEvent(try keyEvent(.flagsChanged, "", keyCode: 55))
        XCTAssertNil(view.linkPreview.presentation)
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
