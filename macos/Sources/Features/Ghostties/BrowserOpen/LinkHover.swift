import AppKit
import Combine

/// Shows the hand over what a Command-click (with Shift or not) would open, which the engine can't
/// while a program has the mouse. The answer is `linkClick(for:)`'s own; files
/// are looked at off the main thread, so a dead network volume can't hang it.
@MainActor
final class LinkHover {
    private unowned let view: Ghostty.SurfaceView
    private var modifiers: NSEvent.ModifierFlags = []
    /// Half a cell across and down, so a move within one asks nothing.
    private var spot: SIMD2<Int>?
    private var asked: LinkQuery?
    /// The answer to `asked`, once there is one.
    private var answer: PendingLinkClick.Destination??
    private var checking = false
    private var lastScroll: TimeInterval = 0
    /// The engine reads the whole wrapped line under the mouse, which is slow
    /// on a huge one, so looks take at most a twentieth of the time.
    private var restUntil: TimeInterval = 0
    /// Runs while the mouse is over the terminal in the key window: output,
    /// focus and files can change under a still mouse unannounced.
    private var timer: Timer?
    /// The view is new in its window, maybe under a still mouse.
    private var arrived = false
    private var keyChanges: Set<AnyCancellable> = []

    private static let interval: TimeInterval = 0.25
    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(_ view: Ghostty.SurfaceView) {
        self.view = view
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.publisher(for: name).sink { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, let window = self.view.window, note.object as? NSWindow === window else { return }
                    if name == NSWindow.didBecomeKeyNotification { self.start() } else { self.stop() }
                }
            }.store(in: &keyChanges)
        }
    }

    deinit { timer?.invalidate() }

    /// `linkHeld`: a press on a link still waits for its release.
    func mouseMoved(_ event: NSEvent, linkHeld: Bool) {
        guard event.type == .mouseMoved || event.type == .mouseEntered else {
            if !linkHeld { hide() }
            return
        }
        arrived = false
        start()
        let cell = view.cellSize
        guard let point = view.mouseLocationInSurface, cell.width > 0, cell.height > 0 else { return }
        let spot = SIMD2(Int(point.x * 2 / cell.width), Int(point.y * 2 / cell.height))
        guard spot != self.spot || event.modifierFlags != modifiers, Self.now >= restUntil else { return }
        self.spot = spot
        modifiers = event.modifierFlags
        look()
    }

    func modifiersChanged(_ modifiers: NSEvent.ModifierFlags) {
        self.modifiers = modifiers
        look()
    }

    func scrolled() {
        lastScroll = Self.now
        hide()
    }

    /// The view came to a window or, thread switched, left it.
    func viewMoved() {
        timer?.invalidate()
        timer = nil
        arrived = true
        start()
        // Not now: SwiftUI may be placing the view, and must not be told of
        // changes then.
        DispatchQueue.main.async { [weak self] in self?.hide() }
    }

    func hide() {
        asked = nil
        show(false)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        spot = nil
        // Command can be let go unseen.
        modifiers = []
        hide()
    }

    private func start() {
        guard timer == nil, view.window?.isKeyWindow == true, arrived || view.mouseLocationInSurface != nil
        else { return }
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = Self.interval / 5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        if arrived {
            arrived = false
            modifiers = NSEvent.modifierFlags
            guard view.findMouse(modifiers) else { return stop() }
        }
        if answer == nil { show(false) }
        if Self.now >= restUntil { look() }
    }

    private func look() {
        // A held button is a drag or a click under way; typing hides the mouse.
        guard NSEvent.pressedMouseButtons == 0, view.cursorVisible else { return }
        guard view.mouseLocationInSurface != nil,
              Self.now - lastScroll > Self.interval
        else { return hide() }
        // Elsewhere a click only brings the focus here, and Command can be let
        // go unseen.
        guard let window = view.window, window.isKeyWindow, window.firstResponder === view else {
            modifiers = []
            return hide()
        }
        let start = Self.now
        let query = view.linkQuery(modifiers)
        restUntil = Self.now + (Self.now - start) * 20
        guard let query else { return hide() }
        if query != asked {
            asked = query
            answer = nil
        }
        // Asked again, files may have come or gone; the hand waits for word.
        if query.candidates.isEmpty { show(false) } else { check() }
    }

    /// One look at a time: a hung one holds up the hand, not a queue of others.
    private func check() {
        guard !checking, let query = asked else { return }
        checking = true
        // Weak all the way: a hung look must not outlive the terminal it is for.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let destination = query.openingDestination
            DispatchQueue.main.async {
                guard let self else { return }
                self.checking = false
                guard self.asked == query else { return self.check() }
                // `wouldOpen` moves the engine's mouse, which must not drag.
                guard NSEvent.pressedMouseButtons == 0 else { return self.asked = nil }
                // Nor need it move for the same answer.
                guard self.answer != .some(destination) else { return }
                self.answer = .some(destination)
                self.show(self.view.wouldOpen(destination, query.modifiers))
            }
        }
    }

    private func show(_ hand: Bool) {
        if view.overOpenableLink != hand { view.overOpenableLink = hand }
    }
}
