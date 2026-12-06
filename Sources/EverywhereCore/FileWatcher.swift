import CoreServices
import Foundation

/// Reports file-system changes under a set of folders using FSEvents.
public final class FileWatcher {
    public struct Event: Sendable {
        public let path: String
        public let flags: UInt32

        /// The folder's contents must be re-read; individual events were dropped.
        public var mustRescan: Bool { flags & 0x1 != 0 }
        /// The event history cannot be trusted; rebuild the whole index.
        public var historyLost: Bool { flags & (0x8 | 0x20) != 0 }
        /// Marks the end of replayed history; carries no change.
        public var isHistoryDone: Bool { flags & 0x10 != 0 }
    }

    private var stream: FSEventStreamRef?
    private let queue: DispatchQueue
    private let handler: ([Event], UInt64) -> Void

    /// The newest event number the system has recorded.
    public static var currentEventID: UInt64 { FSEventsGetCurrentEventId() }

    /// Identifies the event history of the volume holding `path`. It changes when
    /// that history is reset, which makes saved event numbers meaningless.
    public static func volumeID(for path: String) -> String? {
        var st = stat()
        guard stat(path, &st) == 0, let uuid = FSEventsCopyUUIDForDevice(st.st_dev) else { return nil }
        return CFUUIDCreateString(nil, uuid) as String?
    }

    /// `since` replays changes recorded after that event number; nil starts from now.
    /// The handler runs on `queue` with a batch of events and the newest event number.
    public init?(paths: [String], since: UInt64?, queue: DispatchQueue,
                 handler: @escaping ([Event], UInt64) -> Void) {
        self.queue = queue
        self.handler = handler
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passRetained(self).toOpaque(), retain: nil, release: nil,
            copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, ids in
            guard let info, count > 0 else { return }
            let watcher = Unmanaged<FileWatcher>.fromOpaque(info).takeUnretainedValue()
            guard let list = unsafeBitCast(paths, to: NSArray.self) as? [String] else { return }
            var events: [Event] = []
            events.reserveCapacity(count)
            var newest: UInt64 = 0
            for i in 0..<min(count, list.count) {
                events.append(Event(path: list[i], flags: flags[i]))
                newest = max(newest, ids[i])
            }
            watcher.handler(events, newest)
        }
        let flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
            | kFSEventStreamCreateFlagNoDefer
        guard let stream = FSEventStreamCreate(
            nil, callback, &context, paths as CFArray,
            since ?? FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3,
            FSEventStreamCreateFlags(flags)) else {
            Unmanaged.passUnretained(self).release()
            return nil
        }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            stop()
            return nil
        }
    }

    public func stop() {
        guard let stream else { return }
        self.stream = nil
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        // Balance the retain held for the callback once any in-flight batch is done.
        queue.async { Unmanaged.passUnretained(self).release() }
    }
}
