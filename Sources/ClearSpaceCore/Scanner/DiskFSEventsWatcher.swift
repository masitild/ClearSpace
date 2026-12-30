import CoreServices
import Foundation

public struct DiskFSEvent: Sendable, Equatable {
    public let path: String
    public let flags: UInt32

    public init(path: String, flags: UInt32) {
        self.path = path
        self.flags = flags
    }
}

/// Read-only `CoreServices` `FSEvents` watcher that delivers deduplicated filesystem changes
/// for one or more directories on a background serial queue.
public final class DiskFSEventsWatcher: @unchecked Sendable {
    private static let relevantFlagsMask: FSEventStreamEventFlags = FSEventStreamEventFlags(
        kFSEventStreamEventFlagItemCreated
            | kFSEventStreamEventFlagItemRemoved
            | kFSEventStreamEventFlagItemRenamed
            | kFSEventStreamEventFlagItemModified
            | kFSEventStreamEventFlagRootChanged
            | kFSEventStreamEventFlagMustScanSubDirs
            | kFSEventStreamEventFlagUserDropped
            | kFSEventStreamEventFlagKernelDropped
    )

    private final class CallbackBox: @unchecked Sendable {
        let excludedPrefixKeys: [String]
        let onEvents: @Sendable ([String]) -> Void

        init(excludedPrefixKeys: [String], onEvents: @escaping @Sendable ([String]) -> Void) {
            self.excludedPrefixKeys = excludedPrefixKeys
            self.onEvents = onEvents
        }

        func isExcluded(_ pathKey: String) -> Bool {
            for prefix in excludedPrefixKeys {
                if pathKey == prefix || (prefix != "/" && pathKey.hasPrefix(prefix + "/")) {
                    return true
                }
            }
            return false
        }
    }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "com.clearspace.fsevents", qos: .utility)
    private var stream: FSEventStreamRef?

    public var isWatching: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stream != nil
    }

    public init() {}

    deinit {
        stop()
    }

    /// Starts watching `watchedURLs` (resolved via POSIX `realpath` so symlinked locations like
    /// `/tmp` and `/var/folders` register accurately with macOS `FSEvents`).
    /// Calling `start` stops any previously running stream first.
    @discardableResult
    public func start(
        watching watchedURLs: [URL],
        excludedPrefixes: [String] = [],
        latency: TimeInterval = 0.5,
        onEvents: @escaping @Sendable ([String]) -> Void
    ) -> Bool {
        stop()

        var seenPaths = Set<String>()
        var realWatchedPaths: [String] = []
        for url in watchedURLs {
            let real = DiskTreeUpdater.realPathString(url.standardizedFileURL.path)
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: real, isDirectory: &isDir), isDir.boolValue else {
                continue
            }
            let key = DiskTreeUpdater.canonicalPathKey(path: real)
            if seenPaths.insert(key).inserted {
                realWatchedPaths.append(real)
            }
        }

        guard !realWatchedPaths.isEmpty else {
            return false
        }

        var normalizedExclusions: [String] = []
        var seenExclusions = Set<String>()
        for raw in excludedPrefixes where !raw.isEmpty {
            let literalKey = DiskTreeUpdater.canonicalPathKey(path: raw)
            if seenExclusions.insert(literalKey).inserted {
                normalizedExclusions.append(literalKey)
            }
            let realKey = DiskTreeUpdater.canonicalPathKey(path: DiskTreeUpdater.realPathString(raw))
            if seenExclusions.insert(realKey).inserted {
                normalizedExclusions.append(realKey)
            }
        }

        let box = CallbackBox(excludedPrefixKeys: normalizedExclusions, onEvents: onEvents)
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(box).toOpaque(),
            retain: { ptr in
                guard let ptr else { return nil }
                return UnsafeRawPointer(Unmanaged<CallbackBox>.fromOpaque(ptr).retain().toOpaque())
            },
            release: { ptr in
                guard let ptr else { return }
                Unmanaged<CallbackBox>.fromOpaque(ptr).release()
            },
            copyDescription: nil
        )

        let callback: FSEventStreamCallback = { _, clientInfo, numEvents, eventPaths, eventFlags, _ in
            guard let clientInfo, numEvents > 0 else { return }
            let box = Unmanaged<CallbackBox>.fromOpaque(clientInfo).takeUnretainedValue()
            let cfPaths = unsafeBitCast(eventPaths, to: NSArray.self)
            var filtered: [String] = []
            var seen = Set<String>()

            for index in 0..<numEvents {
                let flags = eventFlags[index]
                if flags != 0 && (flags & DiskFSEventsWatcher.relevantFlagsMask) == 0 {
                    continue
                }
                guard let path = cfPaths[index] as? String else { continue }
                let key = DiskTreeUpdater.canonicalPathKey(path: path)
                if box.isExcluded(key) { continue }
                if seen.insert(key).inserted {
                    filtered.append(path)
                }
            }

            if !filtered.isEmpty {
                box.onEvents(filtered)
            }
        }

        let createFlags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes
                | kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagNoDefer
        )
        let clampedLatency = max(0.05, latency)

        guard let created = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            realWatchedPaths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            clampedLatency,
            createFlags
        ) else {
            return false
        }

        FSEventStreamSetDispatchQueue(created, queue)
        guard FSEventStreamStart(created) else {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            return false
        }

        lock.lock()
        self.stream = created
        lock.unlock()
        return true
    }

    public func stop() {
        lock.lock()
        guard let active = stream else {
            lock.unlock()
            return
        }
        stream = nil
        lock.unlock()

        FSEventStreamStop(active)
        FSEventStreamInvalidate(active)
        FSEventStreamRelease(active)
    }
}
