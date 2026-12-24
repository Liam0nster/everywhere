import AppKit
import EverywhereCore

enum Memory {
    /// Hands memory the app has already freed back to macOS.
    static func releaseFreed() {
        malloc_zone_pressure_relief(nil, 0)
    }
}

/// Owns the index: loads or builds it, keeps it current, and saves it.
/// Everything here runs on the main thread unless noted.
final class IndexController {
    enum State {
        case idle, loading, scanning, ready
    }

    private(set) var state = State.idle {
        didSet { NotificationCenter.default.post(name: .indexStateChanged, object: self) }
    }
    private(set) var index: FileIndex?
    /// Called (coalesced) after files on disk changed the index.
    var onContentChange: (() -> Void)?

    private let work = DispatchQueue(label: "index.work", qos: .userInitiated)
    private let watchQueue = DispatchQueue(label: "index.watch", qos: .utility)
    private var scanner: DiskScanner?
    private var watcher: FileWatcher?
    private var epoch = 0
    private var saveTimer: Timer?
    /// How often changes are written out. Anything newer is replayed from the
    /// file-system event history at the next launch.
    private static let saveInterval: TimeInterval = 30 * 60

    /// State shared with the watcher's queue.
    private let lock = NSLock()
    private var lastEventID: UInt64 = 0
    private var dirty = false
    private var notifyPending = false

    var scanProgress: Int { scanner?.progress ?? 0 }

    private var cacheURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Everywhere", isDirectory: true)
            .appendingPathComponent("index.bin")
    }

    /// Loads the saved index if it is still valid, otherwise scans.
    func start() {
        guard state == .idle else { return }
        state = .loading
        epoch += 1
        let epoch = epoch
        let roots = DiskScanner.normalize(roots: Prefs.roots, excludes: Prefs.excludes)
        let excludes = Prefs.excludes
        guard Prefs.bool(Prefs.Key.persistIndex), let url = cacheURL else {
            removeCache()
            beginScan()
            return
        }
        work.async {
            var loaded: (index: FileIndex, header: IndexCache.Header)?
            if let cache = IndexCache.load(from: url), cache.header.roots == roots,
               cache.header.excludes == excludes, cache.header.volumeIDs == Self.volumeIDs(roots) {
                loaded = cache
            }
            DispatchQueue.main.async {
                guard epoch == self.epoch else { return }
                if let loaded {
                    self.adopt(loaded.index, since: loaded.header.eventID)
                } else {
                    self.beginScan()
                }
            }
        }
    }

    /// Throws the index away and scans again, e.g. after the folder list changed.
    func rebuild() {
        stopWatching()
        scanner?.cancel()
        epoch += 1
        beginScan()
    }

    private func beginScan() {
        let epoch = epoch
        let scanner = DiskScanner(roots: Prefs.roots, excludes: Prefs.excludes)
        self.scanner = scanner
        state = .scanning
        // Changes made while scanning are replayed from this point afterwards.
        let eventID = FileWatcher.currentEventID
        work.async {
            let index = scanner.run()
            DispatchQueue.main.async {
                guard epoch == self.epoch else { return }
                self.scanner = nil
                guard let index else { return }
                self.adopt(index, since: eventID)
                self.lock.withLock { self.dirty = true }
                self.save()
            }
        }
    }

    private func adopt(_ index: FileIndex, since eventID: UInt64) {
        self.index = index
        lock.withLock { lastEventID = eventID }
        state = .ready
        startWatching(index, since: eventID)
        saveTimer?.invalidate()
        saveTimer = Timer.scheduledTimer(withTimeInterval: Self.saveInterval, repeats: true) { [weak self] _ in self?.save() }
        onContentChange?()
        // A moment later, once the scanner or cache reader has let go.
        work.asyncAfter(deadline: .now() + 2) { Memory.releaseFreed() }
    }

    // MARK: Watching

    private func startWatching(_ index: FileIndex, since eventID: UInt64) {
        let epoch = epoch
        let roots = index.roots
        guard !roots.isEmpty else { return }
        watcher = FileWatcher(paths: roots, since: eventID, queue: watchQueue) { [weak self] events, newest in
            // Runs on watchQueue.
            guard let self else { return }
            let lost = events.contains { event in
                event.historyLost || (event.mustRescan && roots.contains { isPath($0, inside: event.path) })
            }
            if lost {
                DispatchQueue.main.async {
                    if epoch == self.epoch { self.rebuild() }
                }
                return
            }
            let changes = events.filter { !$0.isHistoryDone }.map { (path: $0.path, rescan: $0.mustRescan) }
            let changed = index.apply(changes)
            let notify = self.lock.withLock { () -> Bool in
                self.lastEventID = max(self.lastEventID, newest)
                guard changed else { return false }
                self.dirty = true
                if self.notifyPending { return false }
                self.notifyPending = true
                return true
            }
            if notify {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    self.lock.withLock { self.notifyPending = false }
                    if epoch == self.epoch { self.onContentChange?() }
                }
            }
        }
    }

    private func stopWatching() {
        watcher?.stop()
        watcher = nil
        saveTimer?.invalidate()
        saveTimer = nil
    }

    // MARK: Saving

    private static func volumeIDs(_ roots: [String]) -> [String: String] {
        Dictionary(uniqueKeysWithValues: roots.map { ($0, FileWatcher.volumeID(for: $0) ?? "") })
    }

    private func removeCache() {
        if let url = cacheURL { try? FileManager.default.removeItem(at: url) }
    }

    /// Writes the index to disk in the background if it changed.
    func save(wait: Bool = false) {
        guard Prefs.bool(Prefs.Key.persistIndex) else {
            removeCache()
            return
        }
        guard state == .ready, let index, let url = cacheURL else { return }
        // Read the event number before the snapshot so no change can be missed.
        let (wasDirty, eventID) = lock.withLock { () -> (Bool, UInt64) in
            defer { dirty = false }
            return (dirty, lastEventID)
        }
        guard wasDirty else { return }
        let job = {
            let header = IndexCache.Header(eventID: eventID, roots: index.roots, excludes: index.excludes,
                                           volumeIDs: Self.volumeIDs(index.roots))
            try? IndexCache.save(index, header: header, to: url)
            Memory.releaseFreed()
        }
        if wait { work.sync(execute: job) } else { work.async(execute: job) }
    }

    func shutdown() {
        scanner?.cancel()
        save(wait: true)
        stopWatching()
    }
}
