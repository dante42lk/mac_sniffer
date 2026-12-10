import Darwin

public final class ScanTreeBuilder {
    public let root: FileNode
    public private(set) var progress = ScanProgress()
    /// Directories whose listing came back unreadable.
    public private(set) var unreadableCount = 0
    /// Directories awaiting their listing, keyed by directory id.
    private var pending: [Int: FileNode]

    public init(rootPath: String) {
        root = FileNode(name: rootPath, isDirectory: true)
        ScanTreeBuilder.fillIdentity(of: root, path: rootPath)
        pending = [0: root]
    }

    /// Builds a detached subtree from a sub-scan of `subtreeRootPath`: the root node is named by the last
    /// path component, ready to be attached with `addChild`.
    public init(subtreeRootPath: String) {
        var name = subtreeRootPath
        while name.count > 1 && name.hasSuffix("/") { name.removeLast() }
        if name != "/", let slash = name.lastIndex(of: "/") { name = String(name[name.index(after: slash)...]) }
        root = FileNode(name: name, isDirectory: true)
        ScanTreeBuilder.fillIdentity(of: root, path: subtreeRootPath)
        pending = [0: root]
    }

    /// The root's own times and identity, from `lstat` (left at 0 if the path can't be read).
    private static func fillIdentity(of node: FileNode, path: String) {
        var st = stat()
        guard lstat(path, &st) == 0 else { return }
        node.created = seconds(st.st_birthtimespec)
        node.modified = seconds(st.st_mtimespec)
        node.accessed = seconds(st.st_atimespec)
        node.device = st.st_dev
        node.fileID = UInt64(st.st_ino)
    }

    static func seconds(_ t: timespec) -> Double { Double(t.tv_sec) + Double(t.tv_nsec) / 1e9 }

    public func apply(_ listing: DirectoryListing) {
        guard let node = pending.removeValue(forKey: listing.id) else { return }
        node.isUnreadable = listing.unreadable
        if listing.unreadable { unreadableCount += 1 }
        progress.directories += 1
        progress.currentPath = listing.path
        var children: [FileNode] = []
        children.reserveCapacity(listing.entries.count)
        for entry in listing.entries {
            if let id = entry.directoryID {
                let dir = FileNode(name: entry.name, isDirectory: true)
                ScanTreeBuilder.copyMetadata(entry, to: dir)
                children.append(dir)
                pending[id] = dir
                progress.directoriesFound += 1
            } else {
                let file = FileNode(name: entry.name, isDirectory: false, size: entry.size)
                ScanTreeBuilder.copyMetadata(entry, to: file)
                children.append(file)
                progress.bytes += entry.size
                progress.files += 1
            }
        }
        // One ancestor walk per listing instead of one per entry.
        node.addChildren(children)
    }

    private static func copyMetadata(_ entry: ScannedEntry, to node: FileNode) {
        node.created = entry.created
        node.modified = entry.modified
        node.accessed = entry.accessed
        node.device = entry.device
        node.fileID = entry.fileID
    }

    public func apply(_ batch: [DirectoryListing]) {
        for listing in batch { apply(listing) }
    }
}
