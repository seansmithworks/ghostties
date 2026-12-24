import Foundation

/// Watches a directory via `DispatchSourceFileSystemObject` (vnode events on the
/// directory fd) and fires a debounced callback when contents change.
///
/// The callback coalesces bursts of filesystem activity (e.g. a bulk rewrite
/// touching several fixtures) into one reload ~150 ms after the last event.
/// Steady traffic can't hold the reload back past `maxWait`.
///
/// If the watched directory itself is deleted, the watcher cancels the source
/// and periodically retries until the directory reappears, so a one-shot
/// `rm -rf .ghostties/tasks && mkdir -p .ghostties/tasks` doesn't permanently
/// break the watch.
///
/// The `onChange` closure is always invoked on the main queue so callers can
/// mutate `@MainActor` state without hopping themselves. `stop()` is final:
/// called on the main thread, no `onChange` runs after it returns.
final class TaskFileWatcher {
    /// Set by `stop()` and `deinit`. A callback already queued on main holds
    /// this rather than the watcher, and checks it before firing.
    private final class StopFlag {
        private let lock = NSLock()
        private var stopped = false
        var isSet: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
        func set() { lock.lock(); stopped = true; lock.unlock() }
    }

    private let url: URL
    private let debounceInterval: DispatchTimeInterval
    private let maxWait: DispatchTimeInterval
    private let onChange: () -> Void
    private let now: () -> DispatchTime
    private let schedule: (DispatchQueue, DispatchTime, DispatchWorkItem) -> Void
    private let stopFlag = StopFlag()

    private let queue = DispatchQueue(label: "com.ghostties.taskfilewatcher", qos: .utility)
    private var source: DispatchSourceFileSystemObject?
    private var fd: Int32 = -1
    private var pendingReload: DispatchWorkItem?
    /// Latest time the current burst may fire; nil between bursts.
    private var burstDeadline: DispatchTime?
    /// An event arrived too close to the cap to move the pending fire, so one
    /// more fire is owed once things go quiet.
    private var owesTrailingFire = false
    private var retryItem: DispatchWorkItem?
    private var isRunning = false

    /// - Parameters:
    ///   - url: Directory to watch.
    ///   - debounceInterval: How long to wait after the last event before
    ///     firing `onChange`. Defaults to 150 ms.
    ///   - maxWait: Longest a run of events can postpone `onChange`, counted
    ///     from its first event. Defaults to 1 s.
    ///   - now, schedule: The clock and timer behind the debounce; tests
    ///     replace them.
    ///   - onChange: Invoked on the main queue after a debounced change event.
    init(url: URL,
         debounceInterval: DispatchTimeInterval = .milliseconds(150),
         maxWait: DispatchTimeInterval = .seconds(1),
         now: @escaping () -> DispatchTime = { .now() },
         schedule: @escaping (DispatchQueue, DispatchTime, DispatchWorkItem) -> Void = {
             $0.asyncAfter(deadline: $1, execute: $2)
         },
         onChange: @escaping () -> Void) {
        self.url = url
        self.debounceInterval = debounceInterval
        self.maxWait = maxWait
        self.now = now
        self.schedule = schedule
        self.onChange = onChange
    }

    deinit {
        stopFlag.set()
        stopInternal()
    }

    func start() {
        queue.async { [weak self] in self?.openAndWatch() }
    }

    func stop() {
        stopFlag.set()
        queue.async { [weak self] in self?.stopInternal() }
    }

    // MARK: - Private

    private func openAndWatch() {
        guard !isRunning, !stopFlag.isSet else { return }

        let path = url.path
        let descriptor = open(path, O_EVTONLY)
        guard descriptor >= 0 else {
            #if DEBUG
            print("[TaskFileWatcher] Failed to open \(path); scheduling retry")
            #endif
            scheduleRetry()
            return
        }

        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .extend, .rename, .delete, .attrib],
            queue: queue
        )

        src.setEventHandler { [weak self] in
            guard let self = self, let source = self.source else { return }
            let flags = source.data
            if flags.contains(.delete) || flags.contains(.rename) {
                // Directory gone (or moved). Tear down and retry until it reappears.
                self.stopInternal()
                self.scheduleRetry()
                return
            }
            self.scheduleDebouncedFire()
        }

        src.setCancelHandler { [descriptor] in
            // Capture the fd by value, not `[weak self]`: `deinit` ->
            // `stopInternal()` -> `src.cancel()` runs while `self` is already
            // deallocating, so a weak lookup here would find nil and leak
            // the descriptor.
            if descriptor >= 0 {
                close(descriptor)
            }
        }

        self.fd = descriptor
        self.source = src
        self.isRunning = true
        src.resume()

        // Always fire once on (re)attach so callers see current state after a
        // recreate cycle, not just incremental diffs.
        scheduleDebouncedFire()
    }

    private func scheduleDebouncedFire() {
        let current = now()
        let deadline = burstDeadline ?? current + maxWait
        burstDeadline = deadline
        // Near the cap, leave the pending fire alone: rescheduling it again
        // is what would let steady traffic starve it.
        // That fire may be milliseconds away and catch this event's file half
        // written, so another follows it.
        if pendingReload != nil, current + debounceInterval >= deadline {
            owesTrailingFire = true
            return
        }

        pendingReload?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.pendingReload = nil
            self.burstDeadline = nil
            if self.owesTrailingFire {
                self.owesTrailingFire = false
                self.scheduleDebouncedFire()
            }
            let callback = self.onChange
            let stopFlag = self.stopFlag
            DispatchQueue.main.async {
                guard !stopFlag.isSet else { return }
                callback()
            }
        }
        pendingReload = work
        schedule(queue, current + debounceInterval, work)
    }

    private func scheduleRetry() {
        retryItem?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.openAndWatch() }
        retryItem = work
        queue.asyncAfter(deadline: .now() + .milliseconds(500), execute: work)
    }

    private func stopInternal() {
        pendingReload?.cancel()
        pendingReload = nil
        burstDeadline = nil
        owesTrailingFire = false
        retryItem?.cancel()
        retryItem = nil
        // Invariant: exactly one path ever closes `fd`, and `fd` is cleared
        // the moment ownership of the close passes elsewhere. `src.cancel()`
        // hands the close to the cancel handler (which captured the
        // descriptor by value), so we must clear `fd` here too -- otherwise
        // a later `stopInternal()` call (source == nil, stale fd) closes the
        // same descriptor a second time after the OS has already reissued
        // it to something unrelated. Do not remove this without re-reading
        // the cancel handler's capture semantics above.
        if let src = source {
            src.cancel()
            source = nil
            fd = -1
        } else if fd >= 0 {
            close(fd)
            fd = -1
        }
        isRunning = false
    }

#if DEBUG
    /// Test-only: stands in for a vnode event.
    func debugSimulateEvent() {
        queue.sync { scheduleDebouncedFire() }
    }

    /// Test-only: runs a scheduled item where the timer would.
    func debugRun(_ item: DispatchWorkItem) {
        queue.sync { item.perform() }
    }

    /// Test-only: drains the watcher's serial queue (twice, to also flush
    /// anything a just-completed block enqueued, e.g. a source's cancel
    /// handler) and returns the resulting `fd`. Exists so tests can prove
    /// the single-owner-close invariant in `stopInternal()` without
    /// guessing at fd-reuse timing.
    func debugDrainAndReadFD() -> Int32 {
        queue.sync {}
        queue.sync {}
        return queue.sync { fd }
    }
#endif
}
