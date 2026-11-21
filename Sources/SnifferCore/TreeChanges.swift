import Darwin

/// A file's times, in seconds since 1970 (0 when unknown).
public struct FileTimes: Sendable, Equatable {
    public var created: Double
    public var modified: Double
    public var accessed: Double

    public init(created: Double = 0, modified: Double = 0, accessed: Double = 0) {
        self.created = created
        self.modified = modified
        self.accessed = accessed
    }
}

/// One step that brings the tree in line with the disk.
public enum TreeChange {
    /// The node's path no longer exists on disk.
    case remove(FileNode)
    /// A file (or symlink) to add under `parent`. `entry.size` is already 0 for a hard link counted elsewhere.
    case addFile(parent: FileNode, entry: ScannedEntry)
    /// A directory at `path` (a child of `parent`) to scan and attach; it covers everything below it.
    case addFolder(parent: FileNode, path: String)
    /// The same file (device and file id) with a changed allocated size or modification time.
    case resize(FileNode, size: Int64, times: FileTimes)
    /// The same item (device and file id) now has a name differing only in case, as after a case-only rename
    /// on a case-insensitive volume, where the old spelling still resolves.
    case rename(FileNode, name: String)
}

/// Reconciles a scanned tree with changed paths by probing the disk with `lstat`. Main-actor-owned like the
/// nodes it plans for; nothing is changed until the caller applies the returned operations.
public final class TreeChanges {
    public let root: FileNode
    /// Paths (and everything below them) that are never added: the scanner's excluded set.
    public let ignoredPaths: Set<String>
    /// Hard links already counted. Planning an added multiply-linked file records it here; the caller adds
    /// what a sub-scan saw.
    public var knownHardLinks: Set<HardLinkKey>
    /// Devices additions may be on (the scanner's allowed devices); empty allows any. Keeps mounted volumes out,
    /// as the scan does.
    public let allowedDevices: Set<Int32>

    /// Child-name lookup for large directories, valid only during one `plan` call.
    private var index: [ObjectIdentifier: [String: FileNode]] = [:]
    private var planning = false
    private static let indexThreshold = 32

    public init(root: FileNode, ignoredPaths: Set<String> = [], knownHardLinks: Set<HardLinkKey> = [],
                allowedDevices: Set<Int32> = []) {
        self.root = root
        self.ignoredPaths = ignoredPaths
        self.knownHardLinks = knownHardLinks
        self.allowedDevices = allowedDevices
    }

    /// The node at an absolute path, walking from the root by path components; nil if not in the tree.
    public func find(path: String) -> FileNode? {
        guard let components = relativeComponents(of: path) else { return nil }
        var node = root
        for name in components {
            guard let child = child(of: node, named: name) else { return nil }
            node = child
        }
        return node
    }

    /// Operations for a batch of changed absolute paths. Paths outside the root, the root itself and ignored
    /// paths are skipped. Paths are handled shortest first, so an added or removed folder covers whatever
    /// else in the batch lies below it.
    public func plan(for paths: [String]) -> [TreeChange] {
        planning = true
        defer { planning = false; index = [:] }
        var seen = Set<String>()
        var candidates: [(path: String, components: [String])] = []
        for raw in paths {
            let path = Self.normalize(raw)
            guard seen.insert(path).inserted, !isIgnored(path),
                  let components = relativeComponents(of: path), !components.isEmpty else { continue }
            candidates.append((path, components))
        }
        candidates.sort { $0.components.count < $1.components.count }

        var covered = Set<String>()
        var changes: [TreeChange] = []
        for (path, components) in candidates {
            if isCovered(components, by: covered) { continue }

            // Deepest node in the tree along the path.
            var node = root
            var depth = 0
            while depth < components.count, let child = child(of: node, named: components[depth]) {
                node = child
                depth += 1
            }

            var st = stat()
            let exists = lstat(path, &st) == 0
            let isDirectoryOnDisk = exists && (st.st_mode & S_IFMT) == S_IFDIR

            if depth == components.count {
                if !exists {
                    changes.append(.remove(node))
                    covered.insert(path)
                } else if node.isDirectory != isDirectoryOnDisk || Self.identityChanged(node, st) {
                    // Replaced by a different kind of item, or by another item of the same kind (an atomic save,
                    // a folder renamed away and recreated): drop it and add what is there now.
                    changes.append(.remove(node))
                    covered.insert(path)
                    if let parent = node.parent, let change = addition(under: parent, path: path, stat: st) {
                        changes.append(change)
                    }
                } else if !node.isDirectory {
                    let allocated = Self.allocatedSize(st)
                    // A link that was counted as 0 (counted elsewhere) stays 0.
                    let size = st.st_nlink > 1 && node.size == 0 ? 0 : allocated
                    let times = Self.times(st)
                    if size != node.size || times.modified != node.modified {
                        changes.append(.resize(node, size: size, times: times))
                    }
                }
                continue
            }

            guard exists, node.isDirectory, !node.isUnreadable else { continue }
            if depth == components.count - 1 {
                if let change = addition(under: node, path: path, stat: st) {
                    changes.append(change)
                    switch change {
                    case .addFolder, .rename: covered.insert(path)
                    default: break
                    }
                }
            } else {
                // The parent is missing too: add the topmost missing folder, which covers the path.
                let topmost = Self.join(node.path, components[depth])
                var top = stat()
                guard lstat(topmost, &top) == 0, (top.st_mode & S_IFMT) == S_IFDIR, isAllowed(top) else { continue }
                if let same = sameItem(in: node, as: top, named: components[depth]) {
                    changes.append(.rename(same, name: components[depth]))
                } else {
                    changes.append(.addFolder(parent: node, path: topmost))
                }
                covered.insert(topmost)
            }
        }
        return changes
    }

    // MARK: - Helpers

    private func addition(under parent: FileNode, path: String, stat st: stat) -> TreeChange? {
        guard parent.isDirectory, !parent.isUnreadable, isAllowed(st) else { return nil }
        let name = String(path[path.index(after: path.lastIndex(of: "/")!)...])
        if let same = sameItem(in: parent, as: st, named: name) { return .rename(same, name: name) }
        if (st.st_mode & S_IFMT) == S_IFDIR { return .addFolder(parent: parent, path: path) }
        var size = Self.allocatedSize(st)
        if (st.st_mode & S_IFMT) == S_IFREG && st.st_nlink > 1 {
            let key = HardLinkKey(device: st.st_dev, inode: UInt64(st.st_ino))
            if !knownHardLinks.insert(key).inserted { size = 0 }
        }
        let times = Self.times(st)
        return .addFile(parent: parent, entry: ScannedEntry(
            name: name, size: size, directoryID: nil, created: times.created, modified: times.modified,
            accessed: times.accessed, device: st.st_dev, fileID: UInt64(st.st_ino)))
    }

    /// The node knows its identity and the path now names another item (other device or inode).
    private static func identityChanged(_ node: FileNode, _ st: stat) -> Bool {
        node.fileID != 0 && (node.fileID != UInt64(st.st_ino) || node.device != st.st_dev)
    }

    private func isAllowed(_ st: stat) -> Bool {
        allowedDevices.isEmpty || allowedDevices.contains(st.st_dev)
    }

    /// A child of `parent` that is the item `st` describes under a spelling differing only in case.
    /// Hard links share the identity too, but their names differ by more than case.
    private func sameItem(in parent: FileNode, as st: stat, named name: String) -> FileNode? {
        guard st.st_ino != 0 else { return nil }
        let isDirectory = (st.st_mode & S_IFMT) == S_IFDIR
        return parent.children.first {
            $0.fileID == UInt64(st.st_ino) && $0.device == st.st_dev && $0.isDirectory == isDirectory
                && $0.name != name && $0.name.lowercased() == name.lowercased()
        }
    }

    private func child(of node: FileNode, named name: String) -> FileNode? {
        guard planning, node.children.count > Self.indexThreshold else {
            return node.children.first { $0.name == name }
        }
        let key = ObjectIdentifier(node)
        if let names = index[key] { return names[name] }
        var names: [String: FileNode] = [:]
        names.reserveCapacity(node.children.count)
        for child in node.children { names[child.name] = child }
        index[key] = names
        return names[name]
    }

    /// Components below the root; empty for the root itself, nil for a path outside it.
    private func relativeComponents(of path: String) -> [String]? {
        let path = Self.normalize(path)
        let rootPath = root.name
        if path == rootPath { return [] }
        let prefix = rootPath == "/" ? "/" : rootPath + "/"
        guard path.hasPrefix(prefix) else { return nil }
        return path.dropFirst(prefix.count).split(separator: "/").map(String.init)
    }

    private func isIgnored(_ path: String) -> Bool {
        ignoredPaths.contains { Self.isPath(path, within: $0) }
    }

    private func isCovered(_ components: [String], by covered: Set<String>) -> Bool {
        guard !covered.isEmpty else { return false }
        var path = root.name
        for name in components.dropLast() {
            path = Self.join(path, name)
            if covered.contains(path) { return true }
        }
        return false
    }

    /// `path` is `prefix` or lies below it.
    public static func isPath(_ path: String, within prefix: String) -> Bool {
        if prefix == "/" { return path.hasPrefix("/") }
        return path == prefix || path.hasPrefix(prefix + "/")
    }

    static func normalize(_ path: String) -> String {
        var path = path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        return path
    }

    private static func join(_ parent: String, _ name: String) -> String {
        parent == "/" ? "/" + name : parent + "/" + name
    }

    private static func allocatedSize(_ st: stat) -> Int64 { Int64(st.st_blocks) * 512 }

    private static func times(_ st: stat) -> FileTimes {
        FileTimes(created: ScanTreeBuilder.seconds(st.st_birthtimespec),
                  modified: ScanTreeBuilder.seconds(st.st_mtimespec),
                  accessed: ScanTreeBuilder.seconds(st.st_atimespec))
    }
}
