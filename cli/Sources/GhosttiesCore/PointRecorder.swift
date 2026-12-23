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

    /// Runs its closure later, on the main actor.
    public typealias Later = (TimeInterval, @escaping @MainActor () -> Void) -> Void

    private static let gap: TimeInterval = 0.25

    public private(set) var frames: [Frame] = []
    private let page: PageDevTools
    private let now: () -> TimeInterval
    private let later: Later
    private var startedAt: TimeInterval
    /// Which run of `start` a picture belongs to: a late one is dropped.
    private var run = 0
    private(set) var isRunning = false

    public init(page: PageDevTools, now: @escaping () -> TimeInterval, later: @escaping Later) {
        self.page = page
        self.now = now
        self.later = later
        self.startedAt = now()
    }

    public var elapsed: TimeInterval { now() - startedAt }

    /// Starts over.
    public func start() {
        frames = []
        startedAt = now()
        run += 1
        isRunning = true
        take(run)
    }

    public func stop() { isRunning = false }

    private func take(_ run: Int) {
        guard isRunning, run == self.run else { return }
        let at = elapsed
        page.run("Page.captureScreenshot", ["format": "jpeg", "quality": 70]) { [weak self] result in
            guard let self, isRunning, run == self.run else { return }
            // A page on its way to the next one has no picture to give.
            if let encoded = result?["data"] as? String, let jpeg = Data(base64Encoded: encoded) {
                frames.append(Frame(at: at, jpeg: jpeg))
            }
            later(Self.gap) { [weak self] in self?.take(run) }
        }
    }

    /// The frames that tell the story: the first, the one after each moment
    /// (when what it did shows), and the last, at most `most`.
    nonisolated public static func telling(_ frames: [Frame], moments: [Double], most: Int = 12) -> [Frame] {
        guard let last = frames.indices.last else { return [] }
        var picked: Set<Int> = [0, last]
        for moment in moments where picked.count < most {
            // A moment knows its whole second; what it did shows within one more.
            if let index = frames.firstIndex(where: { $0.at >= moment + 1 }) { picked.insert(index) }
        }
        // Room left: even steps through the rest.
        let room = min(most, frames.count)
        for step in 0..<room where picked.count < room { picked.insert(step * last / max(room - 1, 1)) }
        return picked.sorted().map { frames[$0] }
    }
}
