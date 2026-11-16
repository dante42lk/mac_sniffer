public final class ScanTreeBuilder {
    public let root: FileNode
    public private(set) var progress = ScanProgress()
    /// Directories whose listing came back unreadable.
    public private(set) var unreadableCount = 0
    /// Directories awaiting their listing, keyed by directory id.
    private var pending: [Int: FileNode]

    public init(rootPath: String) {
        root = FileNode(name: rootPath, isDirectory: true)
        pending = [0: root]
    }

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
                children.append(dir)
                pending[id] = dir
            } else {
                children.append(FileNode(name: entry.name, isDirectory: false, size: entry.size))
                progress.bytes += entry.size
                progress.files += 1
            }
        }
        // One ancestor walk per listing instead of one per entry.
        node.addChildren(children)
    }

    public func apply(_ batch: [DirectoryListing]) {
        for listing in batch { apply(listing) }
    }
}
