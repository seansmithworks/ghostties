import Foundation

/// Takes pictures of a page while a clip runs, a few each second.
///
/// Each picture is asked for once the one before it has arrived, so a slow
/// page gives fewer pictures and never a queue of them.
@MainActor
public final class PointRecorder {
    public struct Frame: Equatable, Sendable {
        /// Seconds in.
        public var at: Double
        public var jpeg: Data

        public init(at: Double, jpeg: Data) { (self.at, self.jpeg) = (at, jpeg) }
    }

    private static let longest: TimeInterval = 60

    private(set) var frames: [Frame] = []
    private(set) var isRunning = false
    private let page: PageDevTools
    private let now: () -> TimeInterval
    private let later: PointSession.Later
    /// Told when a clip has gone on for as long as one can.
    private let onFull: () -> Void
    /// Told when a stopped clip's last picture is in.
    private let onLast: () -> Void
    private var startedAt: TimeInterval = 0
    /// Whether a picture is on its way, also after the clip stopped.
    private(set) var isAsking = false
    /// Which clip a picture belongs to: one from an earlier clip is dropped.
    private var clip = 0

    init(
        page: PageDevTools, now: @escaping () -> TimeInterval, later: @escaping PointSession.Later,
        onFull: @escaping () -> Void, onLast: @escaping () -> Void
    ) {
        (self.page, self.now, self.later, self.onFull, self.onLast) = (page, now, later, onFull, onLast)
    }

    var elapsed: TimeInterval { now() - startedAt }

    /// Starts over. The first picture waits for `begin()`.
    func start() {
        discard()
        startedAt = now()
        isRunning = true
        let clip = self.clip
        later(Self.longest) { [weak self] in
            if let self, clip == self.clip, isRunning { onFull() }
        }
    }

    /// Takes the first picture, and the rest after it.
    func begin() { take(clip) }

    /// Takes no more. One already asked for still counts: it may show what
    /// the user stopped for.
    func stop() { isRunning = false }

    /// Doesn't wait for that one any longer.
    func dropLast() { clip += 1 }

    /// Stops, and lets go of everything taken.
    func discard() {
        isRunning = false
        clip += 1
        frames = []
    }

    private func take(_ clip: Int) {
        // An earlier clip's last picture may still be on its way. This one
        // starts once it is here.
        guard isRunning, clip == self.clip, !isAsking else { return }
        let at = elapsed
        isAsking = true
        page.run("Page.captureScreenshot", ["format": "jpeg", "quality": 70]) { [weak self] result in
            guard let self else { return }
            isAsking = false
            defer { if !isRunning { onLast() } }
            guard clip == self.clip else { return take(self.clip) }
            // A page on its way to the next one has no picture to give.
            if let encoded = result?["data"] as? String, let jpeg = Data(base64Encoded: encoded) {
                frames.append(Frame(at: at, jpeg: jpeg))
            }
            // Fewer as it goes on, to keep a long clip to some 150 pictures.
            later(at < 15 ? 0.25 : 0.5) { [weak self] in self?.take(clip) }
        }
    }

    /// The frames that tell the story, at most `most`: the first, the last,
    /// what each moment did, and the middle of whatever is left untold.
    nonisolated public static func telling(_ frames: [Frame], moments: [Double], most: Int = 12) -> [Frame] {
        guard let last = frames.indices.last else { return [] }
        guard frames.count > most else { return frames }
        var picked: Set<Int> = [0, last]
        // Too many moments to show: some from all along, not the first ones.
        let room = most - picked.count
        let shown = moments.count <= room ? moments : (0..<room).map { moments[$0 * (moments.count - 1) / max(room - 1, 1)] }
        for moment in shown {
            // Long enough after for the page to have answered.
            if let index = frames.firstIndex(where: { $0.at >= moment + 0.2 }) { picked.insert(index) }
        }
        while picked.count < most {
            let sorted = picked.sorted()
            let gaps = zip(sorted, sorted.dropFirst()).filter { $1 - $0 > 1 }
            guard let widest = gaps.max(by: { frames[$0.1].at - frames[$0.0].at < frames[$1.1].at - frames[$1.0].at }) else { break }
            picked.insert((widest.0 + widest.1) / 2)
        }
        return picked.sorted().map { frames[$0] }
    }
}
