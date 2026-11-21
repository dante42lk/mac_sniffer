import Foundation
import Testing
import SnifferCore

/// A throwaway directory tree under the temporary directory.
private struct TempTree {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func path(_ relative: String) -> String { root.appendingPathComponent(relative).path }

    func dir(_ relative: String) throws {
        try FileManager.default.createDirectory(atPath: path(relative), withIntermediateDirectories: true)
    }

    func file(_ relative: String, bytes: Int) throws {
        let url = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data(count: bytes).write(to: url)
    }

    func allocated(_ relative: String) -> Int64 {
        var st = stat()
        guard lstat(path(relative), &st) == 0 else { return -1 }
        return Int64(st.st_blocks) * 512
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

private struct ScanResult {
    let builder: ScanTreeBuilder
    let batches: [[DirectoryListing]]
    var root: FileNode { builder.root }
}

private func scan(_ url: URL, options: ScanOptions = ScanOptions()) async -> ScanResult {
    let scanner = DiskScanner(root: url, options: options)
    var batches: [[DirectoryListing]] = []
    for await batch in scanner.listings() { batches.append(batch) }
    let builder = ScanTreeBuilder(rootPath: url.path)
    for batch in batches { builder.apply(batch) }
    return ScanResult(builder: builder, batches: batches)
}

private func node(_ from: FileNode, _ relative: String) -> FileNode? {
    var current: FileNode? = from
    for component in relative.split(separator: "/") {
        current = current?.children.first { $0.name == component }
    }
    return current
}

@Suite struct DiskScannerTests {
    private func makeNestedTree() throws -> TempTree {
        let t = try TempTree()
        try t.file("a.bin", bytes: 10_000)
        try t.file("sub/b.bin", bytes: 50_000)
        try t.file("sub/deep/c.bin", bytes: 1)
        try t.dir("empty")
        return t
    }

    @Test func scansNestedTree() async throws {
        let t = try makeNestedTree()
        defer { t.remove() }
        let r = await scan(t.root)
        let expected = t.allocated("a.bin") + t.allocated("sub/b.bin") + t.allocated("sub/deep/c.bin")
        #expect(r.root.fileCount == 3)
        #expect(r.root.size == expected)
        let empty = try #require(node(r.root, "empty"))
        #expect(empty.isDirectory)
        #expect(empty.size == 0)
        #expect(node(r.root, "sub")?.size == t.allocated("sub/b.bin") + t.allocated("sub/deep/c.bin"))
        let c = try #require(node(r.root, "sub/deep/c.bin"))
        #expect(c.path == t.path("sub/deep/c.bin"))
        #expect(node(r.root, "sub/deep")?.path == t.path("sub/deep"))
        #expect(r.builder.progress.directories == 4)
    }

    @Test func parentListingPrecedesChildren() async throws {
        let t = try makeNestedTree()
        defer { t.remove() }
        let r = await scan(t.root)
        #expect(r.batches.first?.first?.id == 0)
        var announced: Set<Int> = []
        var seen = 0
        for batch in r.batches {
            for listing in batch {
                if listing.id != 0 { #expect(announced.contains(listing.id)) }
                for entry in listing.entries {
                    if let id = entry.directoryID { announced.insert(id) }
                }
                seen += 1
            }
        }
        #expect(seen == 4)
    }

    @Test func doesNotFollowSymlinks() async throws {
        let t = try TempTree()
        defer { t.remove() }
        try t.file("real/big.bin", bytes: 100_000)
        try FileManager.default.createSymbolicLink(atPath: t.path("link"), withDestinationPath: t.path("real"))
        let r = await scan(t.root)
        let link = try #require(node(r.root, "link"))
        #expect(!link.isDirectory)
        #expect(r.root.fileCount == 2)
        #expect(r.root.size < 2 * t.allocated("real/big.bin"))
    }

    @Test func symlinkCycleTerminates() async throws {
        let t = try TempTree()
        defer { t.remove() }
        try t.dir("a")
        try FileManager.default.createSymbolicLink(atPath: t.path("a/loop"), withDestinationPath: t.path("a"))
        let r = await scan(t.root)
        let loop = try #require(node(r.root, "a/loop"))
        #expect(!loop.isDirectory)
        #expect(loop.children.isEmpty)
    }

    @Test func countsHardLinksOnce() async throws {
        let t = try TempTree()
        defer { t.remove() }
        try t.file("one.bin", bytes: 40_000)
        try FileManager.default.linkItem(atPath: t.path("one.bin"), toPath: t.path("two.bin"))
        let r = await scan(t.root)
        #expect(r.root.size == t.allocated("one.bin"))
        #expect(r.root.fileCount == 2)
    }

    @Test(.enabled(if: getuid() != 0, "root can read chmod 000 directories"))
    func unreadableDirectoryIsMarked() async throws {
        let t = try TempTree()
        try t.file("locked/inside.bin", bytes: 5_000)
        try t.file("sibling.bin", bytes: 20_000)
        chmod(t.path("locked"), 0o000)
        defer {
            chmod(t.path("locked"), 0o755)
            t.remove()
        }
        let r = await scan(t.root)
        let locked = try #require(node(r.root, "locked"))
        #expect(locked.isUnreadable)
        #expect(locked.size == 0)
        #expect(r.root.size == t.allocated("sibling.bin"))
        #expect(r.root.fileCount == 1)
    }

    @Test func vanishedDirectoryIsSkipped() async throws {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let r = await scan(missing)
        #expect(r.root.children.isEmpty)
        #expect(!r.root.isUnreadable)
    }

    @Test func excludedPathsAreOmitted() async throws {
        let t = try makeNestedTree()
        defer { t.remove() }
        var options = ScanOptions()
        options.excludedPaths = [t.path("sub")]
        let r = await scan(t.root, options: options)
        #expect(node(r.root, "sub") == nil)
        #expect(node(r.root, "a.bin") != nil)
        #expect(r.root.size == t.allocated("a.bin"))
    }

    @Test func cancelBeforeListingsFinishesStream() async throws {
        let t = try makeNestedTree()
        defer { t.remove() }
        let scanner = DiskScanner(root: t.root)
        scanner.cancel()
        let finished = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await _ in scanner.listings() {}
                return true
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(2))
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        #expect(finished, "stream did not finish within 2 s after cancel()")
    }

    @Test func cancelFinishesStream() async throws {
        let t = try TempTree()
        defer { t.remove() }
        for d in 0..<200 {
            for f in 0..<20 { try t.file("d\(d)/f\(f).bin", bytes: 1) }
        }
        let scanner = DiskScanner(root: t.root)
        let clock = ContinuousClock()
        var cancelledAt: ContinuousClock.Instant?
        for await _ in scanner.listings() {
            if cancelledAt == nil {
                scanner.cancel()
                cancelledAt = clock.now
            }
        }
        let start = try #require(cancelledAt)
        #expect(clock.now - start < .seconds(2))
    }

    @Test func timesAndIdentityMatchLstat() async throws {
        let t = try TempTree()
        defer { t.remove() }
        try t.file("sub/f.bin", bytes: 1_000)
        var times = [timeval(tv_sec: 1_500_000_000, tv_usec: 0), timeval(tv_sec: 1_600_000_000, tv_usec: 0)]
        #expect(utimes(t.path("sub/f.bin"), &times) == 0)
        let r = await scan(t.root)
        let f = try #require(node(r.root, "sub/f.bin"))
        #expect(f.modified == 1_600_000_000)
        #expect(f.created > 0)
        #expect(f.accessed > 0)
        for relative in ["sub/f.bin", "sub", ""] {
            var st = stat()
            #expect(lstat(t.path(relative), &st) == 0)
            let n = try #require(node(r.root, relative))
            #expect(n.device == st.st_dev)
            #expect(n.fileID == UInt64(st.st_ino))
            #expect(n.modified > 0)
        }
        #expect(r.root.created > 0)
    }

    @Test func unreadableCountAggregatesAndDecreases() async throws {
        let t = try TempTree()
        try t.file("a/locked/inside.bin", bytes: 5_000)
        try t.file("b/ok.bin", bytes: 5_000)
        chmod(t.path("a/locked"), 0o000)
        defer {
            chmod(t.path("a/locked"), 0o755)
            t.remove()
        }
        let r = await scan(t.root)
        let a = try #require(node(r.root, "a"))
        let locked = try #require(node(r.root, "a/locked"))
        #expect(locked.unreadableCount == 1)
        #expect(a.unreadableCount == 1)
        #expect(r.root.unreadableCount == 1)
        #expect(node(r.root, "b")?.unreadableCount == 0)
        locked.removeFromParent()
        #expect(a.unreadableCount == 0)
        #expect(r.root.unreadableCount == 0)
    }

    @Test func homeTrashIsExcludedOnlyWhenEnabled() async throws {
        let t = try TempTree()
        defer { t.remove() }
        try t.file(".Trash/junk.bin", bytes: 8_000)
        try t.file("keep.bin", bytes: 8_000)
        var options = ScanOptions()
        options.homeDirectory = t.root.path
        let on = await scan(t.root, options: options)
        #expect(node(on.root, ".Trash") == nil)
        #expect(on.root.size == t.allocated("keep.bin"))
        options.excludesTrash = false
        let off = await scan(t.root, options: options)
        #expect(node(off.root, ".Trash/junk.bin") != nil)
        #expect(off.root.size == t.allocated("keep.bin") + t.allocated(".Trash/junk.bin"))
    }

    @Test func knownHardLinkIsNotCountedAgain() async throws {
        let t = try TempTree()
        defer { t.remove() }
        try t.file("orig.bin", bytes: 20_000)
        #expect(link(t.path("orig.bin"), t.path("link.bin")) == 0)
        let first = DiskScanner(root: t.root)
        for await _ in first.listings() {}
        let seen = first.seenHardLinks()
        #expect(seen.count == 1)
        var st = stat()
        lstat(t.path("orig.bin"), &st)
        #expect(seen.contains(HardLinkKey(device: st.st_dev, inode: UInt64(st.st_ino))))

        var options = ScanOptions()
        options.knownHardLinks = seen
        let r = await scan(t.root, options: options)
        #expect(r.root.size == 0)
        #expect(r.root.fileCount == 2)
    }

    @Test func subtreeBuilderCreatesDetachedNamedRoot() async throws {
        let t = try TempTree()
        defer { t.remove() }
        try t.file("sub/f.bin", bytes: 3_000)
        let scanner = DiskScanner(root: URL(fileURLWithPath: t.path("sub")))
        let builder = ScanTreeBuilder(subtreeRootPath: t.path("sub"))
        for await batch in scanner.listings() { builder.apply(batch) }
        #expect(builder.root.name == "sub")
        #expect(builder.root.parent == nil)
        #expect(builder.root.fileID != 0)
        let host = FileNode(name: t.root.path, isDirectory: true)
        host.addChild(builder.root)
        #expect(host.size == t.allocated("sub/f.bin"))
        #expect(builder.root.path == t.path("sub"))
    }
}
