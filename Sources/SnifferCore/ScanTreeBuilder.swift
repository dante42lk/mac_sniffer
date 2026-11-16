public final class ScanTreeBuilder {
    public let root: FileNode
    public private(set) var progress = ScanProgress()
    /// Directories awaiting their listing, keyed by directory id.
    private var pending: [Int: FileNode]

    public init(rootPath: String) {
        root = FileNode(name: rootPath, isDirectory: true)
        pending = [0: root]
    }

    public func apply(_ listing: DirectoryListing) {
        guard let node = pending.removeValue(forKey: listing.id) else { return }
        node.isUnreadable = listing.unreadable
        progress.directories += 1
        progress.currentPath = listing.path
        for entry in listing.entries {
            if let id = entry.directoryID {
                let dir = FileNode(name: entry.name, isDirectory: true)
                node.addChild(dir)
                pending[id] = dir
            } else {
                node.addChild(FileNode(name: entry.name, isDirectory: false, size: entry.size))
                progress.bytes += entry.size
                progress.files += 1
            }
        }
    }

    public func apply(_ batch: [DirectoryListing]) {
        for listing in batch { apply(listing) }
    }
}
