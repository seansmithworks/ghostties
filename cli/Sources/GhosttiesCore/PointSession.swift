import Foundation

/// A page that answers DevTools commands. The app's is a `CEFBrowserView`.
@MainActor
public protocol PageDevTools: AnyObject {
    /// Runs `method`. `done` gets its result, or nil when the page refused it
    /// or went away before answering.
    func run(_ method: String, _ params: [String: Any], done: @escaping @MainActor ([String: Any]?) -> Void)
}

/// One go at pointing: what is picked on a page, what the user wants of it,
/// a clip of what happens there, and sending that.
///
/// The page is only ever asked what is on it. `browser-point.js` says which
/// element was clicked and draws the pins; the note, the dials and every
/// button are the app's own (`PointCard`), out of a page's reach, and this is
/// what they work on.
///
/// The script runs in an isolated world, so the page's own scripts can't call
/// it or answer in its place. It is asked for one message at a time, with a
/// call that settles when there is one; a page that navigates drops that
/// call, which is how the end of the page is known. If something was picked
/// or recorded by then, it is put back on the page that comes next (a dev server reloads
/// whenever a file is saved).
@MainActor
public final class PointSession {
    public enum Phase: Equatable, Sendable {
        case open, sending, sent
    }

    private enum State: Equatable {
        case starting, running(context: Int), ended
    }

    // MARK: What the card shows

    public private(set) var picks: [PointPick] = []
    public private(set) var selectedID: PointPick.ID?
    /// A finished clip, and whether the card shows it instead of a pick.
    public private(set) var clip: PointNote.Clip?
    public private(set) var isClipShown = false
    public private(set) var phase: Phase = .open
    /// Where it went, when that isn't what the user expects.
    public private(set) var notice: String?
    /// Whether what was picked is in the lower half of the page, where the
    /// card would be.
    public private(set) var isLow = false
    /// Set while the note should get the keys, until it has them: straight
    /// after pointing at something, you say what about it. A new number each
    /// time, so that the card can tell one ask from the next.
    public private(set) var ask: Int?
    private var asks = 0

    public var selected: PointPick? { picks.first { $0.id == selectedID } }
    public var isRecording: Bool { recorder.isRunning }
    /// How long the clip being recorded is by now.
    public var elapsed: TimeInterval { recorder.elapsed }
    public var canSend: Bool { phase == .open && !isRecording && (!picks.isEmpty || clip != nil) && place != nil }

    // MARK: Workings

    /// Takes a note and its clip's pictures, and says when it's done where it
    /// went, or nil when that is just where the user sent it.
    public typealias Delivery = (PointNote, [PointRecorder.Frame], @escaping (String?) -> Void) -> Void
    /// Runs its closure later, on the main actor.
    public typealias Later = (TimeInterval, @escaping @MainActor () -> Void) -> Void

    private let page: PageDevTools
    private let script: String
    private let deliver: Delivery
    private let onChange: () -> Void
    private let onEnd: () -> Void
    private let later: Later
    private let now: () -> TimeInterval
    private lazy var recorder = PointRecorder(
        page: page, now: now, later: later, onFull: { [weak self] in self?.cut() }, onLast: { [weak self] in self?.showMarks() })
    /// A clip's last picture is on its way, and the marks aren't to be in it.
    private var isLastPictureDue = false
    private var cuts = 0
    private var moments: [PointNote.Clip.Moment] = []
    /// A page can make things happen all by itself.
    private static let mostMoments = 500
    private var state: State = .starting
    /// The page's address and width.
    private var place: (url: String, width: Double)?
    /// Tries left at finding the next page.
    private var tries = 0
    private static let mostTries = 20

    /// `onChange` is told after anything the card shows has changed.
    public init(
        page: PageDevTools,
        script: String,
        deliver: @escaping Delivery,
        onChange: @escaping () -> Void,
        onEnd: @escaping () -> Void,
        now: (() -> TimeInterval)? = nil,
        later: Later? = nil
    ) {
        self.page = page
        self.script = script
        self.deliver = deliver
        self.onChange = onChange
        self.onEnd = onEnd
        self.later = later ?? { delay, act in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { act() } }
        }
        self.now = now ?? { ProcessInfo.processInfo.systemUptime }
    }

    // MARK: What the user does

    /// Shows a pick on the card, or puts the card away (nil).
    public func select(_ id: PointPick.ID?) {
        guard phase == .open, !isRecording else { return }
        selectedID = id
        isClipShown = false
        askForKeys(selected != nil)
        changed()
    }

    /// The note has the keys. Whoever takes them from it keeps them.
    public func tookKeys() { ask = nil }

    private func askForKeys(_ wanted: Bool) {
        if wanted { asks += 1 }
        ask = wanted ? asks : nil
    }

    public func write(_ note: String) {
        guard isClipShown else { return change { $0.note = note } }
        guard phase == .open, clip?.note != note else { return }
        clip?.note = note
        onChange()
    }

    /// Starts a clip, in place of any there was. The page works as it always
    /// does meanwhile.
    public func record() {
        guard phase == .open, !isRecording else { return }
        select(nil)
        clip = nil
        moments = []
        recorder.start()
        changed()
        // Asked for after the page has put the marks away, so none is in it.
        recorder.begin()
    }

    /// The user is done, and says what about it next.
    public func stop() {
        guard isRecording else { return }
        cut()
        showClip()
    }

    /// Ends the clip. At its limit this happens by itself, while the user may
    /// be typing somewhere: the card shows it, and doesn't take the keys.
    private func cut() {
        clip = PointNote.Clip(seconds: max(1, recorder.elapsed.rounded(.down)), moments: moments)
        recorder.stop()
        isLastPictureDue = recorder.isAsking
        cuts += 1
        // A page that takes too long gets the marks back, and the clip goes without.
        let cut = cuts
        later(1) { [weak self] in
            guard let self, cut == cuts, isLastPictureDue, !isRecording else { return }
            recorder.dropLast()
            showMarks()
        }
        select(nil)
        isClipShown = true
        onChange()
    }

    private func showMarks() {
        guard isLastPictureDue else { return }
        isLastPictureDue = false
        if state != .ended { show() }
    }

    public func showClip() {
        guard phase == .open, !isRecording, clip != nil else { return }
        select(nil)
        isClipShown = true
        askForKeys(true)
        onChange()
    }

    /// Turns one of the selected pick's dials to the nearest step.
    public func turn(_ dial: Int, to value: Double) {
        change { pick in
            guard pick.dials.indices.contains(dial) else { return }
            let turned = pick.dials[dial]
            let steps = ((value - turned.low) / turned.step).rounded()
            pick.dials[dial].to = min(max(turned.low + steps * turned.step, turned.low), turned.high)
        }
    }

    /// Puts a dial back to the page's own value.
    public func reset(_ dial: Int) {
        change { if $0.dials.indices.contains(dial) { $0.dials[dial].to = $0.dials[dial].from } }
    }

    private func change(_ act: (inout PointPick) -> Void) {
        guard phase == .open, let index = picks.firstIndex(where: { $0.id == selectedID }) else { return }
        let before = picks[index]
        act(&picks[index])
        guard picks[index] != before else { return }
        changed(onPage: picks[index].dials != before.dials)
    }

    /// Takes the selected pick off, or the clip.
    public func remove() {
        guard phase == .open, selectedID != nil || isClipShown else { return }
        if isClipShown {
            clip = nil
            recorder.discard()
        }
        picks.removeAll { $0.id == selectedID }
        select(nil)
    }

    /// First puts the card away (its pins stay), then stops pointing.
    public func escape() {
        if phase == .open, selected != nil || isClipShown { select(nil) } else if !isRecording { end() }
    }

    /// Sends it all, once. If it went somewhere else, that stays up until
    /// the user has read it, and then this puts it away.
    public func send() {
        if notice != nil { return end() }
        guard canSend, let place else { return }
        phase = .sending
        changed(onPage: false)
        let note = PointNote(url: place.url, width: place.width, picks: picks, clip: clip)
        deliver(note, clip == nil ? [] : recorder.frames) { [weak self] notice in
            guard let self, phase == .sending else { return }
            self.notice = notice
            phase = .sent
            changed(onPage: false)
            // Long enough to read that it went.
            if notice == nil { later(0.7) { [weak self] in self?.end() } }
        }
    }

    /// Takes everything off the page.
    public func end() {
        guard state != .ended else { return }
        clear()
        recorder.discard()
        state = .ended
        onEnd()
    }

    private func changed(onPage: Bool = true) {
        if onPage { show() }
        onChange()
    }

    // MARK: The page

    public func start() {
        page.run("Page.getFrameTree", [:]) { [weak self] result in
            guard let self, state == .starting else { return }
            guard let frame = ((result?["frameTree"] as? [String: Any])?["frame"] as? [String: Any])?["id"] as? String else {
                return lost()
            }
            page.run("Page.createIsolatedWorld", ["frameId": frame, "worldName": "Ghostties"]) { [weak self] result in
                guard let self, state == .starting else { return }
                guard let context = result?["executionContextId"] as? Int else { return lost() }
                state = .running(context: context)
                evaluate("\(script)\n;ghosttiesPoint.start()") { [weak self] answered, _ in
                    guard let self, state != .ended else { return }
                    guard answered else { return lost() }
                    tries = Self.mostTries
                    if !picks.isEmpty || isRecording { show() }
                    listen()
                }
            }
        }
    }

    /// The page left, or wasn't there. With nothing to bring along, that is
    /// the end; otherwise the next one may take a moment to arrive.
    private func lost() {
        guard state != .ended else { return }
        guard phase != .sent, !picks.isEmpty || clip != nil || isRecording, tries > 0 else { return end() }
        tries -= 1
        // It may be there after all, and only have failed to answer.
        clear()
        state = .starting
        later(0.25) { [weak self] in
            if self?.state == .starting { self?.start() }
        }
    }

    private func clear() { evaluate("globalThis.ghosttiesPoint?.end()") { _, _ in } }

    /// Has the page draw what is picked, once no picture of it is due.
    private func show() {
        struct Shown: Encodable {
            var picks: [PointPick]
            var selected: PointPick.ID?
            var recording: Bool
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let json = try? encoder.encode(Shown(picks: picks, selected: selectedID, recording: isRecording || isLastPictureDue)) else { return }
        evaluate("ghosttiesPoint.show(\(String(decoding: json, as: UTF8.self)))") { _, _ in }
    }

    private func listen() {
        evaluate("ghosttiesPoint.next()") { [weak self] answered, message in
            guard let self, state != .ended else { return }
            guard answered, let message = message as? String,
                  let heard = try? JSONSerialization.jsonObject(with: Data(message.utf8)) as? [String: Any]
            else { return lost() }
            hear(heard)
            if state != .ended { listen() }
        }
    }

    private func hear(_ message: [String: Any]) {
        switch message["type"] as? String {
        case "place":
            guard let url = message["url"] as? String, let width = message["width"] as? Double else { return }
            let before = place
            place = (url, width)
            if before == nil { onChange() }
            if let before, before.url != url { note(.init(at: 0, did: .go, url: url)) }
        case "moment":
            if let moment: PointNote.Clip.Moment = Self.decode(message) { note(moment) }
        case "picked":
            guard phase == .open, !isRecording, let pick: PointPick = Self.decode(message["pick"]),
                  !picks.contains(where: { $0.id == pick.id }) else { return }
            picks.append(pick)
            isLow = message["low"] as? Bool ?? false
            select(pick.id)
        case "pressed":
            isLow = message["low"] as? Bool ?? false
            select(message["id"] as? String)
        case "escape":
            escape()
        default:
            end()
        }
    }

    /// Writes down something that happened while recording.
    private func note(_ moment: PointNote.Clip.Moment) {
        guard isRecording, moments.count < Self.mostMoments else { return }
        moments.append(moment)
        moments[moments.count - 1].at = recorder.elapsed
    }

    private static func decode<T: Decodable>(_ value: Any?) -> T? {
        guard let value, JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    /// Runs `expression` in the script's world. `done` gets whether it ran,
    /// and its value once it settles.
    private func evaluate(_ expression: String, done: @escaping @MainActor (Bool, Any?) -> Void) {
        guard case .running(let context) = state else { return }
        let params: [String: Any] = [
            "expression": expression,
            "contextId": context,
            "awaitPromise": true,
            "returnByValue": true,
        ]
        page.run("Runtime.evaluate", params) { result in
            done(result != nil && result?["exceptionDetails"] == nil, (result?["result"] as? [String: Any])?["value"])
        }
    }
}
