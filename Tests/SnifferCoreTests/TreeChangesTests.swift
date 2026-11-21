import Foundation
import Testing
@testable import SnifferCore

/// A throwaway directory tree, scanned into a `FileNode` tree.
private struct Fixture {
    let root: URL
    var path: String { root.path }

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("TreeChanges-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func path(_ relative: String) -> String { root.appendingPathComponent(relative).path }

    func file(_ relative: String, bytes: Int) throws {
        let url = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: bytes).write(to: url)
    }

    func allocated(_ relative: String) -> Int64 {
        var st = stat()
        guard lstat(path(relative), &st) == 0 else { return -1 }
        return Int64(st.st_blocks) * 512
    }

    /// Scans the fixture; the scanner's excluded set becomes the ignored paths, its hard links the known set.
    /// `allowedDevices` nil uses the scanner's.
    func scan(options: ScanOptions = ScanOptions(), allowedDevices: Set<Int32>? = nil) async -> TreeChanges {
        let scanner = DiskScanner(root: root, options: options)
        let builder = ScanTreeBuilder(rootPath: root.path)
        for await batch in scanner.listings() { builder.apply(batch) }
        return TreeChanges(root: builder.root, ignoredPaths: scanner.excludedPaths,
                           knownHardLinks: scanner.seenHardLinks(),
                           allowedDevices: allowedDevices ?? Set(scanner.allowedDevices))
    }

    /// Whether the fixture's volume ignores case (the default for APFS).
    var isCaseInsensitive: Bool {
        var st = stat()
        return lstat(root.path.uppercased(), &st) == 0 || lstat(root.path.lowercased(), &st) == 0
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

@Suite struct TreeChangesTests {
    @Test func findWalksComponents() async throws {
        let f = try Fixture()
        defer { f.remove() }
        try f.file("a/b/c.bin", bytes: 10)
        let changes = await f.scan()
        #expect(changes.find(path: f.path) === changes.root)
        #expect(changes.find(path: f.path("a/b/c.bin"))?.name == "c.bin")
        #expect(changes.find(path: f.path("a/b/"))?.name == "b")
        #expect(changes.find(path: f.path("a/x")) == nil)
        #expect(changes.find(path: "/elsewhere/a") == nil)
    }

    @Test func createdFileIsAdded() async throws {
        let f = try Fixture()
        defer { f.remove() }
        try f.file("sub/old.bin", bytes: 10)
        let changes = await f.scan()
        try f.file("sub/new.bin", bytes: 20_000)
        let plan = changes.plan(for: [f.path("sub/new.bin")])
        #expect(plan.count == 1)
        guard case .addFile(let parent, let entry) = plan.first else { Issue.record("expected addFile"); return }
        #expect(parent === changes.find(path: f.path("sub")))
        #expect(entry.name == "new.bin")
        #expect(entry.size == f.allocated("sub/new.bin"))
        #expect(entry.fileID != 0)
        #expect(entry.modified > 0)
    }

    @Test func deletedFileIsRemoved() async throws {
        let f = try Fixture()
        defer { f.remove() }
        try f.file("sub/old.bin", bytes: 10)
        let changes = await f.scan()
        let node = try #require(changes.find(path: f.path("sub/old.bin")))
        try FileManager.default.removeItem(atPath: f.path("sub/old.bin"))
        let plan = changes.plan(for: [f.path("sub/old.bin")])
        #expect(plan.count == 1)
        guard case .remove(let removed) = plan.first else { Issue.record("expected remove"); return }
        #expect(removed === node)
    }

    @Test func renameRemovesOldAndAddsNew() async throws {
        let f = try Fixture()
        defer { f.remove() }
        try f.file("old.bin", bytes: 10)
        let changes = await f.scan()
        try FileManager.default.moveItem(atPath: f.path("old.bin"), toPath: f.path("new.bin"))
        let plan = changes.plan(for: [f.path("old.bin"), f.path("new.bin")])
        #expect(plan.count == 2)
        #expect(plan.contains { if case .remove(let n) = $0 { n.name == "old.bin" } else { false } })
        #expect(plan.contains { if case .addFile(_, let e) = $0 { e.name == "new.bin" } else { false } })
    }

    @Test func nestedFolderTreeIsOneAddFolder() async throws {
        let f = try Fixture()
        defer { f.remove() }
        try f.file("keep.bin", bytes: 10)
        let changes = await f.scan()
        try f.file("new/a/b/deep.bin", bytes: 10)
        try f.file("new/a/top.bin", bytes: 10)
        // Deepest first on purpose: planning sorts them.
        let plan = changes.plan(for: [f.path("new/a/b/deep.bin"), f.path("new/a/b"), f.path("new/a/top.bin"),
                                      f.path("new/a"), f.path("new")])
        #expect(plan.count == 1)
        guard case .addFolder(let parent, let path) = plan.first else { Issue.record("expected addFolder"); return }
        #expect(parent === changes.root)
        #expect(path == f.path("new"))
    }

    @Test func missingParentAddsTopmostFolder() async throws {
        let f = try Fixture()
        defer { f.remove() }
        try f.file("keep.bin", bytes: 10)
        let changes = await f.scan()
        try f.file("new/a/deep.bin", bytes: 10)
        // Only the file's own event arrives.
        let plan = changes.plan(for: [f.path("new/a/deep.bin")])
        #expect(plan.count == 1)
        guard case .addFolder(let parent, let path) = plan.first else { Issue.record("expected addFolder"); return }
        #expect(parent === changes.root)
        #expect(path == f.path("new"))
    }

    @Test func grownFileIsResized() async throws {
        let f = try Fixture()
        defer { f.remove() }
        try f.file("grow.bin", bytes: 10)
        let changes = await f.scan()
        let node = try #require(changes.find(path: f.path("grow.bin")))
        try f.file("grow.bin", bytes: 200_000)
        let plan = changes.plan(for: [f.path("grow.bin")])
        #expect(plan.count == 1)
        guard case .resize(let resized, let size, let times) = plan.first else { Issue.record("expected resize"); return }
        #expect(resized === node)
        #expect(size == f.allocated("grow.bin"))
        #expect(times.modified > 0)
        // Unchanged size and time: nothing to do.
        node.setSize(size)
        node.modified = times.modified
        #expect(changes.plan(for: [f.path("grow.bin")]).isEmpty)
    }

    @Test func sameSizeRewriteRefreshesTimes() async throws {
        let f = try Fixture()
        defer { f.remove() }
        try f.file("same.bin", bytes: 1_000)
        let changes = await f.scan()
        let node = try #require(changes.find(path: f.path("same.bin")))
        let url = f.root.appendingPathComponent("same.bin")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)],
                                              ofItemAtPath: url.path)
        let plan = changes.plan(for: [url.path])
        guard case .resize(let resized, let size, let times) = plan.first, plan.count == 1 else {
            Issue.record("expected one resize, got \(plan)"); return
        }
        #expect(resized === node)
        #expect(size == node.size)
        #expect(times.modified == 1_000_000)
    }

    @Test func fileReplacedByRenameIsRemovedAndReadded() async throws {
        let f = try Fixture()
        defer { f.remove() }
        try f.file("doc.txt", bytes: 1_000)
        let changes = await f.scan()
        let node = try #require(changes.find(path: f.path("doc.txt")))
        // Atomic save: write a temp file, rename it over the original (same size, new inode).
        try f.file("doc.txt.tmp", bytes: 1_000)
        #expect(rename(f.path("doc.txt.tmp"), f.path("doc.txt")) == 0)
        var st = stat()
        #expect(lstat(f.path("doc.txt"), &st) == 0)

        let plan = changes.plan(for: [f.path("doc.txt.tmp"), f.path("doc.txt")])
        #expect(plan.count == 2)
        guard case .remove(let removed) = plan.first else { Issue.record("expected remove, got \(plan)"); return }
        #expect(removed === node)
        guard case .addFile(let parent, let entry) = plan.last else { Issue.record("expected addFile"); return }
        #expect(parent === changes.root)
        #expect(entry.name == "doc.txt")
        #expect(entry.fileID == UInt64(st.st_ino))
        #expect(entry.device == st.st_dev)
    }

    @Test func folderRecreatedUnderSameNameIsRemovedAndRescanned() async throws {
        let f = try Fixture()
        defer { f.remove() }
        try f.file("dir/a.bin", bytes: 10_000)
        let changes = await f.scan()
        let node = try #require(changes.find(path: f.path("dir")))
        try FileManager.default.moveItem(atPath: f.path("dir"), toPath: f.path("dir.bak"))
        try FileManager.default.createDirectory(atPath: f.path("dir"), withIntermediateDirectories: false)

        let plan = changes.plan(for: [f.path("dir"), f.path("dir.bak")])
        var removed: [FileNode] = [], folders: [String] = []
        for change in plan {
            switch change {
            case .remove(let n): removed.append(n)
            case .addFolder(_, let path): folders.append(path)
            default: Issue.record("unexpected \(change)")
            }
        }
        #expect(removed.count == 1 && removed.first === node)
        #expect(Set(folders) == [f.path("dir"), f.path("dir.bak")])
    }

    @Test func unchangedAndUnrelatedPathsPlanNothing() async throws {
        let f = try Fixture()
        defer { f.remove() }
        try f.file("sub/a.bin", bytes: 10)
        let changes = await f.scan()
        #expect(changes.plan(for: [f.path, f.path("sub"), f.path("sub/a.bin"), f.path("gone.bin"),
                                   "/definitely/not/here"]).isEmpty)
    }

    @Test func excludedAndTrashPathsAreIgnored() async throws {
        let f = try Fixture()
        defer { f.remove() }
        try f.file("skip/x.bin", bytes: 10)
        try f.file("home/.Trash/old.bin", bytes: 10)
        try f.file("keep.bin", bytes: 10)
        var options = ScanOptions()
        options.excludedPaths = [f.path("skip")]
        options.homeDirectory = f.path("home")
        let changes = await f.scan(options: options)
        #expect(changes.find(path: f.path("skip")) == nil)
        try f.file("skip/new.bin", bytes: 10)
        try f.file("home/.Trash/new/y.bin", bytes: 10)
        #expect(changes.plan(for: [f.path("skip/new.bin"), f.path("skip"), f.path("home/.Trash/new/y.bin"),
                                   f.path("home/.Trash/new")]).isEmpty)
        #expect(FolderWatcher.relevantPaths([f.path("skip/new.bin"), f.path("home/.Trash/new"), f.path("keep.bin")],
                                            root: f.path, resolvedRoot: f.path,
                                            ignoredPaths: changes.ignoredPaths) == [f.path("keep.bin")])
    }

    @Test func unreadableParentIsIgnored() async throws {
        let f = try Fixture()
        defer { f.remove() }
        try f.file("keep.bin", bytes: 10)
        let changes = await f.scan()
        try f.file("locked/x.bin", bytes: 10)
        let locked = FileNode(name: "locked", isDirectory: true)
        locked.isUnreadable = true
        changes.root.addChild(locked)
        #expect(changes.plan(for: [f.path("locked/x.bin")]).isEmpty)
    }

    @Test func knownHardLinkIsAddedWithZeroSize() async throws {
        let f = try Fixture()
        defer { f.remove() }
        try f.file("a.bin", bytes: 50_000)
        try FileManager.default.linkItem(atPath: f.path("a.bin"), toPath: f.path("b.bin"))
        let changes = await f.scan()
        let before = changes.root.size
        #expect(before == f.allocated("a.bin"))
        try FileManager.default.linkItem(atPath: f.path("a.bin"), toPath: f.path("c.bin"))
        let plan = changes.plan(for: [f.path("c.bin")])
        guard case .addFile(_, let entry) = plan.first else { Issue.record("expected addFile"); return }
        #expect(entry.size == 0)
    }

    @Test func newHardLinksCountOnceWithinABatch() async throws {
        let f = try Fixture()
        defer { f.remove() }
        try f.file("keep.bin", bytes: 10)
        let changes = await f.scan()
        try f.file("x.bin", bytes: 50_000)
        try FileManager.default.linkItem(atPath: f.path("x.bin"), toPath: f.path("y.bin"))
        let sizes = changes.plan(for: [f.path("x.bin"), f.path("y.bin")]).compactMap { change -> Int64? in
            if case .addFile(_, let entry) = change { entry.size } else { nil }
        }
        #expect(sizes.sorted() == [0, f.allocated("x.bin")])
    }

    @Test func otherDevicesAreNotAdded() async throws {
        let f = try Fixture()
        defer { f.remove() }
        try f.file("keep.bin", bytes: 10)
        var st = stat()
        #expect(lstat(f.path, &st) == 0)
        // As if everything new were on a mounted volume.
        let changes = await f.scan(allowedDevices: [st.st_dev &+ 1])
        let real = await f.scan()
        try f.file("new.bin", bytes: 10)
        try f.file("mounted/a/x.bin", bytes: 10)
        #expect(changes.plan(for: [f.path("new.bin"), f.path("mounted"), f.path("mounted/a/x.bin")]).isEmpty)
        // The real device is allowed.
        #expect(real.allowedDevices.contains(st.st_dev))
        #expect(real.plan(for: [f.path("new.bin"), f.path("mounted/a/x.bin")]).count == 2)
    }

    @Test func caseOnlyRenameRenamesInPlace() async throws {
        let f = try Fixture()
        defer { f.remove() }
        guard f.isCaseInsensitive else { return }
        try f.file("Photos/x.bin", bytes: 10)
        try f.file("Note.txt", bytes: 10)
        let changes = await f.scan()
        let photos = try #require(changes.find(path: f.path("Photos")))
        let note = try #require(changes.find(path: f.path("Note.txt")))
        #expect(rename(f.path("Photos"), f.path("photos")) == 0)
        #expect(rename(f.path("Note.txt"), f.path("note.txt")) == 0)
        let plan = changes.plan(for: [f.path("photos/x.bin"), f.path("Photos"), f.path("photos"),
                                      f.path("Note.txt"), f.path("note.txt")])
        #expect(plan.count == 2)
        #expect(plan.contains { if case .rename(let n, let name) = $0 { n === photos && name == "photos" } else { false } })
        #expect(plan.contains { if case .rename(let n, let name) = $0 { n === note && name == "note.txt" } else { false } })
        // Only the file's event: the missing folder spelling is found as the same item too.
        #expect(rename(f.path("photos"), f.path("PHOTOS")) == 0)
        let nested = changes.plan(for: [f.path("PHOTOS/x.bin")])
        #expect(nested.count == 1)
        guard case .rename(let n, let name) = nested.first else { Issue.record("expected rename"); return }
        #expect(n === photos && name == "PHOTOS")
    }

    @Test func hardLinkInSameFolderIsNotARename() async throws {
        let f = try Fixture()
        defer { f.remove() }
        try f.file("a.bin", bytes: 10)
        let changes = await f.scan()
        try FileManager.default.linkItem(atPath: f.path("a.bin"), toPath: f.path("b.bin"))
        let plan = changes.plan(for: [f.path("b.bin")])
        #expect(plan.count == 1)
        guard case .addFile(_, let entry) = plan.first else { Issue.record("expected addFile"); return }
        #expect(entry.name == "b.bin")
    }

    @Test func relevantPathsMapsResolvedRootAndDeduplicates() {
        let paths = FolderWatcher.relevantPaths(
            ["/private/var/r/a", "/private/var/r/a", "/private/var/r/b/", "/private/var/r", "/var/r/c", "/other/x"],
            root: "/var/r", resolvedRoot: "/private/var/r", ignoredPaths: ["/var/r/c"])
        #expect(paths == ["/var/r/a", "/var/r/b"])
    }

    @Test func watcherReportsCreatedFile() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let watcher = try #require(FolderWatcher(rootPath: f.path))
        defer { watcher.stop() }
        try await Task.sleep(for: .milliseconds(200))
        try f.file("hello.bin", bytes: 10)
        let found = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await event in watcher.events {
                    if case .changed(let paths) = event, paths.contains(f.path("hello.bin")) { return true }
                }
                return false
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(10))
                watcher.stop()
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            watcher.stop()
            return first
        }
        #expect(found)
    }
}
