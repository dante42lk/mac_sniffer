public struct ScannedEntry: Sendable, Equatable {
    public var name: String
    /// 0 for directories.
    public var size: Int64
    /// Non-nil iff directory; the id its own listing will carry.
    public var directoryID: Int?
    /// Seconds since 1970; 0 when unavailable.
    public var created: Double
    public var modified: Double
    public var accessed: Double
    /// Device and inode; 0 when unknown.
    public var device: Int32
    public var fileID: UInt64

    public init(name: String, size: Int64, directoryID: Int?,
                created: Double = 0, modified: Double = 0, accessed: Double = 0,
                device: Int32 = 0, fileID: UInt64 = 0) {
        self.name = name
        self.size = size
        self.directoryID = directoryID
        self.created = created
        self.modified = modified
        self.accessed = accessed
        self.device = device
        self.fileID = fileID
    }
}

public struct DirectoryListing: Sendable, Equatable {
    /// The root directory is 0.
    public var id: Int
    public var path: String
    public var entries: [ScannedEntry]
    public var unreadable: Bool

    public init(id: Int, path: String, entries: [ScannedEntry], unreadable: Bool) {
        self.id = id
        self.path = path
        self.entries = entries
        self.unreadable = unreadable
    }
}

public struct ScanProgress: Sendable, Equatable {
    public var bytes: Int64 = 0
    public var files: Int = 0
    /// Directories listed so far.
    public var directories: Int = 0
    /// Directories known so far: the root plus every folder seen in a listing. Grows as the walk goes deeper.
    public var directoriesFound: Int = 1
    public var currentPath: String = ""
    public init() {}

    /// Rough completion from the folders listed out of those discovered so far, like the Windows estimate.
    /// Capped at 99: only the finished scan is 100.
    public var estimatedPercent: Int {
        guard directoriesFound > 0 else { return 0 }
        return min(99, directories * 100 / directoriesFound)
    }
}

/// Identity of a multiply-linked file: device and inode.
public struct HardLinkKey: Hashable, Sendable {
    public var device: Int32
    public var inode: UInt64

    public init(device: Int32, inode: UInt64) {
        self.device = device
        self.inode = inode
    }
}

public struct ScanOptions: Sendable {
    /// Absolute paths never descended into or listed.
    public var excludedPaths: Set<String> = []
    public var maxConcurrency: Int = 8
    /// Also exclude the home `.Trash` and the volume `.Trashes` folders.
    public var excludesTrash = true
    /// Home directory used for `.Trash`; nil means the current user's.
    public var homeDirectory: String?
    /// Hard links already counted elsewhere; they seed the seen-set so a sub-scan doesn't count them again.
    public var knownHardLinks: Set<HardLinkKey> = []
    public init() {}
}
