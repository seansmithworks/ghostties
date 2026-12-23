import Foundation

/// A page that answers DevTools commands. The app's is a `CEFBrowserView`.
@MainActor
public protocol PageDevTools: AnyObject {
    /// Runs `method`. `done` gets its result, or nil when the page refused it
    /// or went away before answering.
    func run(_ method: String, _ params: [String: Any], done: @escaping @MainActor ([String: Any]?) -> Void)
}

/// One go at pointing: what is picked on a page, what the user wants of it,
/// and sending that.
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
/// by then, it is put back on the page that comes next (a dev server reloads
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
    public var canSend: Bool { phase == .open && !picks.isEmpty && place != nil }

    // MARK: Workings

    /// Takes a note, and says when it's done where it went, or nil when that
    /// is just where the user sent it.
    public typealias Delivery = (PointNote, @escaping (String?) -> Void) -> Void
    /// Runs its closure later, on the main actor.
    public typealias Later = (TimeInterval, @escaping @MainActor () -> Void) -> Void

    private let page: PageDevTools
    private let script: String
    private let deliver: Delivery
    private let onChange: () -> Void
    private let onEnd: () -> Void
    private let later: Later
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
        later: @escaping Later = { delay, act in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { act() } }
        }
    ) {
        self.page = page
        self.script = script
        self.deliver = deliver
        self.onChange = onChange
        self.onEnd = onEnd
        self.later = later
    }

    // MARK: What the user does

    /// Shows a pick on the card, or puts the card away (nil).
    public func select(_ id: PointPick.ID?) {
        guard phase == .open else { return }
        selectedID = id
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
        change { $0.note = note }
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

    /// Takes the selected pick off.
    public func remove() {
        guard phase == .open, selectedID != nil else { return }
        picks.removeAll { $0.id == selectedID }
        select(nil)
    }

    /// First puts the card away (its pins stay), then stops pointing.
    public func escape() {
        if phase == .open, selected != nil { select(nil) } else { end() }
    }

    /// Sends it all, once. If it went somewhere else, that stays up until
    /// the user has read it, and then this puts it away.
    public func send() {
        if notice != nil { return end() }
        guard canSend, let place else { return }
        phase = .sending
        changed(onPage: false)
        deliver(PointNote(url: place.url, width: place.width, picks: picks)) { [weak self] notice in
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
                    if !picks.isEmpty { show() }
                    listen()
                }
            }
        }
    }

    /// The page left, or wasn't there. With nothing to bring along, that is
    /// the end; otherwise the next one may take a moment to arrive.
    private func lost() {
        guard state != .ended else { return }
        guard phase != .sent, !picks.isEmpty, tries > 0 else { return end() }
        tries -= 1
        // It may be there after all, and only have failed to answer.
        clear()
        state = .starting
        later(0.25) { [weak self] in
            if self?.state == .starting { self?.start() }
        }
    }

    private func clear() { evaluate("globalThis.ghosttiesPoint?.end()") { _, _ in } }

    /// Has the page draw what is picked.
    private func show() {
        struct Shown: Encodable {
            var picks: [PointPick]
            var selected: PointPick.ID?
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let json = try? encoder.encode(Shown(picks: picks, selected: selectedID)) else { return }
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
            let isFirst = place == nil
            place = (url, width)
            if isFirst { onChange() }
        case "picked":
            guard phase == .open, let pick: PointPick = Self.decode(message["pick"]),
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
