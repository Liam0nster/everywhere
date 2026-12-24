import Foundation

/// Sorts entries by name and lays their names out in that order.
enum IndexBuilder {
    /// Drops tombstones and returns the entries in case-insensitive name order.
    static func finalize(_ source: EntryColumns) -> EntryColumns {
        let total = source.count
        var liveEntries: [Int32] = []
        liveEntries.reserveCapacity(total)
        for i in 0..<total where source.flags[i] & EntryFlags.deleted == 0 { liveEntries.append(Int32(i)) }

        // An 8-byte big-endian prefix of the folded name settles most comparisons.
        var prefix = [UInt64](repeating: 0, count: total)
        source.withRaw { v in
            for e in liveEntries {
                let low = v.low(Int(e))
                var key: UInt64 = 0
                for k in 0..<8 { key = key << 8 | (k < low.count ? UInt64(low[k]) : 0) }
                prefix[Int(e)] = key
            }
            prefix.withUnsafeBufferPointer { prefix in
                liveEntries.sort { a, b in
                    let x = prefix[Int(a)], y = prefix[Int(b)]
                    return x != y ? x < y : v.nameOrder(Int(a), Int(b))
                }
            }
        }

        var newNumber = [Int32](repeating: -1, count: total)
        for (new, old) in liveEntries.enumerated() { newNumber[Int(old)] = Int32(new) }

        var out = EntryColumns()
        let n = liveEntries.count
        out.blob.reserveCapacity(EntryColumns.capacity(for: source.blob.count))
        let room = EntryColumns.capacity(for: n)
        out.nameOff.reserveCapacity(room); out.nameLen.reserveCapacity(room)
        out.lowOff.reserveCapacity(room); out.lowLen.reserveCapacity(room)
        out.parent.reserveCapacity(room); out.size.reserveCapacity(room)
        out.mtime.reserveCapacity(room); out.flags.reserveCapacity(room)
        source.withRaw { v in
            for old in liveEntries {
                let i = Int(old)
                let name = v.name(i), low = v.low(i)
                let offset = UInt32(out.blob.count)
                out.blob.append(contentsOf: name)
                out.nameOff.append(offset)
                out.nameLen.append(UInt16(name.count))
                if v.lowOff[i] == v.nameOff[i] {
                    out.lowOff.append(offset)
                } else {
                    out.lowOff.append(UInt32(out.blob.count))
                    out.blob.append(contentsOf: low)
                }
                out.lowLen.append(UInt16(low.count))
                let p = Int(v.parent[i])
                out.parent.append(p >= 0 ? newNumber[p] : -1)
                out.size.append(v.size[i])
                out.mtime.append(v.mtime[i])
                out.flags.append(v.flags[i])
            }
        }
        return out
    }
}

/// Walks the configured roots on several threads and builds a `FileIndex`.
public final class DiskScanner {
    public let roots: [String]
    public let excludes: [String]

    private struct Job {
        let path: String
        /// Worker number in the high half, that worker's entry number in the low half.
        let ref: UInt64
    }

    private final class Store {
        var columns = EntryColumns()
        var parentRef: [UInt64] = []
    }

    private static let noParent = UInt64.max
    private let condition = NSCondition()
    private var stack: [Job] = []
    private var active = 0
    private var cancelled = false
    private var scanned = 0
    private let excludeSet: Set<String>

    public init(roots: [String], excludes: [String]) {
        self.roots = DiskScanner.normalize(roots: roots, excludes: excludes)
        self.excludes = excludes
        self.excludeSet = Set(excludes)
    }

    /// Resolves symlinks, drops anything that is not a folder, and drops roots
    /// that another root already covers.
    public static func normalize(roots: [String], excludes: [String]) -> [String] {
        var resolved: [String] = []
        for root in roots {
            guard let real = realpath(root, nil) else { continue }
            let path = String(cString: real)
            free(real)
            var st = stat()
            guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR, !resolved.contains(path) else { continue }
            resolved.append(path)
        }
        return resolved.filter { root in
            let covered = resolved.contains { $0 != root && isPath(root, inside: $0) }
            let behindExclude = excludes.contains { isPath(root, inside: $0) }
            return !covered || behindExclude
        }.sorted()
    }

    /// Files and folders found so far.
    public var progress: Int {
        condition.lock(); defer { condition.unlock() }
        return scanned
    }

    public func cancel() {
        condition.lock()
        cancelled = true
        condition.broadcast()
        condition.unlock()
    }

    /// Blocks until the scan finishes. Returns nil if cancelled.
    public func run() -> FileIndex? {
        let workers = max(2, min(16, ProcessInfo.processInfo.activeProcessorCount))
        let stores = (0..<workers).map { _ in Store() }

        for root in roots {
            var st = stat()
            guard lstat(root, &st) == 0 else { continue }
            let local = UInt64(stores[0].columns.count)
            Array(root.utf8).withUnsafeBufferPointer {
                stores[0].columns.append(name: $0, parent: -1, size: 0,
                                         mtime: UInt32(clamping: st.st_mtimespec.tv_sec),
                                         flags: EntryFlags.directory)
            }
            stores[0].parentRef.append(Self.noParent)
            stack.append(Job(path: root, ref: local))
        }
        scanned = stack.count

        let group = DispatchGroup()
        for w in 0..<workers {
            group.enter()
            let thread = Thread { [self] in
                // Never ask a cloud provider to download anything while indexing.
                setiopolicy_np(3 /* IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES */,
                               1 /* IOPOL_SCOPE_THREAD */, 1 /* ..._OFF */)
                work(UInt64(w), stores[w])
                group.leave()
            }
            thread.qualityOfService = .userInitiated
            thread.start()
        }
        group.wait()

        condition.lock()
        let wasCancelled = cancelled
        condition.unlock()
        if wasCancelled { return nil }

        let merged = Self.merge(stores)
        let sorted = IndexBuilder.finalize(merged)
        return FileIndex(columns: sorted, sortedCount: sorted.count, roots: roots, excludes: excludes)
    }

    private func work(_ worker: UInt64, _ store: Store) {
        let reader = DirectoryReader()
        var found: [Job] = []
        while true {
            condition.lock()
            while stack.isEmpty, active > 0, !cancelled { condition.wait() }
            if cancelled || stack.isEmpty {
                condition.broadcast()
                condition.unlock()
                return
            }
            let job = stack.removeLast()
            active += 1
            condition.unlock()

            found.removeAll(keepingCapacity: true)
            var added = 0
            reader.read(job.path) { item in
                guard store.columns.count < Int(UInt32.max),
                      store.columns.blob.count < Int(UInt32.max) - 2 * Int(UInt16.max) else { return }
                let local = UInt64(store.columns.count)
                store.columns.append(name: item.name, parent: 0, size: item.size, mtime: item.mtime, flags: item.flags)
                store.parentRef.append(job.ref)
                added += 1
                if item.descend {
                    let child = joinPath(job.path, String(decoding: item.name, as: UTF8.self))
                    if !excludeSet.contains(child) { found.append(Job(path: child, ref: worker << 32 | local)) }
                }
            }

            condition.lock()
            stack.append(contentsOf: found)
            active -= 1
            scanned += added
            condition.broadcast()
            condition.unlock()
        }
    }

    private static func merge(_ stores: [Store]) -> EntryColumns {
        var bases: [Int] = []
        var blobBases: [Int] = []
        var total = 0, blobTotal = 0
        for s in stores {
            bases.append(total); blobBases.append(blobTotal)
            total += s.columns.count; blobTotal += s.columns.blob.count
        }
        var out = EntryColumns()
        // Entry numbers are Int32 and name offsets UInt32; refuse anything larger.
        guard total < Int(Int32.max), blobTotal < Int(UInt32.max) else { return out }
        out.blob.reserveCapacity(blobTotal)
        for (w, s) in stores.enumerated() {
            let shift = UInt32(blobBases[w])
            out.blob.append(contentsOf: s.columns.blob)
            out.nameOff.append(contentsOf: s.columns.nameOff.map { $0 + shift })
            out.lowOff.append(contentsOf: s.columns.lowOff.map { $0 + shift })
            out.nameLen.append(contentsOf: s.columns.nameLen)
            out.lowLen.append(contentsOf: s.columns.lowLen)
            out.size.append(contentsOf: s.columns.size)
            out.mtime.append(contentsOf: s.columns.mtime)
            out.flags.append(contentsOf: s.columns.flags)
            out.parent.append(contentsOf: s.parentRef.map { ref in
                ref == noParent ? -1 : Int32(bases[Int(ref >> 32)] + Int(ref & 0xFFFF_FFFF))
            })
            // Release each worker's copy as soon as it is merged to keep peak memory down.
            s.columns = EntryColumns()
            s.parentRef = []
        }
        return out
    }
}
