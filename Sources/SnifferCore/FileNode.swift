import Foundation

/// A node in the scanned file tree. Main-actor-owned by convention; deliberately not Sendable.
public final class FileNode {
    /// Root: the full absolute path. Others: the last path component.
    public private(set) var name: String
    public let isDirectory: Bool
    public private(set) weak var parent: FileNode?
    /// Insertion order, unsorted.
    public private(set) var children: [FileNode] = []
    /// Allocated bytes including descendants.
    public private(set) var size: Int64
    /// Non-directory descendants (a file counts itself as 1).
    public private(set) var fileCount: Int
    public internal(set) var isUnreadable: Bool = false {
        didSet {
            guard isDirectory, isUnreadable != oldValue else { return }
            propagate(sizeDelta: 0, countDelta: 0, unreadableDelta: isUnreadable ? 1 : -1)
        }
    }
    /// Unreadable directories in this subtree, counting itself.
    public private(set) var unreadableCount = 0
    /// Seconds since 1970; 0 when unknown.
    public var created: Double = 0
    public var modified: Double = 0
    public var accessed: Double = 0
    /// Device and inode; 0 when unknown.
    public var device: Int32 = 0
    public var fileID: UInt64 = 0

    public init(name: String, isDirectory: Bool, size: Int64 = 0) {
        self.name = name
        self.isDirectory = isDirectory
        self.size = size
        self.fileCount = isDirectory ? 0 : 1
    }

    public var path: String {
        var components: [String] = []
        var node: FileNode? = self
        while let n = node {
            components.append(n.name)
            node = n.parent
        }
        var result = ""
        for component in components.reversed() {
            if result.isEmpty || result == "/" {
                result += component
            } else {
                result += "/" + component
            }
        }
        return result
    }

    public var url: URL { URL(fileURLWithPath: path, isDirectory: isDirectory) }

    public func addChild(_ child: FileNode) {
        child.parent = self
        children.append(child)
        propagate(sizeDelta: child.size, countDelta: child.fileCount, unreadableDelta: child.unreadableCount)
    }

    /// Same result as calling `addChild` for each, but walks the ancestors once for the whole batch.
    public func addChildren(_ newChildren: [FileNode]) {
        guard !newChildren.isEmpty else { return }
        var sizeDelta: Int64 = 0
        var countDelta = 0
        var unreadableDelta = 0
        for child in newChildren {
            child.parent = self
            sizeDelta += child.size
            countDelta += child.fileCount
            unreadableDelta += child.unreadableCount
        }
        children.append(contentsOf: newChildren)
        propagate(sizeDelta: sizeDelta, countDelta: countDelta, unreadableDelta: unreadableDelta)
    }

    public func removeFromParent() {
        guard let parent else { return }
        parent.children.removeAll { $0 === self }
        self.parent = nil
        parent.propagate(sizeDelta: -size, countDelta: -fileCount, unreadableDelta: -unreadableCount)
    }

    /// Same result as calling `removeFromParent` on each node, but filters each parent's children once, so
    /// removing many files from a wide folder costs one pass instead of one per file.
    public static func removeFromParents(_ nodes: [FileNode]) {
        var removed: [ObjectIdentifier: (parent: FileNode, ids: Set<ObjectIdentifier>)] = [:]
        for node in nodes {
            guard let parent = node.parent else { continue }
            removed[ObjectIdentifier(parent), default: (parent, [])].ids.insert(ObjectIdentifier(node))
        }
        for (parent, ids) in removed.values {
            var sizeDelta: Int64 = 0, countDelta = 0, unreadableDelta = 0
            parent.children.removeAll { child in
                guard ids.contains(ObjectIdentifier(child)) else { return false }
                sizeDelta -= child.size
                countDelta -= child.fileCount
                unreadableDelta -= child.unreadableCount
                child.parent = nil
                return true
            }
            parent.propagate(sizeDelta: sizeDelta, countDelta: countDelta, unreadableDelta: unreadableDelta)
        }
    }

    /// Changes the name in place, e.g. after a case-only rename on disk. Sizes are unaffected.
    public func rename(to newName: String) {
        name = newName
    }

    /// Sets a file's allocated size and adds the difference to every ancestor. Ignored for directories,
    /// whose size is always the sum of their children.
    public func setSize(_ newSize: Int64) {
        guard !isDirectory, newSize != size else { return }
        propagate(sizeDelta: newSize - size, countDelta: 0, unreadableDelta: 0)
    }

    /// True for `self`.
    public func isDescendant(of other: FileNode) -> Bool {
        var node: FileNode? = self
        while let n = node {
            if n === other { return true }
            node = n.parent
        }
        return false
    }

    private func propagate(sizeDelta: Int64, countDelta: Int, unreadableDelta: Int) {
        var node: FileNode? = self
        while let n = node {
            n.size += sizeDelta
            n.fileCount += countDelta
            n.unreadableCount += unreadableDelta
            node = n.parent
        }
    }
}
