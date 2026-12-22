import XCTest
import AppKit
import SwiftUI
import GhosttyKit
@testable import Ghostty

/// The pointer drives the hover card: what it looks up, when, and what it
/// fetches. The live tests go through a real terminal surface in a window.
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

    private static func png(width: Int = 64, height: Int = 40, depth: Int = 8) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: depth, samplesPerPixel: 4,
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
            return LinkPreviewQuery(link: link, word: nil, pwd: pwd, commandHeld: held)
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
            return picture.pixelSize.width
        }
        let before = await shownWidth()
        XCTAssertEqual(before, 64)
        try Self.png(width: 200, height: 100).write(to: root.appendingPathComponent(Self.image))
        let after = await shownWidth()
        XCTAssertEqual(after, 200)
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
        let gone = await waitUntil(2) { model.presentation == nil }
        XCTAssertTrue(gone, "releasing Command drops the web card")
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
        var gone = await waitUntil(2) { model.presentation == nil }
        XCTAssertTrue(gone, "off the link")

        screen.link = Self.image
        move(model, screen, x: 1)
        shown = await waitUntil { model.presentation != nil }
        XCTAssertTrue(shown)
        screen.link = nil
        gone = await waitUntil(3) { model.presentation == nil }
        XCTAssertTrue(gone, "content changed under a still pointer")
    }

    // MARK: Grace

    /// Time that passes only when told to, so nothing here races the machine.
    @MainActor private final class Clock {
        private var now: TimeInterval = 0
        private var sleepers: [UUID: (wake: TimeInterval, continuation: CheckedContinuation<Void, Never>)] = [:]

        func sleep(_ seconds: TimeInterval) async {
            let id = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if Task.isCancelled { return continuation.resume() }
                    sleepers[id] = (now + seconds, continuation)
                }
            } onCancel: {
                Task { @MainActor in self.sleepers.removeValue(forKey: id)?.continuation.resume() }
            }
        }

        func advance(_ seconds: TimeInterval) async {
            await drain()
            now += seconds
            for (id, sleeper) in sleepers where sleeper.wake <= now {
                sleepers[id] = nil
                sleeper.continuation.resume()
            }
            await drain()
        }

        /// Everything queued on the main actor gets its turn.
        private func drain() async {
            for _ in 0..<50 { await Task.yield() }
        }
    }

    /// A model with the card up on `image`, and where the card is.
    private func openedModel() async -> (LinkHoverPreviewModel, Screen, Clock) {
        let clock = Clock()
        let model = LinkHoverPreviewModel(checks: LinkPreviewCheckQueue(), sleep: { await clock.sleep($0) })
        let screen = Screen()
        screen.link = Self.image
        move(model, screen)
        await clock.advance(LinkHoverPreviewLayout.dwell)
        let shown = await waitUntil { model.presentation != nil }
        XCTAssertTrue(shown, "setup: no card")
        model.cardFrame = { CGRect(x: 0, y: 100, width: 200, height: 200) }
        return (model, screen, clock)
    }

    private static let inCard = CGPoint(x: 50, y: 150)

    func testThePointerCanCrossTheGapAndAnotherLinkIntoTheCard() async throws {
        try Self.png().write(to: root.appendingPathComponent("shots/other.png"))
        let (model, screen, clock) = await openedModel()
        let card = try XCTUnwrap(model.presentation)

        screen.link = nil
        move(model, screen, x: 25)
        await clock.advance(0.2)
        XCTAssertEqual(model.presentation, card, "the gap closed the card")
        screen.link = "shots/other.png"
        move(model, screen, x: 45)
        await clock.advance(0.09)
        XCTAssertEqual(model.presentation, card, "another link on the way took the card")

        XCTAssertTrue(model.pointerEntersCard(at: Self.inCard))
        await clock.advance(10)
        await clock.advance(10)
        XCTAssertEqual(model.presentation, card, "the card closed with the pointer in it")

        // Out again: the same delay, then the link now under the pointer.
        XCTAssertFalse(model.pointerEntersCard(at: CGPoint(x: 50, y: 50)))
        move(model, screen, x: 45)
        await clock.advance(0.29)
        XCTAssertEqual(model.presentation, card, "leaving the card closed it early")
        await clock.advance(0.02)
        XCTAssertNil(model.presentation, "the card outlived the delay")
        await clock.advance(LinkHoverPreviewLayout.dwell)
        let next = await waitUntil { model.presentation?.hit.link == "shots/other.png" }
        XCTAssertTrue(next)
    }

    func testBackOnTheLinkInsideTheGraceKeepsTheCard() async {
        let (model, screen, clock) = await openedModel()
        screen.link = nil
        move(model, screen, x: 25)
        await clock.advance(0.29)
        screen.link = Self.image
        move(model, screen, x: 1)
        await clock.advance(10)
        XCTAssertNotNil(model.presentation)
    }

    func testLeavingTheTerminalClosesAfterTheGrace() async {
        let (model, _, clock) = await openedModel()
        model.pointerLeft()
        await clock.advance(0.29)
        XCTAssertNotNil(model.presentation)
        await clock.advance(0.02)
        XCTAssertNil(model.presentation)
    }

    /// Expanded, leaving the card starts nothing. Collapsed again, it does.
    func testExpandedIgnoresTheGrace() async {
        let (model, screen, clock) = await openedModel()
        _ = model.pointerEntersCard(at: Self.inCard)
        model.setExpanded(true, animated: false)
        screen.link = nil
        move(model, screen, x: 45)
        model.pointerLeft()
        await clock.advance(10)
        XCTAssertEqual(model.presentation?.expanded, true)

        model.setExpanded(false, animated: false)
        await clock.advance(10)
        XCTAssertEqual(model.presentation?.expanded, false, "it waits for the pointer to move")
        move(model, screen, x: 45)
        await clock.advance(0.31)
        XCTAssertNil(model.presentation)
    }

    // MARK: Pictures

    /// Another terminal's hover, over and over, while a picture waits to be
    /// decoded for the expanded card.
    func testAnotherSurfacesHoverCannotReplaceTheFullPicture() async throws {
        try Self.png(width: 2000, height: 1000).write(to: root.appendingPathComponent(Self.image))
        let shared = LinkPreviewCheckQueue()
        let model = makeModel(queue: shared)
        let screen = Screen()
        screen.link = Self.image
        move(model, screen)
        let shown = await waitUntil { model.presentation != nil }
        XCTAssertTrue(shown)

        let stall = DispatchSemaphore(value: 0)
        async let stalled: Int? = shared.run { stall.wait(); return 1 }
        await settle(0.1)
        model.setExpanded(true, animated: false)
        await settle(0.1)
        async let other: Int? = shared.run { 2 }
        await settle(0.1)
        stall.signal()
        _ = await (stalled, other)

        let full = await waitUntil(3) {
            guard case let .image(picture) = model.presentation?.content else { return false }
            return picture.image.size.width == 2000
        }
        XCTAssertTrue(full, "the expanded card kept the small picture")
    }

    func testOnlyPageTitlesAreCachedAndOnlySoMany() async throws {
        RecordingProtocol.image = try Self.png(width: 200, height: 100)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RecordingProtocol.self]
        let loader = LinkPreviewLoader(configuration: config)

        let image = URL(string: "https://example.com/a.png")!
        for _ in 0..<2 {
            guard case let .image(picture) = await loader.load(.image(image)) else { return XCTFail("no image") }
            XCTAssertNotNil(picture.data)
            XCTAssertNil(loader.cached(image))
        }
        XCTAssertEqual(RecordingProtocol.requests.count, 2, "an image is fetched for each card")

        func page(_ i: Int) -> URL { URL(string: "https://example.com/\(i)")! }
        for i in 0...LinkPreviewLoader.pageCap { _ = await loader.load(.web(page(i))) }
        XCTAssertNil(loader.cached(page(0)), "the oldest goes")
        XCTAssertEqual(loader.cached(page(1)), .page(title: "Stub", host: "example.com"))
        XCTAssertEqual(loader.cached(page(LinkPreviewLoader.pageCap)), .page(title: "Stub", host: "example.com"))
    }

    func testAnExpandedPictureIsBoundedAndStillSharp() throws {
        let cap = LinkPreviewLoader.decodedByteCap
        for (size, bytes): (CGSize, CGFloat) in [
            (CGSize(width: 4096, height: 16384), 4), (CGSize(width: 4096, height: 16384), 8),
            (CGSize(width: 20000, height: 20000), 4), (CGSize(width: 1280, height: 60000), 4),
        ] {
            for full in [false, true] {
                let scale = LinkPreviewLoader.scale(for: size, bytesPerPixel: bytes, full: full)
                XCTAssertLessThanOrEqual(size.width * scale * size.height * scale * bytes, cap * 1.001, "\(size)")
                XCTAssertLessThanOrEqual(max(size.width, size.height) * scale, 16384.5)
            }
        }
        // Full-page screenshots, drawn in a 1200pt wide terminal.
        func width(_ size: CGSize) -> CGFloat {
            size.width * LinkPreviewLoader.scale(for: size, bytesPerPixel: 4, full: true)
        }
        XCTAssertEqual(width(CGSize(width: 1280, height: 8000)), 1280, "nothing lost")
        XCTAssertGreaterThan(width(CGSize(width: 2560, height: 16000)), 1200 * 1.6)
        XCTAssertGreaterThan(width(CGSize(width: 4096, height: 16384)), 1200 * 2)

        // What a decode really takes, 8 and 16 bits a channel.
        for depth in [8, 16] {
            let url = root.appendingPathComponent("shots/huge-\(depth).png")
            let size = CGSize(width: 2600, height: 10400)
            try Self.png(width: 2600, height: 10400, depth: depth).write(to: url)
            guard case let .image(card)? = LinkPreviewLoader.local(.image(url)) else { return XCTFail("no image") }
            let full = try XCTUnwrap(LinkPreviewLoader.full(card, at: url))
            XCTAssertEqual(full.pixelSize, size)
            let cg = try XCTUnwrap(full.image.cgImage(forProposedRect: nil, context: nil, hints: nil))
            XCTAssertLessThanOrEqual(CGFloat(cg.bytesPerRow * cg.height), cap * 1.02, "\(depth) bits")
        }
    }

    // MARK: Sizes

    private func place(
        _ image: CGSize?, in surface: CGSize, pointerFromTop y: CGFloat = 40, x: CGFloat = 100
    ) -> LinkPreviewPlacement? {
        LinkPreviewPlacement.card(
            image: image, anchor: CGPoint(x: x, y: surface.height - y), surface: surface, cellHeight: 20)
    }

    private func assertInside(_ place: LinkPreviewPlacement, _ surface: CGSize, line y: CGFloat = 40) {
        let height = place.height ?? LinkHoverPreviewLayout.textCardHeight
        let top = place.growsUp ? place.origin.y - height : place.origin.y
        XCTAssertGreaterThanOrEqual(top, 8)
        XCTAssertLessThanOrEqual(top + height, surface.height - 8)
        XCTAssertGreaterThanOrEqual(place.origin.x, 8)
        XCTAssertLessThanOrEqual(place.origin.x + place.width, surface.width - 8)
        // Clear of a whole line either side of the pointer.
        XCTAssertTrue(top >= y + 20 || top + height <= y - 20, "covers the link")
    }

    func testAWideImageTakesUpToSixtyPercentOfTheTerminal() throws {
        let surface = CGSize(width: 1000, height: 700)
        let card = try XCTUnwrap(place(CGSize(width: 2880, height: 1800), in: surface))
        XCTAssertEqual(card.imageSize, CGSize(width: 600, height: 375))
        XCTAssertEqual(card.viewport, card.imageSize)
        assertInside(card, surface)

        let big = CGSize(width: 2400, height: 1400)
        let capped = try XCTUnwrap(place(CGSize(width: 2880, height: 1800), in: big))
        XCTAssertEqual(capped.imageSize, CGSize(width: 720, height: 450))
    }

    func testATallImageKeepsAReadableWidthAndIsCropped() throws {
        let surface = CGSize(width: 1000, height: 700)
        let image = CGSize(width: 1280, height: 5120)
        let card = try XCTUnwrap(place(image, in: surface))
        XCTAssertEqual(card.imageSize, CGSize(width: 480, height: 1920))
        XCTAssertEqual(card.viewport, CGSize(width: 480, height: 420))
        XCTAssertTrue(card.cutsDown(image))
        assertInside(card, surface)

        let expanded = LinkPreviewPlacement.expanded(image: image, surface: surface)
        XCTAssertEqual(CGRect(origin: expanded.origin, size: CGSize(width: expanded.width, height: expanded.height ?? 0)),
                       CGRect(x: 24, y: 24, width: 952, height: 652))
        XCTAssertEqual(expanded.imageSize.width, 928)
        XCTAssertGreaterThan(expanded.imageSize.height, expanded.viewport.height, "scrolls")
    }

    func testASmallImageIsNeverEnlarged() throws {
        let icon = CGSize(width: 64, height: 40)
        let card = try XCTUnwrap(place(icon, in: CGSize(width: 1000, height: 700)))
        XCTAssertEqual(card.imageSize, icon)
        XCTAssertFalse(card.cutsDown(icon), "nothing for Expand to add")
        XCTAssertEqual(LinkPreviewPlacement.expanded(image: icon, surface: CGSize(width: 1000, height: 700)).imageSize, icon)
    }

    func testSmallSplits() throws {
        for surface in [CGSize(width: 300, height: 700), CGSize(width: 1000, height: 220), CGSize(width: 260, height: 180)] {
            for image in [CGSize(width: 2880, height: 1800), CGSize(width: 1280, height: 5120), CGSize(width: 64, height: 40)] {
                for y in stride(from: 5, to: surface.height, by: 15) {
                    guard let card = place(image, in: surface, pointerFromTop: y, x: surface.width - 5) else { continue }
                    assertInside(card, surface, line: y)
                }
            }
        }
        // Narrow: the image gets the width there is, over its 60%.
        let narrow = try XCTUnwrap(place(CGSize(width: 1280, height: 5120), in: CGSize(width: 300, height: 700)))
        XCTAssertEqual(narrow.imageSize.width, 260)
        // Short, in the middle: no picture fits, the name and buttons do.
        let short = try XCTUnwrap(place(CGSize(width: 2880, height: 1800), in: CGSize(width: 1000, height: 220), pointerFromTop: 110))
        XCTAssertEqual(short.viewport, .zero)
        XCTAssertEqual(short.height, 48)
        // Nowhere at all.
        XCTAssertNil(place(CGSize(width: 2880, height: 1800), in: CGSize(width: 300, height: 100), pointerFromTop: 50))
    }

    func testTheCardGoesWhereThereIsMoreRoom() throws {
        let surface = CGSize(width: 1000, height: 700)
        for image: CGSize? in [CGSize(width: 2880, height: 1800), nil] {
            XCTAssertEqual(try XCTUnwrap(place(image, in: surface, pointerFromTop: 300)).growsUp, false)
            let above = try XCTUnwrap(place(image, in: surface, pointerFromTop: 400))
            XCTAssertTrue(above.growsUp)
            assertInside(above, surface, line: 400)
        }
    }

    func testPicturesAreDecodedForTheirSizeAndAgainForExpanding() throws {
        let url = root.appendingPathComponent("shots/tall.png")
        try Self.png(width: 2000, height: 8000).write(to: url)
        guard case let .image(card)? = LinkPreviewLoader.local(.image(url)) else { return XCTFail("no image") }
        XCTAssertEqual(card.pixelSize, CGSize(width: 2000, height: 8000))
        XCTAssertEqual(card.image.size.width, 960, "480pt at 2x")
        let full = try XCTUnwrap(LinkPreviewLoader.full(card, at: url))
        XCTAssertEqual(full.image.size, CGSize(width: 2000, height: 8000))
        XCTAssertNil(LinkPreviewLoader.full(full, at: url), "already whole")
    }

    // MARK: Live surface

    private var inputFile: URL { root.appendingPathComponent("input") }

    private var terminalInput: Data { (try? Data(contentsOf: inputFile)) ?? Data() }

    /// A terminal with mouse reporting on, as Claude Code leaves it, showing
    /// `lines` from the top left, its working directory the fixture root.
    private func makeSurface(_ lines: [String]) async throws -> Ghostty.SurfaceView {
        let output = "\u{1b}]7;file://localhost\(root.path)\u{07}"
            + "\u{1b}[?1003h\u{1b}[?1006h\u{1b}[2J\u{1b}[H"
            + lines.joined(separator: "\r\n")
        let outputFile = root.appendingPathComponent("output")
        try output.write(to: outputFile, atomically: true, encoding: .utf8)
        let script = root.appendingPathComponent("s.sh")
        // Whatever the terminal is sent ends up in `input`.
        try "stty raw -echo; cat '\(outputFile.path)'; exec cat > '\(inputFile.path)'\n".write(to: script, atomically: true, encoding: .utf8)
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
        _ type: NSEvent.EventType, at point: CGPoint = .zero, in window: NSWindow? = nil
    ) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: 1, windowNumber: window?.windowNumber ?? 0,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
    }

    private func keyEvent(
        _ type: NSEvent.EventType, _ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = [],
        in window: NSWindow? = nil
    ) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: modifiers, timestamp: 1, windowNumber: window?.windowNumber ?? 0,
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
        }
    }

    /// The app's own surface view in a window, the card up over the first
    /// line's image, its picture `image`.
    @MainActor private final class Stage {
        let window: NSWindow
        let view: Ghostty.SurfaceView
        /// The link, in window coordinates.
        let link: CGPoint

        init(window: NSWindow, view: Ghostty.SurfaceView, link: CGPoint) {
            self.window = window
            self.view = view
            self.link = link
        }

        var model: LinkHoverPreviewModel { view.linkPreview }
        var card: CGRect { model.cardFrame() ?? .zero }
        /// The buttons sit at the card's bottom right, Open last.
        var open: CGPoint { CGPoint(x: card.maxX - 34, y: card.minY + 24) }
        var expand: CGPoint { CGPoint(x: card.maxX - 92, y: card.minY + 24) }
        var picture: CGPoint { CGPoint(x: card.midX, y: card.midY) }
    }

    private func makeStage(image: CGSize = CGSize(width: 1280, height: 5120)) async throws -> Stage {
        try Self.png(width: Int(image.width), height: Int(image.height)).write(to: root.appendingPathComponent(Self.image))
        let view = try await makeSurface([Self.image])
        let app = try XCTUnwrap(Self.apps.last)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: Ghostty.SurfaceWrapper(surfaceView: view).environmentObject(app))
        // In a plain view, as the app mounts it.
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 1000, height: 700))
        host.frame = content.bounds
        content.addSubview(host)
        window.contentView = content
        window.orderFront(nil)
        addTeardownBlock { @MainActor in window.close() }
        let laidOut = await waitUntil { view.window === window && view.frame.width == 1000 }
        XCTAssertTrue(laidOut, "setup: surface is \(view.frame)")
        await settle(0.5)
        let row = try XCTUnwrap(try linkRows(view).first)
        let stage = Stage(
            window: window, view: view,
            link: view.convert(CGPoint(x: 16, y: view.frame.height - row.y), to: nil))
        try await raiseCard(stage)
        return stage
    }

    private func raiseCard(_ stage: Stage) async throws {
        stage.model.dismiss()
        stage.view.mouseMoved(with: try mouseEvent(.mouseMoved, at: stage.link, in: stage.window))
        let shown = await showsImage(stage.view)
        XCTAssertTrue(shown, "setup: no card")
        let mounted = await waitUntil { stage.card.width > 100 }
        XCTAssertTrue(mounted, "setup: card is \(stage.card)")
        // Past the opening animation.
        await settle(0.4)
    }

    /// A press and release through the app's own dispatch.
    private func click(
        _ stage: Stage, at point: CGPoint,
        _ down: NSEvent.EventType = .leftMouseDown, _ up: NSEvent.EventType = .leftMouseUp
    ) async throws {
        NSApp.sendEvent(try mouseEvent(down, at: point, in: stage.window))
        NSApp.sendEvent(try mouseEvent(up, at: point, in: stage.window))
        await settle(0.1)
    }

    private func press(_ stage: Stage, _ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) throws {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            NSApp.sendEvent(try keyEvent(type, characters, keyCode: keyCode, modifiers: modifiers, in: stage.window))
        }
    }

    private static func scrollEvent() throws -> NSEvent {
        try XCTUnwrap(CGEvent(
            scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -120, wheel2: 0, wheel3: 0)
            .flatMap(NSEvent.init(cgEvent:)))
    }

    private func setExpanded(_ stage: Stage, _ expanded: Bool) async throws {
        try await click(stage, at: stage.expand)
        XCTAssertEqual(stage.model.presentation?.expanded, expanded, "the button did nothing")
        await settle(0.5)
    }

    /// Hover, click, drag and scroll on the card, small and expanded, with
    /// mouse reporting on: the terminal is sent nothing and keeps the
    /// keyboard. The same events beside the card do reach it.
    func testMouseEventsOnTheCardNeverReachTheTerminal() async throws {
        let stage = try await makeStage()
        let (window, view) = (stage.window, stage.view)
        window.makeFirstResponder(view)

        func work(at points: [CGPoint]) async throws {
            for point in points {
                view.mouseMoved(with: try mouseEvent(.mouseMoved, at: point, in: window))
                let hit = try XCTUnwrap(window.contentView?.hitTest(point))
                XCTAssertFalse(hit === view, "the terminal is hit at \(point)")
                hit.scrollWheel(with: try Self.scrollEvent())
            }
            let (a, b) = (points[0], points[1])
            // The test host is never active, and AppKit drops the first left
            // click on an inactive app's window. Hand it to the view it is for.
            let pressed = try XCTUnwrap(window.contentView?.hitTest(a))
            pressed.mouseDown(with: try mouseEvent(.leftMouseDown, at: a, in: window))
            pressed.mouseDragged(with: try mouseEvent(.leftMouseDragged, at: b, in: window))
            pressed.mouseUp(with: try mouseEvent(.leftMouseUp, at: b, in: window))
            for (down, drag, up): (NSEvent.EventType, NSEvent.EventType, NSEvent.EventType) in [
                (.leftMouseDown, .leftMouseDragged, .leftMouseUp),
                (.rightMouseDown, .rightMouseDragged, .rightMouseUp),
                (.otherMouseDown, .otherMouseDragged, .otherMouseUp),
            ] {
                NSApp.sendEvent(try mouseEvent(down, at: a, in: window))
                NSApp.sendEvent(try mouseEvent(drag, at: b, in: window))
                NSApp.sendEvent(try mouseEvent(up, at: b, in: window))
            }
            await settle(0.3)
        }

        await settle(0.2)
        var before = terminalInput
        let name = CGPoint(x: stage.card.minX + 30, y: stage.card.minY + 24)
        let edge = CGPoint(x: stage.card.minX + 3, y: stage.card.midY)
        try await work(at: [stage.picture, name, edge, stage.expand, stage.open])
        XCTAssertEqual(terminalInput.count, before.count, "small card leaked \(String(decoding: terminalInput, as: UTF8.self).debugDescription)")
        XCTAssertNotNil(stage.model.presentation)
        XCTAssertTrue(window.firstResponder === view, "the card took the keyboard")

        try await setExpanded(stage, true)
        before = terminalInput
        try await work(at: [
            stage.picture, CGPoint(x: stage.card.minX + 3, y: stage.card.midY), stage.expand,
            CGPoint(x: stage.card.minX + 30, y: stage.card.minY + 24),
        ])
        XCTAssertEqual(terminalInput.count, before.count, "expanded card leaked")
        XCTAssertEqual(stage.model.presentation?.expanded, true)
        XCTAssertTrue(window.firstResponder === view, "the expanded card took the keyboard")

        // Control: off the card, all of it arrives.
        stage.model.dismiss()
        await settle(0.2)
        let beside = CGPoint(x: 900, y: 40)
        let hit = try XCTUnwrap(window.contentView?.hitTest(beside))
        for (name, send): (String, () throws -> Void) in [
            ("hover", { view.mouseMoved(with: try self.mouseEvent(.mouseMoved, at: beside, in: window)) }),
            ("click", { hit.mouseDown(with: try self.mouseEvent(.leftMouseDown, at: beside, in: window)) }),
            ("drag", { hit.mouseDragged(with: try self.mouseEvent(.leftMouseDragged, at: CGPoint(x: 800, y: 80), in: window)) }),
            ("release", { hit.mouseUp(with: try self.mouseEvent(.leftMouseUp, at: beside, in: window)) }),
            ("right click", { NSApp.sendEvent(try self.mouseEvent(.rightMouseDown, at: beside, in: window)) }),
            ("right release", { NSApp.sendEvent(try self.mouseEvent(.rightMouseUp, at: beside, in: window)) }),
            ("middle click", { NSApp.sendEvent(try self.mouseEvent(.otherMouseDown, at: beside, in: window)) }),
            ("middle release", { NSApp.sendEvent(try self.mouseEvent(.otherMouseUp, at: beside, in: window)) }),
            ("scroll", { hit.scrollWheel(with: try Self.scrollEvent()) }),
        ] {
            let count = terminalInput.count
            try send()
            let arrived = await waitUntil(2) { self.terminalInput.count > count }
            XCTAssertTrue(arrived, "control: \(name) never reached the terminal")
        }
    }

    /// Everything that should take the card down at once, sent the way the
    /// app gets it. Not covered: `mouseMoved` with a button held, which reads
    /// the hardware button state.
    func testEventsOffTheCardDismissIt() async throws {
        let stage = try await makeStage()
        let (window, view) = (stage.window, stage.view)
        window.makeFirstResponder(view)
        let beside = CGPoint(x: 900, y: 40)

        let hooks: [(String, () async throws -> Void)] = [
            ("scroll", { view.scrollWheel(with: try Self.scrollEvent()) }),
            ("key press", { try self.press(stage, "a", keyCode: 0) }),
            ("escape", { try self.press(stage, "\u{1b}", keyCode: 53) }),
            // Unbound, so it stops at `performKeyEquivalent`.
            ("shortcut", { try self.press(stage, "y", keyCode: 16, modifiers: [.command, .control]) }),
            ("left button", { try await self.click(stage, at: beside) }),
            ("right button", { try await self.click(stage, at: beside, .rightMouseDown, .rightMouseUp) }),
            ("other button", { try await self.click(stage, at: beside, .otherMouseDown, .otherMouseUp) }),
            ("app resigns", {
                NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
            }),
            ("window resigns", {
                NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
            }),
        ]
        for expanded in [false, true] {
            for (name, hook) in hooks {
                try await raiseCard(stage)
                if expanded { stage.model.setExpanded(true, animated: false) }
                try await hook()
                XCTAssertNil(stage.model.presentation, "\(name) left the card up, expanded: \(expanded)")
            }
        }
    }

    func testExpandCollapseAndEscape() async throws {
        let stage = try await makeStage()
        let (window, view) = (stage.window, stage.view)
        window.makeFirstResponder(view)
        let small = stage.card
        XCTAssertEqual(small.width, 480 + 24, accuracy: 1)

        try await setExpanded(stage, true)
        let inWindow = view.convert(view.bounds, to: nil)
        XCTAssertEqual(stage.card, inWindow.insetBy(dx: 24, dy: 24))
        // The picture is taller than the terminal; the wheel is its scroller's.
        // (A wheel event doesn't move a SwiftUI scroll view in this host.)
        let hit = try XCTUnwrap(window.contentView?.hitTest(stage.picture))
        let scroller = try XCTUnwrap(hit as? NSScrollView ?? hit.enclosingScrollView)
        XCTAssertGreaterThan(try XCTUnwrap(scroller.documentView).frame.height, scroller.bounds.height)
        scroller.contentView.scroll(to: CGPoint(x: 0, y: 500))
        await settle(0.1)
        XCTAssertEqual(scroller.documentVisibleRect.minY, 500, accuracy: 2)
        try await setExpanded(stage, false)
        XCTAssertEqual(stage.card, small)
        XCTAssertEqual(scroller.documentVisibleRect.minY, 0, accuracy: 2, "the card shows the top again")

        // Escape and a click outside are the card's alone.
        try await setExpanded(stage, true)
        var count = terminalInput.count
        try press(stage, "\u{1b}", keyCode: 53)
        await settle(0.3)
        XCTAssertNil(stage.model.presentation)
        XCTAssertEqual(terminalInput.count, count, "Escape reached the terminal")

        for (down, up): (NSEvent.EventType, NSEvent.EventType) in [
            (.leftMouseDown, .leftMouseUp), (.rightMouseDown, .rightMouseUp), (.otherMouseDown, .otherMouseUp),
        ] {
            try await raiseCard(stage)
            try await setExpanded(stage, true)
            count = terminalInput.count
            try await click(stage, at: CGPoint(x: 990, y: 5), down, up)
            await settle(0.2)
            XCTAssertNil(stage.model.presentation)
            XCTAssertEqual(terminalInput.count, count, "the closing click reached the terminal")
        }

        // Any other key closes it and is typed.
        try await raiseCard(stage)
        try await setExpanded(stage, true)
        try press(stage, "a", keyCode: 0)
        XCTAssertNil(stage.model.presentation)
        let typed = await waitUntil(2) { self.terminalInput.last == UInt8(ascii: "a") }
        XCTAssertTrue(typed, "the key never reached the terminal")

        // With no expanded card, Escape is the terminal's again.
        try press(stage, "\u{1b}", keyCode: 53)
        let escaped = await waitUntil(2) { self.terminalInput.last == 0x1b }
        XCTAssertTrue(escaped, "Escape never reached the terminal")
    }

    /// A panel over the terminal, as the overlay sidebar is.
    private final class Panel: NSView {
        var presses = 0
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { presses += 1 }
        override func rightMouseDown(with event: NSEvent) { presses += 1 }
    }

    func testAClickOnSomethingFloatingOverTheTerminalIsNotSwallowed() async throws {
        let stage = try await makeStage()
        // In the margin beside the expanded card.
        let panel = Panel(frame: NSRect(x: 0, y: 0, width: 20, height: 200))
        stage.window.contentView?.addSubview(panel)
        for (down, up): (NSEvent.EventType, NSEvent.EventType) in [
            (.leftMouseDown, .leftMouseUp), (.rightMouseDown, .rightMouseUp),
        ] {
            try await raiseCard(stage)
            try await setExpanded(stage, true)
            panel.presses = 0
            let point = CGPoint(x: 10, y: 100)
            XCTAssertTrue(stage.window.contentView?.hitTest(point) === panel, "setup")
            try await click(stage, at: point, down, up)
            XCTAssertEqual(panel.presses, 1, "the panel never got its click")
            XCTAssertNil(stage.model.presentation, "a click off the card closes it")
        }
    }

    func testOpenButtonOpensTheTargetAndClosesTheCard() async throws {
        let (model, _, _) = await openedModel()
        var opened: [LinkHoverPreviewModel.Hit] = []
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: LinkHoverPreviewOverlay(model: model, cellHeight: 20) { opened.append($0) })
        window.orderFront(nil)
        await settle(0.4)
        let card = try XCTUnwrap(model.cardFrame())
        let point = CGPoint(x: card.maxX - 34, y: card.minY + 24)
        window.sendEvent(try mouseEvent(.leftMouseDown, at: point, in: window))
        window.sendEvent(try mouseEvent(.leftMouseUp, at: point, in: window))
        await settle(0.1)
        let image = URL(fileURLWithPath: root.appendingPathComponent(Self.image).path)
        XCTAssertEqual(opened, [.init(link: Self.image, target: .image(image))])
        XCTAssertNil(model.presentation)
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
        let gone = await waitUntil(2) { view.linkPreview.presentation == nil }
        XCTAssertTrue(gone)
    }
}

private final class RecordingProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var seen: [String] = []

    static var requests: [String] { lock.withLock { seen } }
    static func reset() {
        lock.withLock { seen = [] }
        image = Data()
    }
    /// What a `.png` request gets.
    static var image = Data()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        Self.lock.withLock { Self.seen.append(url.absoluteString) }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: url.pathExtension == "png" ? Self.image : Data("<title>Stub</title>".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
