import Foundation

/// Reads one directory's entries and their metadata in bulk with
/// `getattrlistbulk`, which avoids a `stat` call per file.
final class DirectoryReader {
    struct Item {
        /// Valid only for the duration of the callback.
        let name: UnsafeBufferPointer<UInt8>
        let flags: UInt8
        let size: Int64
        let mtime: UInt32
        /// False for mount points and for cloud folders that are not downloaded.
        let descend: Bool
    }

    private static let capacity = 256 * 1024
    private let buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 8)
    private var request = attrlist()

    // <sys/attr.h>
    private static let cmnName: UInt32 = 0x0000_0001
    private static let cmnObjType: UInt32 = 0x0000_0008
    private static let cmnModTime: UInt32 = 0x0000_0400
    private static let cmnFlags: UInt32 = 0x0004_0000
    private static let cmnReturnedAttrs: UInt32 = 0x8000_0000
    private static let dirMountStatus: UInt32 = 0x0000_0004
    private static let fileDataLength: UInt32 = 0x0000_0200
    private static let mountPoint: UInt32 = 0x1
    private static let dataless: UInt32 = 0x4000_0000  // SF_DATALESS
    private static let typeDirectory: UInt32 = 2       // VDIR
    private static let typeSymlink: UInt32 = 5         // VLNK

    init() {
        request.bitmapcount = 5
        request.commonattr = Self.cmnReturnedAttrs | Self.cmnName | Self.cmnObjType
            | Self.cmnModTime | Self.cmnFlags
        request.dirattr = Self.dirMountStatus
        request.fileattr = Self.fileDataLength
    }

    deinit { buffer.deallocate() }

    /// Returns false when the directory could not be opened or read.
    @discardableResult
    func read(_ path: String, _ body: (Item) -> Void) -> Bool {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        while true {
            let n = getattrlistbulk(fd, &request, buffer, Self.capacity, 0)
            if n <= 0 { return n == 0 }
            var record = UnsafeRawPointer(buffer)
            for _ in 0..<n {
                let length = Int(record.loadUnaligned(as: UInt32.self))
                var field = record + 4
                let common = field.loadUnaligned(as: UInt32.self)
                let dirAttrs = field.loadUnaligned(fromByteOffset: 8, as: UInt32.self)
                let fileAttrs = field.loadUnaligned(fromByteOffset: 12, as: UInt32.self)
                field += 20
                record += length

                guard common & Self.cmnName != 0 else { continue }
                let nameOffset = Int(field.loadUnaligned(as: Int32.self))
                let nameLength = Int(field.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
                let name = UnsafeBufferPointer(
                    start: (field + nameOffset).assumingMemoryBound(to: UInt8.self),
                    count: max(0, nameLength - 1))
                field += 8

                var type: UInt32 = 0
                if common & Self.cmnObjType != 0 {
                    type = field.loadUnaligned(as: UInt32.self); field += 4
                }
                var seconds = 0
                if common & Self.cmnModTime != 0 {
                    seconds = field.loadUnaligned(as: Int.self); field += 16
                }
                var bsdFlags: UInt32 = 0
                if common & Self.cmnFlags != 0 {
                    bsdFlags = field.loadUnaligned(as: UInt32.self); field += 4
                }
                var mountStatus: UInt32 = 0
                if dirAttrs & Self.dirMountStatus != 0 {
                    mountStatus = field.loadUnaligned(as: UInt32.self); field += 4
                }
                var size: Int64 = 0
                if fileAttrs & Self.fileDataLength != 0 {
                    size = field.loadUnaligned(as: Int64.self); field += 8
                }

                guard name.count > 0, name.count <= Int(UInt16.max) else { continue }
                var flags: UInt8 = 0
                var descend = false
                if type == Self.typeDirectory {
                    flags = EntryFlags.directory
                    descend = mountStatus & Self.mountPoint == 0 && bsdFlags & Self.dataless == 0
                } else if type == Self.typeSymlink {
                    flags = EntryFlags.symlink
                }
                body(Item(name: name, flags: flags, size: max(0, size),
                          mtime: UInt32(clamping: seconds), descend: descend))
            }
        }
    }
}
