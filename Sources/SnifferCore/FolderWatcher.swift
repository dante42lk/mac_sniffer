import CoreServices
import Darwin
import Dispatch
import Foundation

public enum WatcherEvent: Sendable, Equatable {
    /// De-duplicated absolute paths (spelled under the watched root) that changed.
    case changed([String])
    /// Changes were lost or the root itself moved; the watcher has stopped.
    case overflow
}

/// Watches a folder tree with FSEvents (file-level events, 1 s latency) and delivers batches of changed paths.
/// Stops on `stop()`, on deinit, or after sending `.overflow`.
public final class FolderWatcher: Sendable {
    public let events: AsyncStream<WatcherEvent>
    private let handler: Handler
    private let queue: DispatchQueue

    /// More paths than this in one callback is treated as an overflow.
    public static let maxPathsPerCallback = 8192

    /// Nil if the stream could not be started. `ignoredPaths` are dropped along with everything below them.
    public init?(rootPath: String, ignoredPaths: Set<String> = []) {
        let root = TreeChanges.normalize(rootPath)
        let queue = DispatchQueue(label: "MacSniffer.FolderWatcher")
        let (events, continuation) = AsyncStream.makeStream(of: WatcherEvent.self, bufferingPolicy: .unbounded)
        // FSEvents reports resolved paths (/private/var/... for /var/...); they are mapped back to `root`.
        let resolved = realpath(root, nil).map { pointer -> String in
            defer { free(pointer) }
            return String(cString: pointer)
        } ?? root
        let handler = Handler(root: root, resolvedRoot: resolved, ignoredPaths: ignoredPaths,
                              continuation: continuation, queue: queue)

        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(handler).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let handler = Unmanaged<Handler>.fromOpaque(info).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            handler.receive(list, flags: Array(UnsafeBufferPointer(start: flags, count: count)))
        }
        let createFlags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents
            | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot
            | kFSEventStreamCreateFlagUseCFTypes)
        guard let stream = FSEventStreamCreate(kCFAllocatorDefault, callback, &context, [root] as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1.0,
                                               createFlags) else {
            continuation.finish()
            return nil
        }
        FSEventStreamSetDispatchQueue(stream, queue)
        handler.stream = stream
        guard FSEventStreamStart(stream) else {
            queue.sync { handler.teardown() }
            return nil
        }
        self.events = events
        self.handler = handler
        self.queue = queue
    }

    deinit { stop() }

    /// Stops the stream and finishes `events`. Safe to call more than once. Must not be called on the
    /// watcher's own queue (it never is: nothing outside this type runs there).
    public func stop() {
        queue.sync { handler.teardown() }
    }

    /// Paths from one callback, mapped from `resolvedRoot` to `root`, without trailing slashes, de-duplicated,
    /// limited to below `root` (the root itself excluded) and with ignored paths dropped.
    public static func relevantPaths(_ paths: [String], root: String, resolvedRoot: String,
                                     ignoredPaths: Set<String>) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in paths {
            var path = TreeChanges.normalize(raw)
            if resolvedRoot != root, TreeChanges.isPath(path, within: resolvedRoot) {
                path = root + path.dropFirst(resolvedRoot.count)
                if root == "/" && path.hasPrefix("//") { path.removeFirst() }
            }
            guard path != root, TreeChanges.isPath(path, within: root),
                  !ignoredPaths.contains(where: { TreeChanges.isPath(path, within: $0) }),
                  seen.insert(path).inserted else { continue }
            result.append(path)
        }
        return result
    }

    /// State touched only on the watcher's queue (callbacks and teardown both run there).
    private final class Handler: @unchecked Sendable {
        let root: String
        let resolvedRoot: String
        let ignoredPaths: Set<String>
        let continuation: AsyncStream<WatcherEvent>.Continuation
        let queue: DispatchQueue
        var stream: FSEventStreamRef?
        /// Set on overflow; the stream is torn down right after the callback returns.
        private var closing = false
        private var stopped = false

        init(root: String, resolvedRoot: String, ignoredPaths: Set<String>,
             continuation: AsyncStream<WatcherEvent>.Continuation, queue: DispatchQueue) {
            self.root = root
            self.resolvedRoot = resolvedRoot
            self.ignoredPaths = ignoredPaths
            self.continuation = continuation
            self.queue = queue
        }

        func receive(_ paths: [String], flags: [FSEventStreamEventFlags]) {
            guard !closing, !stopped else { return }
            let lost = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs
                | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped
                | kFSEventStreamEventFlagRootChanged)
            if paths.count > FolderWatcher.maxPathsPerCallback || flags.contains(where: { $0 & lost != 0 }) {
                continuation.yield(.overflow)
                continuation.finish()
                closing = true
                // Not from inside the stream's own callback.
                queue.async { self.teardown() }
                return
            }
            // Volumes mounting or unmounting below the root are not part of the scan.
            let mount = FSEventStreamEventFlags(kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount)
            let changed = zip(paths, flags).filter { $0.1 & mount == 0 }.map(\.0)
            let relevant = FolderWatcher.relevantPaths(changed, root: root, resolvedRoot: resolvedRoot,
                                                       ignoredPaths: ignoredPaths)
            if !relevant.isEmpty { continuation.yield(.changed(relevant)) }
        }

        func teardown() {
            guard !stopped else { return }
            stopped = true
            if let stream {
                FSEventStreamStop(stream)
                FSEventStreamInvalidate(stream)
                FSEventStreamRelease(stream)
                self.stream = nil
            }
            continuation.finish()
        }
    }
}
