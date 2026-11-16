import Foundation

/// A node in the scanned file tree. Main-actor-owned by convention; deliberately not Sendable.
public final class FileNode {
    /// Root: the full absolute path. Others: the last path component.
    public let name: String
    public let isDirectory: Bool
    public private(set) weak var parent: FileNode?
    /// Insertion order, unsorted.
    public private(set) var children: [FileNode] = []
    /// Allocated bytes including descendants.
    public private(set) var size: Int64
    /// Non-directory descendants (a file counts itself as 1).
    public private(set) var fileCount: Int
    public internal(set) var isUnreadable: Bool = false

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
        propagate(sizeDelta: child.size, countDelta: child.fileCount)
    }

    /// Same result as calling `addChild` for each, but walks the ancestors once for the whole batch.
    public func addChildren(_ newChildren: [FileNode]) {
        guard !newChildren.isEmpty else { return }
        var sizeDelta: Int64 = 0
        var countDelta = 0
        for child in newChildren {
            child.parent = self
            sizeDelta += child.size
            countDelta += child.fileCount
        }
        children.append(contentsOf: newChildren)
        propagate(sizeDelta: sizeDelta, countDelta: countDelta)
    }

    public func removeFromParent() {
        guard let parent else { return }
        parent.children.removeAll { $0 === self }
        self.parent = nil
        parent.propagate(sizeDelta: -size, countDelta: -fileCount)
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

    private func propagate(sizeDelta: Int64, countDelta: Int) {
        var node: FileNode? = self
        while let n = node {
            n.size += sizeDelta
            n.fileCount += countDelta
            node = n.parent
        }
    }
}
