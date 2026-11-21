import Darwin
import Dispatch
import Foundation
import os

/// Parallel, read-only walk of a directory tree.
///
/// Each directory is read with one `getattrlistbulk` pass (name, type, device, file id, mount status,
/// link count and allocated size per entry), so no per-file `lstat` or URL is needed. At most
/// `options.maxConcurrency` directories are read at once on the global dispatch queue.
///
/// Ordering: a directory's child jobs are only queued in the same critical section that appends its
/// listing to the output buffer, and the buffer is yielded in order under that lock, so a parent's
/// listing always reaches the stream before any of its children's.
public final class DiskScanner: Sendable {
    private struct Job: Sendable {
        let id: Int
        let path: String
    }

    private struct State: Sendable {
        var continuation: AsyncStream<[DirectoryListing]>.Continuation?
        var started = false
        var finished = false
        /// LIFO, so the walk is roughly depth-first and the queue stays small.
        var queued: [Job] = []
        var inFlight = 0
        var buffer: [DirectoryListing] = []
        var lastFlush: UInt64 = 0

        mutating func flush(now: UInt64) {
            lastFlush = now
            guard !buffer.isEmpty else { return }
            continuation?.yield(buffer)
            buffer = []
        }

        mutating func finish() {
            guard !finished else { return }
            flush(now: DiskScanner.now())
            finished = true
            queued = []
            continuation?.finish()
            continuation = nil
        }
    }

    private static let flushInterval: UInt64 = 50_000_000
    private static let flushCount = 256
    private static let bufferSize = 64 * 1024

    private let rootPath: String
    /// Every path the walk skips: `ScanOptions.excludedPaths`, the Trash folders and, for `/`,
    /// `/System/Volumes`. Normalized (no trailing slash).
    public let excludedPaths: Set<String>
    /// Devices the walk stays on: the root's (and, for `/`, the Data volume's). Mounts elsewhere are skipped.
    public let allowedDevices: [dev_t]
    /// Excluded paths, keyed by parent directory path, so each directory costs one lookup.
    private let excludedNames: [String: Set<String>]
    private let maxConcurrency: Int
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let nextID = OSAllocatedUnfairLock(initialState: 1)
    private let hardLinks: OSAllocatedUnfairLock<Set<HardLinkKey>>

    public init(root: URL, options: ScanOptions = ScanOptions()) {
        let rootPath = DiskScanner.normalize(root.path)
        self.rootPath = rootPath
        maxConcurrency = max(1, options.maxConcurrency)

        var devices: [dev_t] = []
        var excluded = options.excludedPaths
        var st = stat()
        if stat(rootPath, &st) == 0 { devices.append(st.st_dev) }
        if options.excludesTrash {
            let home = options.homeDirectory ?? NSHomeDirectory()
            excluded.insert(DiskScanner.normalize(home) + "/.Trash")
            if rootPath == "/" {
                excluded.insert("/.Trashes")
                excluded.insert("/System/Volumes/Data/.Trashes")
            } else if DiskScanner.isMountPoint(rootPath, rootDevice: st.st_dev) {
                excluded.insert(rootPath + "/.Trashes")
            }
        }
        if rootPath == "/" {
            // User data lives on the Data volume, firmlinked into `/`; count it once via the firmlinks.
            if stat("/System/Volumes/Data", &st) == 0 { devices.append(st.st_dev) }
            excluded.insert("/System/Volumes")
        }
        allowedDevices = devices
        hardLinks = OSAllocatedUnfairLock(initialState: options.knownHardLinks)

        var byParent: [String: Set<String>] = [:]
        var normalizedExcluded: Set<String> = []
        for path in excluded {
            let normalized = DiskScanner.normalize(path)
            normalizedExcluded.insert(normalized)
            guard normalized != "/", let slash = normalized.lastIndex(of: "/") else { continue }
            let parent = slash == normalized.startIndex ? "/" : String(normalized[..<slash])
            byParent[parent, default: []].insert(String(normalized[normalized.index(after: slash)...]))
        }
        excludedNames = byParent
        excludedPaths = normalizedExcluded
    }

    /// Hard links counted so far (including `ScanOptions.knownHardLinks`). Call after the stream finishes.
    public func seenHardLinks() -> Set<HardLinkKey> { hardLinks.withLock { $0 } }

    /// Batches of listings; the root's listing (id 0) is in the first batch. A parent's listing is
    /// always delivered before any of its children's. Finishes when the walk completes or after cancel().
    /// May be called once.
    public func listings() -> AsyncStream<[DirectoryListing]> {
        let (stream, continuation) = AsyncStream.makeStream(of: [DirectoryListing].self,
                                                            bufferingPolicy: .unbounded)
        continuation.onTermination = { [weak self] _ in
            // Hop off: termination can be triggered from inside our own lock (finish()).
            guard let self else { return }
            DispatchQueue.global(qos: .utility).async { self.cancel() }
        }
        let first = state.withLock { s -> Bool in
            // Already started, or cancelled before the first call: hand back a finished stream.
            guard !s.started, !s.finished else { return false }
            s.started = true
            s.continuation = continuation
            s.lastFlush = DiskScanner.now()
            s.inFlight = 1
            return true
        }
        guard first else {
            continuation.finish()
            return stream
        }
        start(Job(id: 0, path: rootPath))
        scheduleFlushTick()
        return stream
    }

    public func cancel() {
        state.withLock { $0.finish() }
    }

    // MARK: - Scheduling

    private func start(_ job: Job) {
        DispatchQueue.global(qos: .userInitiated).async { [self] in process(job) }
    }

    private func scheduleFlushTick() {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(50)) { [self] in
            let finished = state.withLock { s -> Bool in
                if !s.finished, DiskScanner.now() - s.lastFlush >= DiskScanner.flushInterval {
                    s.flush(now: DiskScanner.now())
                }
                return s.finished
            }
            if !finished { scheduleFlushTick() }
        }
    }

    private func process(_ job: Job) {
        if state.withLock({ $0.finished }) {
            return
        }
        let (entries, children, unreadable) = read(job)
        let listing = DirectoryListing(id: job.id, path: job.path, entries: entries, unreadable: unreadable)
        let toStart = state.withLock { s -> [Job] in
            s.inFlight -= 1
            guard !s.finished else { return [] }
            s.buffer.append(listing)
            s.queued.append(contentsOf: children)
            let now = DiskScanner.now()
            if s.buffer.count >= DiskScanner.flushCount || now - s.lastFlush >= DiskScanner.flushInterval {
                s.flush(now: now)
            }
            let count = min(maxConcurrency - s.inFlight, s.queued.count)
            guard count > 0 else {
                if s.inFlight == 0 && s.queued.isEmpty { s.finish() }
                return []
            }
            s.inFlight += count
            let jobs = Array(s.queued.suffix(count))
            s.queued.removeLast(count)
            return jobs
        }
        for next in toStart { start(next) }
    }

    // MARK: - Reading one directory

    /// Entries (with directory ids assigned), the child directory jobs, and whether it was unreadable.
    private func read(_ job: Job) -> ([ScannedEntry], [Job], Bool) {
        let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | (job.id == 0 ? 0 : O_NOFOLLOW)
        let fd = open(job.path, flags)
        guard fd >= 0 else {
            let code = errno
            // Vanished (or replaced by a non-directory) since its parent was read: just empty.
            return ([], [], !(code == ENOENT || code == ENOTDIR))
        }
        defer { close(fd) }

        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr = attrgroup_t(bitPattern: Int32(truncatingIfNeeded: ATTR_CMN_RETURNED_ATTRS))
            | attrgroup_t(ATTR_CMN_ERROR) | attrgroup_t(ATTR_CMN_NAME) | attrgroup_t(ATTR_CMN_DEVID)
            | attrgroup_t(ATTR_CMN_OBJTYPE) | attrgroup_t(ATTR_CMN_CRTIME) | attrgroup_t(ATTR_CMN_MODTIME)
            | attrgroup_t(ATTR_CMN_ACCTIME) | attrgroup_t(ATTR_CMN_FILEID)
        request.dirattr = attrgroup_t(ATTR_DIR_MOUNTSTATUS)
        request.fileattr = attrgroup_t(ATTR_FILE_LINKCOUNT) | attrgroup_t(ATTR_FILE_ALLOCSIZE)

        let buffer = UnsafeMutableRawPointer.allocate(byteCount: DiskScanner.bufferSize, alignment: 16)
        defer { buffer.deallocate() }

        let excluded = excludedNames[job.path]
        let prefix = job.path == "/" ? "/" : job.path + "/"
        var entries: [ScannedEntry] = []
        var childPaths: [String] = []
        var childIndices: [Int] = []
        var unreadable = false

        while true {
            let count = getattrlistbulk(fd, &request, buffer, DiskScanner.bufferSize, 0)
            if count == 0 { break }
            if count < 0 {
                let code = errno
                if entries.isEmpty && code != ENOENT && code != ENOTDIR { unreadable = true }
                break
            }
            var record = UnsafeRawPointer(buffer)
            for _ in 0..<count {
                let length = Int(record.loadUnaligned(as: UInt32.self))
                defer { record += length }
                guard let entry = parse(record) else { continue }
                if let excluded, excluded.contains(entry.name) { continue }
                if entry.isDirectory {
                    let path = prefix + entry.name
                    if entry.mustCheckDevice(allowed: allowedDevices) {
                        if entry.isTrigger { continue }
                        var st = stat()
                        guard lstat(path, &st) == 0, allowedDevices.contains(st.st_dev) else { continue }
                    }
                    childIndices.append(entries.count)
                    childPaths.append(path)
                    entries.append(entry.scanned(size: 0))
                } else {
                    var size = entry.allocatedSize
                    if entry.isRegular && entry.linkCount > 1 {
                        let key = HardLinkKey(device: entry.device, inode: entry.fileID)
                        if !hardLinks.withLock({ $0.insert(key).inserted }) { size = 0 }
                    }
                    entries.append(entry.scanned(size: size))
                }
            }
        }

        guard !childIndices.isEmpty else { return (entries, [], unreadable) }
        let childCount = childIndices.count
        let firstID = nextID.withLock { id -> Int in
            defer { id += childCount }
            return id
        }
        var children: [Job] = []
        children.reserveCapacity(childIndices.count)
        for (offset, index) in childIndices.enumerated() {
            let id = firstID + offset
            entries[index].directoryID = id
            children.append(Job(id: id, path: childPaths[offset]))
        }
        return (entries, children, unreadable)
    }

    private struct RawEntry {
        var name: String
        var objectType: UInt32
        var device: dev_t
        var fileID: UInt64
        var mountStatus: UInt32
        var linkCount: UInt32
        var allocatedSize: Int64
        var created = 0.0
        var modified = 0.0
        var accessed = 0.0

        func scanned(size: Int64) -> ScannedEntry {
            ScannedEntry(name: name, size: size, directoryID: nil, created: created, modified: modified,
                         accessed: accessed, device: device, fileID: fileID)
        }

        var isDirectory: Bool { objectType == VDIR.rawValue }
        var isRegular: Bool { objectType == VREG.rawValue }
        var isTrigger: Bool { mountStatus & UInt32(DIR_MNTSTATUS_TRIGGER) != 0 }

        func mustCheckDevice(allowed: [dev_t]) -> Bool {
            mountStatus & UInt32(DIR_MNTSTATUS_MNTPOINT | DIR_MNTSTATUS_TRIGGER) != 0
                || !allowed.contains(device)
        }
    }

    /// Decodes one `getattrlistbulk` record. Fields appear in attribute-bit order and only when their
    /// bit is set in the returned set; values are 4-byte aligned, so 8-byte ones are loaded unaligned.
    private func parse(_ record: UnsafeRawPointer) -> RawEntry? {
        // uint32 length, then attribute_set_t (common, vol, dir, file, fork).
        let common = record.loadUnaligned(fromByteOffset: 4, as: attrgroup_t.self)
        let dir = record.loadUnaligned(fromByteOffset: 12, as: attrgroup_t.self)
        let file = record.loadUnaligned(fromByteOffset: 16, as: attrgroup_t.self)
        var field = record + 24

        if common & attrgroup_t(ATTR_CMN_ERROR) != 0 {
            let error = field.loadUnaligned(as: UInt32.self)
            field += 4
            if error != 0 { return nil }
        }
        guard common & attrgroup_t(ATTR_CMN_NAME) != 0 else { return nil }
        let nameOffset = Int(field.loadUnaligned(as: Int32.self))
        let nameLength = Int(field.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
        let name = String(decoding: UnsafeRawBufferPointer(start: field + nameOffset,
                                                           count: max(0, nameLength - 1)),
                          as: UTF8.self)
        field += 8

        var entry = RawEntry(name: name, objectType: 0, device: 0, fileID: 0, mountStatus: 0,
                             linkCount: 1, allocatedSize: 0)
        if common & attrgroup_t(ATTR_CMN_DEVID) != 0 {
            entry.device = field.loadUnaligned(as: dev_t.self)
            field += 4
        }
        if common & attrgroup_t(ATTR_CMN_OBJTYPE) != 0 {
            entry.objectType = field.loadUnaligned(as: UInt32.self)
            field += 4
        } else {
            return nil
        }
        if common & attrgroup_t(ATTR_CMN_CRTIME) != 0 {
            entry.created = DiskScanner.seconds(field)
            field += MemoryLayout<timespec>.size
        }
        if common & attrgroup_t(ATTR_CMN_MODTIME) != 0 {
            entry.modified = DiskScanner.seconds(field)
            field += MemoryLayout<timespec>.size
        }
        if common & attrgroup_t(ATTR_CMN_ACCTIME) != 0 {
            entry.accessed = DiskScanner.seconds(field)
            field += MemoryLayout<timespec>.size
        }
        if common & attrgroup_t(ATTR_CMN_FILEID) != 0 {
            entry.fileID = field.loadUnaligned(as: UInt64.self)
            field += 8
        }
        if dir & attrgroup_t(ATTR_DIR_MOUNTSTATUS) != 0 {
            entry.mountStatus = field.loadUnaligned(as: UInt32.self)
            field += 4
        }
        if file & attrgroup_t(ATTR_FILE_LINKCOUNT) != 0 {
            entry.linkCount = field.loadUnaligned(as: UInt32.self)
            field += 4
        }
        if file & attrgroup_t(ATTR_FILE_ALLOCSIZE) != 0 {
            entry.allocatedSize = field.loadUnaligned(as: Int64.self)
        }
        return entry
    }

    // MARK: - Helpers

    private static func seconds(_ field: UnsafeRawPointer) -> Double {
        ScanTreeBuilder.seconds(field.loadUnaligned(as: timespec.self))
    }

    /// True if `path` is on a different device than its parent directory.
    private static func isMountPoint(_ path: String, rootDevice: dev_t) -> Bool {
        var st = stat()
        guard stat(path + "/..", &st) == 0 else { return false }
        return st.st_dev != rootDevice
    }

    private static func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

    private static func normalize(_ path: String) -> String {
        var path = path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        return path.isEmpty ? "/" : path
    }
}
