import Foundation

/// Saves the index to disk so the next launch does not have to rescan.
///
/// File layout: 8-byte magic, UInt32 header length, JSON header, then the
/// raw columns in a fixed order. The file is created readable by its owner only.
public enum IndexCache {
    public struct Header: Codable, Equatable {
        public var version = IndexCache.version
        public var count = 0
        public var sortedCount = 0
        public var blobCount = 0
        /// File-system event number the index is current up to.
        public var eventID: UInt64
        public var roots: [String]
        public var excludes: [String]
        /// Event-database identity of each root's volume when the index was saved.
        public var volumeIDs: [String: String]

        public init(eventID: UInt64, roots: [String], excludes: [String], volumeIDs: [String: String]) {
            self.eventID = eventID
            self.roots = roots
            self.excludes = excludes
            self.volumeIDs = volumeIDs
        }
    }

    static let version = 1
    private static let magic = Array("EVRYWHR\u{1}".utf8)

    public static func save(_ index: FileIndex, header template: Header, to url: URL) throws {
        let (c, sortedCount) = index.snapshot()
        var header = template
        header.count = c.count
        header.sortedCount = sortedCount
        header.blobCount = c.blob.count
        let json = try JSONEncoder().encode(header)

        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let temp = directory.appendingPathComponent(".\(url.lastPathComponent).\(getpid()).tmp")
        unlink(temp.path)
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        var ok = true
        func put<T>(_ array: [T]) {
            array.withUnsafeBytes { raw in
                var offset = 0
                while ok, offset < raw.count {
                    let n = write(fd, raw.baseAddress! + offset, min(raw.count - offset, 1 << 26))
                    if n <= 0 { ok = false } else { offset += n }
                }
            }
        }
        put(magic)
        put([UInt32(json.count)])
        put(Array(json))
        put(c.blob); put(c.nameOff); put(c.nameLen); put(c.lowOff); put(c.lowLen)
        put(c.parent); put(c.size); put(c.mtime); put(c.flags)
        close(fd)
        guard ok, rename(temp.path, url.path) == 0 else {
            unlink(temp.path)
            throw CocoaError(.fileWriteUnknown)
        }
    }

    /// Returns nil when there is no usable cache: missing, another version, or damaged.
    public static func load(from url: URL) -> (index: FileIndex, header: Header)? {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped), data.count >= 12,
              data.prefix(8).elementsEqual(magic) else { return nil }
        var cursor = 8
        func take<T>(_ count: Int, as _: T.Type) -> [T]? {
            let bytes = count * MemoryLayout<T>.stride
            guard count >= 0, bytes <= data.count - cursor else { return nil }
            let array = [T](unsafeUninitializedCapacity: EntryColumns.capacity(for: count)) { buffer, initialized in
                data.withUnsafeBytes { raw in
                    UnsafeMutableRawBufferPointer(buffer).copyMemory(
                        from: UnsafeRawBufferPointer(rebasing: raw[cursor..<cursor + bytes]))
                }
                initialized = count
            }
            cursor += bytes
            return array
        }

        guard let length = take(1, as: UInt32.self)?.first, Int(length) <= data.count - cursor,
              let header = try? JSONDecoder().decode(Header.self, from: data.subdata(in: cursor..<cursor + Int(length))),
              header.version == version else { return nil }
        cursor += Int(length)

        let n = header.count
        guard n >= 0, n < Int(Int32.max), header.blobCount >= 0, header.blobCount < Int(UInt32.max),
              header.sortedCount >= 0, header.sortedCount <= n else { return nil }
        var c = EntryColumns()
        guard let blob = take(header.blobCount, as: UInt8.self),
              let nameOff = take(n, as: UInt32.self), let nameLen = take(n, as: UInt16.self),
              let lowOff = take(n, as: UInt32.self), let lowLen = take(n, as: UInt16.self),
              let parent = take(n, as: Int32.self), let size = take(n, as: Int64.self),
              let mtime = take(n, as: UInt32.self), let flags = take(n, as: UInt8.self),
              cursor == data.count else { return nil }
        c.blob = blob; c.nameOff = nameOff; c.nameLen = nameLen; c.lowOff = lowOff; c.lowLen = lowLen
        c.parent = parent; c.size = size; c.mtime = mtime; c.flags = flags

        // Never trust offsets read from disk.
        let blobCount = blob.count
        for i in 0..<n {
            guard Int(nameOff[i]) + Int(nameLen[i]) <= blobCount,
                  Int(lowOff[i]) + Int(lowLen[i]) <= blobCount else { return nil }
            let p = Int(parent[i])
            guard p == -1 || (p >= 0 && p < n && p != i && flags[p] & EntryFlags.directory != 0) else { return nil }
        }
        let index = FileIndex(columns: c, sortedCount: header.sortedCount,
                              roots: header.roots, excludes: header.excludes)
        return (index.fragmentation > 0.1 ? index.compacted() : index, header)
    }
}
