import Foundation

public enum EntryFlags {
    public static let directory: UInt8 = 1
    public static let deleted: UInt8 = 2
    public static let symlink: UInt8 = 4
}

public enum SortKey: Int, Sendable {
    case name, path, size, dateModified
}

/// Column-oriented storage for every indexed file and folder.
///
/// Names live in one byte blob. Each entry points at its name and at a
/// case-folded copy (which is the name itself when folding changes nothing).
/// A root entry has `parent == -1` and its name is the root's full path.
struct EntryColumns {
    var blob: [UInt8] = []
    var nameOff: [UInt32] = []
    var nameLen: [UInt16] = []
    var lowOff: [UInt32] = []
    var lowLen: [UInt16] = []
    var parent: [Int32] = []
    var size: [Int64] = []
    var mtime: [UInt32] = []
    var flags: [UInt8] = []

    var count: Int { parent.count }

    func withRaw<R>(_ body: (RawView) throws -> R) rethrows -> R {
        try blob.withUnsafeBufferPointer { blob in
            try nameOff.withUnsafeBufferPointer { nameOff in
                try nameLen.withUnsafeBufferPointer { nameLen in
                    try lowOff.withUnsafeBufferPointer { lowOff in
                        try lowLen.withUnsafeBufferPointer { lowLen in
                            try parent.withUnsafeBufferPointer { parent in
                                try size.withUnsafeBufferPointer { size in
                                    try mtime.withUnsafeBufferPointer { mtime in
                                        try flags.withUnsafeBufferPointer { flags in
                                            try body(RawView(
                                                blob: basePointer(blob), nameOff: basePointer(nameOff),
                                                nameLen: basePointer(nameLen), lowOff: basePointer(lowOff),
                                                lowLen: basePointer(lowLen), parent: basePointer(parent),
                                                size: basePointer(size), mtime: basePointer(mtime),
                                                flags: basePointer(flags), count: parent.count))
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// Appends an entry, storing a folded copy of the name only when it differs.
    mutating func append(name: UnsafeBufferPointer<UInt8>, parent p: Int32, size s: Int64,
                         mtime m: UInt32, flags f: UInt8) {
        let offset = UInt32(blob.count)
        blob.append(contentsOf: name)
        nameOff.append(offset)
        nameLen.append(UInt16(name.count))
        if let folded = Fold.name(name) {
            lowOff.append(UInt32(blob.count))
            lowLen.append(UInt16(folded.count))
            blob.append(contentsOf: folded)
        } else {
            lowOff.append(offset)
            lowLen.append(UInt16(name.count))
        }
        parent.append(p)
        size.append(s)
        mtime.append(m)
        flags.append(f)
    }
}

/// Unchecked pointers into `EntryColumns`, for the search loop.
struct RawView {
    let blob: UnsafePointer<UInt8>
    let nameOff: UnsafePointer<UInt32>
    let nameLen: UnsafePointer<UInt16>
    let lowOff: UnsafePointer<UInt32>
    let lowLen: UnsafePointer<UInt16>
    let parent: UnsafePointer<Int32>
    let size: UnsafePointer<Int64>
    let mtime: UnsafePointer<UInt32>
    let flags: UnsafePointer<UInt8>
    let count: Int

    static let maxDepth = 1024

    @inline(__always)
    func name(_ i: Int) -> UnsafeBufferPointer<UInt8> {
        UnsafeBufferPointer(start: blob + Int(nameOff[i]), count: Int(nameLen[i]))
    }

    @inline(__always)
    func low(_ i: Int) -> UnsafeBufferPointer<UInt8> {
        UnsafeBufferPointer(start: blob + Int(lowOff[i]), count: Int(lowLen[i]))
    }

    /// Writes the full path of entry `i` at the end of `buf` and returns that slice.
    func path(_ i: Int, lower: Bool, into buf: UnsafeMutableBufferPointer<UInt8>) -> UnsafeBufferPointer<UInt8> {
        let base = buf.baseAddress!
        var end = buf.count
        var cur = i
        var depth = 0
        while cur >= 0, depth < Self.maxDepth {
            let comp = lower ? low(cur) : name(cur)
            if depth > 0 {
                let isSlashRoot = parent[cur] < 0 && comp.count == 1 && comp[0] == 0x2F
                if !isSlashRoot {
                    guard end >= 1 else { break }
                    end -= 1
                    base[end] = 0x2F
                }
            }
            guard end >= comp.count else { break }
            end -= comp.count
            if comp.count > 0 { memcpy(base + end, comp.baseAddress, comp.count) }
            cur = Int(parent[cur])
            depth += 1
        }
        return UnsafeBufferPointer(start: base + end, count: buf.count - end)
    }

    @inline(__always)
    func nameOrder(_ a: Int, _ b: Int) -> Bool {
        let r = compareBytes(low(a), low(b))
        if r != 0 { return r < 0 }
        let r2 = compareBytes(name(a), name(b))
        return r2 != 0 ? r2 < 0 : a < b
    }
}

/// The in-memory index of every file and folder under the configured roots.
///
/// Entry numbers are stable for the life of the object: deletions leave a
/// tombstone and new entries are appended after the name-sorted region.
public final class FileIndex {
    public struct Row: Sendable {
        public let name: String
        public let parentPath: String
        public let size: Int64
        public let modified: UInt32
        public let isDirectory: Bool
        public var path: String { parentPath.isEmpty ? name : joinPath(parentPath, name) }
    }

    public let roots: [String]
    public let excludes: [String]

    var columns: EntryColumns
    /// Entries below this number are in name order.
    var sortedCount: Int
    var live: Int
    var changeCount: UInt64 = 0
    var children: [Int32: [Int32]]?
    var rootEntries: [(path: String, index: Int32)] = []
    var pathRank: [Int32] = []
    var pathRankChange: UInt64 = .max
    private var lock = pthread_rwlock_t()

    init(columns: EntryColumns, sortedCount: Int, roots: [String], excludes: [String]) {
        self.columns = columns
        self.sortedCount = sortedCount
        self.roots = roots
        self.excludes = excludes
        var live = 0
        for i in 0..<columns.count where columns.flags[i] & EntryFlags.deleted == 0 {
            live += 1
            if columns.parent[i] < 0 {
                let path = columns.withRaw { String(decoding: $0.name(i), as: UTF8.self) }
                rootEntries.append((path, Int32(i)))
            }
        }
        self.live = live
        pthread_rwlock_init(&lock, nil)
    }

    deinit { pthread_rwlock_destroy(&lock) }

    func read<R>(_ body: () throws -> R) rethrows -> R {
        pthread_rwlock_rdlock(&lock)
        defer { pthread_rwlock_unlock(&lock) }
        return try body()
    }

    func write<R>(_ body: () throws -> R) rethrows -> R {
        pthread_rwlock_wrlock(&lock)
        defer { pthread_rwlock_unlock(&lock) }
        return try body()
    }

    // MARK: Reading

    /// Number of files and folders currently in the index.
    public var count: Int { read { live } }

    /// Increases every time the index contents change.
    public var changes: UInt64 { read { changeCount } }

    public func row(_ entry: Int32) -> Row? {
        read {
            let i = Int(entry)
            guard i >= 0, i < columns.count, columns.flags[i] & EntryFlags.deleted == 0 else { return nil }
            return columns.withRaw { v in
                var name = String(decoding: v.name(i), as: UTF8.self)
                var parentPath = ""
                let p = Int(v.parent[i])
                if p >= 0 {
                    parentPath = Self.pathString(v, p)
                } else if name != "/" {
                    let url = URL(fileURLWithPath: name)
                    parentPath = url.deletingLastPathComponent().path
                    name = url.lastPathComponent
                }
                return Row(name: name, parentPath: parentPath, size: v.size[i], modified: v.mtime[i],
                           isDirectory: v.flags[i] & EntryFlags.directory != 0)
            }
        }
    }

    public func path(_ entry: Int32) -> String? { row(entry)?.path }

    static func pathString(_ v: RawView, _ i: Int) -> String {
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 8192) { buf in
            String(decoding: v.path(i, lower: false, into: buf), as: UTF8.self)
        }
    }

    // MARK: Searching

    /// Returns matching entry numbers in the requested order, or nil if cancelled.
    public func search(_ query: CompiledQuery, sort: SortKey = .name, ascending: Bool = true,
                       isCancelled: @escaping () -> Bool = { false }) -> [Int32]? {
        if sort == .path { preparePathRank() }
        return read {
            columns.withRaw { v -> [Int32]? in
                let sorted = Self.scan(v, 0..<min(sortedCount, v.count), query, isCancelled)
                let tail = Self.scan(v, min(sortedCount, v.count)..<v.count, query, isCancelled)
                guard var head = sorted, var extra = tail, !isCancelled() else { return nil }

                switch sort {
                case .name:
                    if !extra.isEmpty {
                        extra.sort { v.nameOrder(Int($0), Int($1)) }
                        head = Self.merge(head, extra) { v.nameOrder(Int($0), Int($1)) }
                    }
                case .size:
                    head.append(contentsOf: extra)
                    head.sort { a, b in
                        let x = v.size[Int(a)], y = v.size[Int(b)]
                        return x != y ? x < y : a < b
                    }
                case .dateModified:
                    head.append(contentsOf: extra)
                    head.sort { a, b in
                        let x = v.mtime[Int(a)], y = v.mtime[Int(b)]
                        return x != y ? x < y : a < b
                    }
                case .path:
                    head.append(contentsOf: extra)
                    let rank = pathRank
                    var keys = head.map { e -> UInt64 in
                        let p = Int(v.parent[Int(e)])
                        let r = p >= 0 && p < rank.count ? UInt64(UInt32(bitPattern: rank[p])) + 1 : 0
                        return r << 32 | UInt64(UInt32(bitPattern: e))
                    }
                    keys.sort()
                    head = keys.map { Int32(truncatingIfNeeded: $0) }
                }
                if !ascending { head.reverse() }
                return isCancelled() ? nil : head
            }
        }
    }

    private static func scan(_ v: RawView, _ range: Range<Int>, _ query: CompiledQuery,
                             _ isCancelled: @escaping () -> Bool) -> [Int32]? {
        guard !range.isEmpty else { return [] }
        let chunks = max(1, min(64, range.count / 16_384))
        let step = (range.count + chunks - 1) / chunks
        var parts = [[Int32]](repeating: [], count: chunks)
        var cancelled = [Bool](repeating: false, count: chunks)
        parts.withUnsafeMutableBufferPointer { parts in
            cancelled.withUnsafeMutableBufferPointer { cancelled in
                DispatchQueue.concurrentPerform(iterations: chunks) { k in
                    let lo = range.lowerBound + k * step
                    let hi = min(range.upperBound, lo + step)
                    let scratch = MatchScratch()
                    var out: [Int32] = []
                    var i = lo
                    while i < hi {
                        if (i - lo) & 0x3FFF == 0, isCancelled() { cancelled[k] = true; return }
                        if v.flags[i] & EntryFlags.deleted == 0, query.matches(i, v, scratch) {
                            out.append(Int32(i))
                        }
                        i += 1
                    }
                    parts[k] = out
                }
            }
        }
        if cancelled.contains(true) { return nil }
        if chunks == 1 { return parts[0] }
        var result: [Int32] = []
        result.reserveCapacity(parts.reduce(0) { $0 + $1.count })
        for part in parts { result.append(contentsOf: part) }
        return result
    }

    private static func merge(_ a: [Int32], _ b: [Int32], _ before: (Int32, Int32) -> Bool) -> [Int32] {
        var out: [Int32] = []
        out.reserveCapacity(a.count + b.count)
        var i = 0, j = 0
        while i < a.count, j < b.count {
            if before(b[j], a[i]) { out.append(b[j]); j += 1 } else { out.append(a[i]); i += 1 }
        }
        out.append(contentsOf: a[i...])
        out.append(contentsOf: b[j...])
        return out
    }

    /// Numbers every folder in depth-first order, which is path order.
    private func preparePathRank() {
        write {
            guard pathRankChange != changeCount else { return }
            ensureChildren()
            var rank = [Int32](repeating: 0, count: columns.count)
            var next: Int32 = 0
            var stack = rootEntries.map(\.index).sorted(by: >)
            while let dir = stack.popLast() {
                rank[Int(dir)] = next
                next += 1
                guard let kids = children?[dir] else { continue }
                for kid in kids.reversed() where columns.flags[Int(kid)] & EntryFlags.directory != 0 {
                    stack.append(kid)
                }
            }
            pathRank = rank
            pathRankChange = changeCount
        }
    }

    // MARK: Updating

    func ensureChildren() {
        guard children == nil else { return }
        var map: [Int32: [Int32]] = [:]
        for i in 0..<columns.count where columns.flags[i] & EntryFlags.deleted == 0 {
            let p = columns.parent[i]
            if p >= 0 { map[p, default: []].append(Int32(i)) }
        }
        children = map
    }

    /// Brings the index in line with the disk for each changed path.
    /// `rescan` re-reads everything below the path. Returns true if anything changed.
    @discardableResult
    public func apply(_ changes: [(path: String, rescan: Bool)]) -> Bool {
        guard !changes.isEmpty else { return false }
        return write {
            ensureChildren()
            let reader = DirectoryReader()
            var changed = false
            for change in changes where applyOne(change.path, rescan: change.rescan, reader) {
                changed = true
            }
            if changed { changeCount &+= 1 }
            return changed
        }
    }

    public func isExcluded(_ path: String) -> Bool {
        excludes.contains { isPath(path, inside: $0) }
    }

    private func applyOne(_ rawPath: String, rescan: Bool, _ reader: DirectoryReader) -> Bool {
        var path = rawPath
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        guard let root = rootEntries.filter({ isPath(path, inside: $0.path) })
            .max(by: { $0.path.utf8.count < $1.path.utf8.count }),
            !isExcluded(path) else { return false }

        let relative = path.utf8.dropFirst(root.path.utf8.count)
        let components = relative.split(separator: UInt8(ascii: "/")).map { Array($0) }

        var current = root.index
        var currentPath = root.path
        for (k, component) in components.enumerated() {
            let name = String(decoding: component, as: UTF8.self)
            let nextPath = joinPath(currentPath, name)
            guard let child = findChild(of: current, named: component) else {
                // First missing ancestor: add it (and everything below it).
                _ = k
                return add(path: nextPath, name: component, parent: current, parentPath: currentPath, reader)
            }
            current = child
            currentPath = nextPath
        }

        var st = stat()
        guard lstat(currentPath, &st) == 0 else {
            guard current != root.index else { return false }
            remove(current)
            return true
        }
        let i = Int(current)
        let isDir = st.st_mode & S_IFMT == S_IFDIR
        let wasDir = columns.flags[i] & EntryFlags.directory != 0
        // On a case-insensitive disk the old spelling still resolves after a
        // rename that only changes case. Replace the entry with the real name.
        if current != root.index, let last = components.last, let real = Self.nameOnDisk(currentPath),
           real != last {
            let parent = columns.parent[i]
            let parentPath = (currentPath as NSString).deletingLastPathComponent
            remove(current)
            if findChild(of: parent, named: real) == nil {
                _ = add(path: joinPath(parentPath, String(decoding: real, as: UTF8.self)), name: real,
                        parent: parent, parentPath: parentPath, reader)
            }
            return true
        }
        if isDir != wasDir, current != root.index, let last = components.last {
            let parent = columns.parent[i]
            remove(current)
            let parentPath = (currentPath as NSString).deletingLastPathComponent
            return add(path: currentPath, name: last, parent: parent, parentPath: parentPath, reader) || true
        }
        var changed = false
        let size = isDir ? 0 : Int64(st.st_size)
        let mtime = UInt32(clamping: st.st_mtimespec.tv_sec)
        if columns.size[i] != size || columns.mtime[i] != mtime {
            columns.size[i] = size
            columns.mtime[i] = mtime
            changed = true
        }
        if rescan, isDir {
            for kid in children?[current] ?? [] { remove(kid) }
            scanSubtree(current, currentPath, reader)
            changed = true
        }
        return changed
    }

    /// The name of the last path component exactly as stored on disk.
    private static func nameOnDisk(_ path: String) -> [UInt8]? {
        var request = attrlist()
        request.bitmapcount = 5
        request.commonattr = 0x1  // ATTR_CMN_NAME
        var buffer = [UInt8](repeating: 0, count: 2048)
        guard getattrlist(path, &request, &buffer, buffer.count, 0x1 /* FSOPT_NOFOLLOW */) == 0 else { return nil }
        return buffer.withUnsafeBytes { raw -> [UInt8]? in
            let offset = Int(raw.loadUnaligned(fromByteOffset: 4, as: Int32.self))
            let length = Int(raw.loadUnaligned(fromByteOffset: 8, as: UInt32.self))
            let start = 4 + offset
            guard offset >= 8, length > 1, start + length <= raw.count else { return nil }
            return Array(raw[start..<start + length - 1])
        }
    }

    private func findChild(of parent: Int32, named name: [UInt8]) -> Int32? {
        guard let kids = children?[parent] else { return nil }
        return columns.withRaw { v in
            name.withUnsafeBufferPointer { n in
                kids.first { compareBytes(v.name(Int($0)), n) == 0 }
            }
        }
    }

    private func add(path: String, name: [UInt8], parent: Int32, parentPath: String,
                     _ reader: DirectoryReader) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0, !name.isEmpty, name.count <= Int(UInt16.max),
              columns.count < Int(Int32.max) - 1 else { return false }
        let kind = st.st_mode & S_IFMT
        let isDir = kind == S_IFDIR
        let flags: UInt8 = isDir ? EntryFlags.directory : (kind == S_IFLNK ? EntryFlags.symlink : 0)
        let entry = appendEntry(name: name, parent: parent, size: isDir ? 0 : Int64(st.st_size),
                                mtime: UInt32(clamping: st.st_mtimespec.tv_sec), flags: flags)
        if isDir {
            // A folder on a different device than its parent is a mount point.
            var parentStat = stat()
            let sameDevice = lstat(parentPath, &parentStat) == 0 && parentStat.st_dev == st.st_dev
            if sameDevice, st.st_flags & 0x4000_0000 == 0 { scanSubtree(entry, path, reader) }
        }
        return true
    }

    @discardableResult
    private func appendEntry(name: [UInt8], parent: Int32, size: Int64, mtime: UInt32, flags: UInt8) -> Int32 {
        let entry = Int32(columns.count)
        name.withUnsafeBufferPointer {
            columns.append(name: $0, parent: parent, size: size, mtime: mtime, flags: flags)
        }
        children?[parent, default: []].append(entry)
        live += 1
        return entry
    }

    private func scanSubtree(_ dir: Int32, _ path: String, _ reader: DirectoryReader) {
        var pending: [(Int32, String)] = [(dir, path)]
        while let (parent, parentPath) = pending.popLast() {
            var subdirs: [(Int32, String)] = []
            reader.read(parentPath) { item in
                guard columns.count < Int(Int32.max) - 1,
                      columns.blob.count < Int(UInt32.max) - 2 * Int(UInt16.max) else { return }
                let entry = appendEntry(name: Array(item.name), parent: parent, size: item.size,
                                        mtime: item.mtime, flags: item.flags)
                if item.descend {
                    let childPath = joinPath(parentPath, String(decoding: item.name, as: UTF8.self))
                    if !isExcluded(childPath) { subdirs.append((entry, childPath)) }
                }
            }
            pending.append(contentsOf: subdirs)
        }
    }

    /// Tombstones an entry and everything below it.
    private func remove(_ entry: Int32) {
        let parent = columns.parent[Int(entry)]
        if parent >= 0, var siblings = children?[parent] {
            siblings.removeAll { $0 == entry }
            children?[parent] = siblings.isEmpty ? nil : siblings
        }
        var stack = [entry]
        while let e = stack.popLast() {
            let i = Int(e)
            guard columns.flags[i] & EntryFlags.deleted == 0 else { continue }
            columns.flags[i] |= EntryFlags.deleted
            live -= 1
            if let kids = children?.removeValue(forKey: e) { stack.append(contentsOf: kids) }
        }
    }

    // MARK: Snapshots

    func snapshot() -> (columns: EntryColumns, sortedCount: Int) {
        read { (columns, sortedCount) }
    }

    /// Share of the index that is tombstones or out of name order.
    var fragmentation: Double {
        read {
            guard columns.count > 0 else { return 0 }
            return Double(columns.count - live + (columns.count - sortedCount)) / Double(columns.count)
        }
    }

    /// A rebuilt copy with tombstones dropped and every entry in name order.
    func compacted() -> FileIndex {
        let source = snapshot().columns
        let sorted = IndexBuilder.finalize(source)
        return FileIndex(columns: sorted, sortedCount: sorted.count, roots: roots, excludes: excludes)
    }
}
