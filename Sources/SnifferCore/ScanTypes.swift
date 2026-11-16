public struct ScannedEntry: Sendable, Equatable {
    public var name: String
    /// 0 for directories.
    public var size: Int64
    /// Non-nil iff directory; the id its own listing will carry.
    public var directoryID: Int?

    public init(name: String, size: Int64, directoryID: Int?) {
        self.name = name
        self.size = size
        self.directoryID = directoryID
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
    public var directories: Int = 0
    public var currentPath: String = ""
    public init() {}
}

public struct ScanOptions: Sendable {
    /// Absolute paths never descended into or listed.
    public var excludedPaths: Set<String> = []
    public var maxConcurrency: Int = 8
    public init() {}
}
