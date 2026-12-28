import AppKit

/// Shows the hand over what a left click would open, which the engine can't
/// while a program has the mouse. The answer is `linkClick(for:)`'s own; files
/// are looked at off the main thread, so a dead network volume can't hang it.
@MainActor
final class LinkHover {
    private unowned let view: Ghostty.SurfaceView
    private var modifiers: NSEvent.ModifierFlags = []
    /// Half a cell across and down, so a move within one asks nothing.
    private var spot: SIMD2<Int>?
    private var asked: LinkQuery?
    private var answered = true
    private var checking = false
    private var lastScroll: TimeInterval = 0
    /// The engine reads the whole wrapped line under the mouse, which is slow
    /// on a huge one, so looks take at most a twentieth of the time.
    private var restUntil: TimeInterval = 0
    /// Runs while the mouse is over the terminal: output, a thread switch or
    /// another window can change what is under a still mouse unannounced.
    private var timer: Timer?

    private static let interval: TimeInterval = 0.25
    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(_ view: Ghostty.SurfaceView) {
        self.view = view
    }

    deinit { timer?.invalidate() }

    /// `linkHeld`: a press on a link still waits for its release.
    func mouseMoved(_ event: NSEvent, linkHeld: Bool) {
        guard event.type == .mouseMoved else {
            if !linkHeld { hide() }
            return
        }
        if timer == nil {
            let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            timer.tolerance = Self.interval / 5
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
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

    func hide() {
        asked = nil
        show(false)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        spot = nil
        hide()
    }

    private func tick() {
        if !answered { show(false) }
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
        guard query != asked else { return }
        asked = query
        answered = query.candidates.isEmpty
        if answered { show(false) } else { check() }
    }

    /// One look at a time: a hung one holds up the hand, not a queue of others.
    private func check() {
        guard !checking, !answered, let query = asked else { return }
        checking = true
        // Weak all the way: a hung look must not outlive the terminal it is for.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let destination = query.destination
            DispatchQueue.main.async {
                guard let self else { return }
                self.checking = false
                guard self.asked == query else { return self.check() }
                // `wouldOpen` moves the engine's mouse, which must not drag.
                guard NSEvent.pressedMouseButtons == 0 else { return self.asked = nil }
                self.answered = true
                self.show(self.view.wouldOpen(destination, query.modifiers))
            }
        }
    }

    private func show(_ hand: Bool) {
        if view.overOpenableLink != hand { view.overOpenableLink = hand }
    }
}
