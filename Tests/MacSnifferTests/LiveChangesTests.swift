import Foundation
import Testing
import SnifferCore
@testable import MacSniffer

/// root: a.bin, sub/b.bin, sub/deep/c.bin
private func makeTree() throws -> URL {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("LiveChanges-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: base.appendingPathComponent("sub/deep"), withIntermediateDirectories: true)
    try Data(count: 10_000).write(to: base.appendingPathComponent("a.bin"))
    try Data(count: 20_000).write(to: base.appendingPathComponent("sub/b.bin"))
    try Data(count: 30_000).write(to: base.appendingPathComponent("sub/deep/c.bin"))
    return base
}

private func allocated(_ url: URL) -> Int64 {
    var st = stat()
    guard lstat(url.path, &st) == 0 else { return -1 }
    return Int64(st.st_blocks) * 512
}

@MainActor
private func waitUntil(timeout: Double = 30, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

private func child(_ node: FileNode?, _ relative: String) -> FileNode? {
    var current = node
    for name in relative.split(separator: "/") { current = current?.children.first { $0.name == name } }
    return current
}

/// Removes for real, so the later change event finds nothing on disk.
private struct DeletingTrasher: Trasher {
    func trash(_ url: URL) throws -> URL? { try FileManager.default.removeItem(at: url); return nil }
}

@MainActor
@Suite struct LiveChangesTests {
    /// A finished scan of a fresh tree, with the real watcher off so only fed events apply.
    private func scanned() async throws -> (AppModel, URL) {
        let dir = try makeTree()
        let model = AppModel()
        model.watchesFileSystem = false
        model.liveRevisionInterval = .zero
        model.startScan(dir)
        #expect(await waitUntil { model.scanState == .finished })
        return (model, dir)
    }

    @Test func createdFileIsAddedAndAncestorsGrow() async throws {
        let (model, dir) = try await scanned()
        defer { try? FileManager.default.removeItem(at: dir) }
        let root = try #require(model.root)
        let sub = try #require(child(root, "sub"))
        let rootSize = root.size, subSize = sub.size, count = root.fileCount, revision = model.treeRevision
        let url = dir.appendingPathComponent("sub/new.bin")
        try Data(count: 40_000).write(to: url)

        await model.applyWatcherEvent(.changed([url.path]))

        let added = try #require(child(root, "sub/new.bin"))
        #expect(added.size == allocated(url))
        #expect(added.fileID != 0)
        #expect(sub.size == subSize + allocated(url))
        #expect(root.size == rootSize + allocated(url))
        #expect(root.fileCount == count + 1)
        #expect(model.treeRevision == revision + 1)
    }

    @Test func deletedFileIsRemoved() async throws {
        let (model, dir) = try await scanned()
        defer { try? FileManager.default.removeItem(at: dir) }
        let root = try #require(model.root)
        let b = try #require(child(root, "sub/b.bin"))
        let rootSize = root.size
        model.selection = b
        model.hovered = b
        model.contextMenuTarget = b
        try FileManager.default.removeItem(at: dir.appendingPathComponent("sub/b.bin"))

        await model.applyWatcherEvent(.changed([dir.appendingPathComponent("sub/b.bin").path]))

        #expect(child(root, "sub/b.bin") == nil)
        #expect(root.size == rootSize - b.size)
        #expect(model.selection == nil)
        #expect(model.hovered == nil)
        #expect(model.contextMenuTarget == nil)
    }

    @Test func renameMovesTheNode() async throws {
        let (model, dir) = try await scanned()
        defer { try? FileManager.default.removeItem(at: dir) }
        let root = try #require(model.root)
        let rootSize = root.size, count = root.fileCount
        let old = dir.appendingPathComponent("a.bin"), new = dir.appendingPathComponent("sub/renamed.bin")
        try FileManager.default.moveItem(at: old, to: new)

        await model.applyWatcherEvent(.changed([old.path, new.path]))

        #expect(child(root, "a.bin") == nil)
        #expect(child(root, "sub/renamed.bin") != nil)
        #expect(root.size == rootSize)
        #expect(root.fileCount == count)
    }

    @Test func nestedFolderIsScannedAndAttached() async throws {
        let (model, dir) = try await scanned()
        defer { try? FileManager.default.removeItem(at: dir) }
        let root = try #require(model.root)
        let count = root.fileCount, rootSize = root.size
        let deep = dir.appendingPathComponent("new/x/y")
        try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        try Data(count: 5_000).write(to: deep.appendingPathComponent("1.bin"))
        try Data(count: 6_000).write(to: dir.appendingPathComponent("new/x/2.bin"))
        let paths = ["new", "new/x", "new/x/y", "new/x/y/1.bin", "new/x/2.bin"]
            .map { dir.appendingPathComponent($0).path }

        await model.applyWatcherEvent(.changed(paths))

        let new = try #require(child(root, "new"))
        #expect(new.isDirectory)
        #expect(new.fileCount == 2)
        #expect(child(root, "new/x/y/1.bin") != nil)
        #expect(root.fileCount == count + 2)
        #expect(root.size == rootSize + new.size)
        #expect(root.children.filter { $0.name == "new" }.count == 1)
        // A repeat of the same events finds everything in place.
        await model.applyWatcherEvent(.changed(paths))
        #expect(root.fileCount == count + 2)
    }

    @Test func caseOnlyFolderRenameKeepsOneNode() async throws {
        let (model, dir) = try await scanned()
        defer { try? FileManager.default.removeItem(at: dir) }
        var st = stat()
        guard lstat(dir.path.uppercased(), &st) == 0 || lstat(dir.path.lowercased(), &st) == 0 else { return }
        let root = try #require(model.root)
        let sub = try #require(child(root, "sub"))
        let size = root.size, count = root.fileCount
        let old = dir.appendingPathComponent("sub"), new = dir.appendingPathComponent("Sub")
        #expect(rename(old.path, new.path) == 0)

        await model.applyWatcherEvent(.changed([old.path, new.path, new.appendingPathComponent("b.bin").path]))

        #expect(root.children.filter { $0.isDirectory }.map(\.name) == ["Sub"])
        #expect(child(root, "Sub") === sub)
        #expect(root.size == size)
        #expect(root.fileCount == count)
    }

    /// One bump for the immediate changes and one after the sub-scans, each only if that part changed something.
    @Test func revisionBumpsPerBatch() async throws {
        let (model, dir) = try await scanned()
        defer { try? FileManager.default.removeItem(at: dir) }
        var revision = model.treeRevision

        // Immediate changes only: one bump.
        try FileManager.default.removeItem(at: dir.appendingPathComponent("a.bin"))
        try Data(count: 100).write(to: dir.appendingPathComponent("y.bin"))
        await model.applyWatcherEvent(.changed([dir.appendingPathComponent("a.bin").path,
                                                dir.appendingPathComponent("y.bin").path]))
        #expect(model.treeRevision == revision + 1)
        revision = model.treeRevision

        // Folders only: one bump, after attaching.
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("new"), withIntermediateDirectories: true)
        try Data(count: 100).write(to: dir.appendingPathComponent("new/x.bin"))
        await model.applyWatcherEvent(.changed([dir.appendingPathComponent("new").path]))
        #expect(child(model.root, "new/x.bin") != nil)
        #expect(model.treeRevision == revision + 1)
        revision = model.treeRevision

        // Mixed: one bump before the sub-scan, one after.
        try FileManager.default.removeItem(at: dir.appendingPathComponent("y.bin"))
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("more"), withIntermediateDirectories: true)
        try Data(count: 100).write(to: dir.appendingPathComponent("more/z.bin"))
        await model.applyWatcherEvent(.changed([dir.appendingPathComponent("y.bin").path,
                                                dir.appendingPathComponent("more").path]))
        #expect(child(model.root, "more/z.bin") != nil)
        #expect(model.treeRevision == revision + 2)
        revision = model.treeRevision

        // Nothing changed: no bump.
        await model.applyWatcherEvent(.changed([dir.appendingPathComponent("sub/b.bin").path,
                                                dir.appendingPathComponent("gone.bin").path]))
        #expect(model.treeRevision == revision)
    }

    @Test func fileReplacedByRenameCanBeTrashed() async throws {
        let (model, dir) = try await scanned()
        defer { try? FileManager.default.removeItem(at: dir) }
        model.trasher = DeletingTrasher()
        let root = try #require(model.root)
        let old = try #require(child(root, "a.bin"))
        let url = dir.appendingPathComponent("a.bin"), temp = dir.appendingPathComponent("a.bin.tmp")
        try Data(count: 10_000).write(to: temp)
        #expect(rename(temp.path, url.path) == 0) // atomic save: same size, new inode

        await model.applyWatcherEvent(.changed([temp.path, url.path]))

        let replaced = try #require(child(root, "a.bin"))
        #expect(replaced !== old)
        var st = stat()
        #expect(lstat(url.path, &st) == 0)
        #expect(replaced.fileID == UInt64(st.st_ino))
        #expect(root.children.filter { $0.name == "a.bin" }.count == 1)
        model.trash(replaced)
        #expect(model.lastError == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(child(root, "a.bin") == nil)
    }

    @Test func folderRenamedAwayAndRecreatedIsNotDoubleCounted() async throws {
        let (model, dir) = try await scanned()
        defer { try? FileManager.default.removeItem(at: dir) }
        model.trasher = DeletingTrasher()
        let root = try #require(model.root)
        let sub = dir.appendingPathComponent("sub"), backup = dir.appendingPathComponent("sub.bak")
        try FileManager.default.moveItem(at: sub, to: backup)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: false)

        await model.applyWatcherEvent(.changed([sub.path, backup.path]))

        let scanner = DiskScanner(root: dir)
        let truth = ScanTreeBuilder(rootPath: dir.path)
        for await batch in scanner.listings() { truth.apply(batch) }
        #expect(root.size == truth.root.size)
        #expect(root.fileCount == truth.root.fileCount)
        let recreated = try #require(child(root, "sub"))
        #expect(recreated.children.isEmpty)
        #expect(child(root, "sub.bak/deep/c.bin") != nil)
        model.trash(recreated)
        #expect(model.lastError == nil)
    }

    @Test func liveBumpsAreCoalescedWithATrailingBump() async throws {
        let (model, dir) = try await scanned()
        defer { try? FileManager.default.removeItem(at: dir) }
        model.liveRevisionInterval = .milliseconds(300)
        let revision = model.treeRevision
        let first = dir.appendingPathComponent("first.bin"), second = dir.appendingPathComponent("second.bin")
        let third = dir.appendingPathComponent("third.bin")
        try Data(count: 100).write(to: first)
        await model.applyWatcherEvent(.changed([first.path]))
        #expect(model.treeRevision == revision + 1, "the first change shows at once")

        try Data(count: 100).write(to: second)
        await model.applyWatcherEvent(.changed([second.path]))
        try Data(count: 100).write(to: third)
        await model.applyWatcherEvent(.changed([third.path]))
        #expect(child(model.root, "third.bin") != nil, "the tree changes at once")
        #expect(model.treeRevision == revision + 1, "the bump waits")

        #expect(await waitUntil(timeout: 3) { model.treeRevision == revision + 2 })
        try await Task.sleep(for: .milliseconds(400))
        #expect(model.treeRevision == revision + 2, "one trailing bump, then nothing")
    }

    @Test func grownFileIsResized() async throws {
        let (model, dir) = try await scanned()
        defer { try? FileManager.default.removeItem(at: dir) }
        let root = try #require(model.root)
        let a = try #require(child(root, "a.bin"))
        let rootSize = root.size, oldSize = a.size
        let url = dir.appendingPathComponent("a.bin")
        try Data(count: 500_000).write(to: url)

        await model.applyWatcherEvent(.changed([url.path]))

        #expect(a.size == allocated(url))
        #expect(root.size == rootSize - oldSize + allocated(url))
        #expect(a.modified > 0)
    }

    @Test func deletingZoomedFolderZoomsToParentWithoutHistory() async throws {
        let (model, dir) = try await scanned()
        defer { try? FileManager.default.removeItem(at: dir) }
        let root = try #require(model.root)
        let sub = try #require(child(root, "sub"))
        let deep = try #require(child(root, "sub/deep"))
        model.zoom(to: sub)
        model.zoom(to: deep)
        try FileManager.default.removeItem(at: dir.appendingPathComponent("sub/deep"))

        await model.applyWatcherEvent(.changed([dir.appendingPathComponent("sub/deep/c.bin").path,
                                                dir.appendingPathComponent("sub/deep").path]))

        #expect(model.zoomNode === sub)
        #expect(!model.canGoForward, "no history entry was pushed")
        model.goBack()
        #expect(model.zoomNode === root)
        model.goForward()
        #expect(model.zoomNode === sub)
        model.goForward()
        #expect(model.zoomNode === sub, "the removed folder is skipped")
    }

    @Test func eventAfterOwnTrashIsNoOp() async throws {
        let (model, dir) = try await scanned()
        defer { try? FileManager.default.removeItem(at: dir) }
        model.trasher = DeletingTrasher()
        let root = try #require(model.root)
        let a = try #require(child(root, "a.bin"))
        model.trash(a)
        let size = root.size, count = root.fileCount, revision = model.treeRevision

        await model.applyWatcherEvent(.changed([dir.appendingPathComponent("a.bin").path]))

        #expect(root.size == size)
        #expect(root.fileCount == count)
        #expect(model.treeRevision == revision)
    }

    @Test func knownHardLinkIsNotDoubleCounted() async throws {
        let dir = try makeTree()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appendingPathComponent("a.bin")
        try FileManager.default.linkItem(at: a, to: dir.appendingPathComponent("sub/link1.bin"))
        let model = AppModel()
        model.watchesFileSystem = false
        model.liveRevisionInterval = .zero
        model.startScan(dir)
        #expect(await waitUntil { model.scanState == .finished })
        let root = try #require(model.root)
        let size = root.size
        let link2 = dir.appendingPathComponent("link2.bin")
        let folderLink = dir.appendingPathComponent("folder/link3.bin")
        try FileManager.default.linkItem(at: a, to: link2)
        try FileManager.default.createDirectory(at: folderLink.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try FileManager.default.linkItem(at: a, to: folderLink)

        await model.applyWatcherEvent(.changed([link2.path, folderLink.path]))

        #expect(child(root, "link2.bin")?.size == 0)
        #expect(child(root, "folder/link3.bin")?.size == 0)
        #expect(root.size == size)
    }

    @Test func overflowStopsFollowingUntilNextScan() async throws {
        let (model, dir) = try await scanned()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(!model.liveUpdatesStopped)
        await model.applyWatcherEvent(.overflow)
        #expect(model.liveUpdatesStopped)
        // Nothing is applied afterwards.
        let url = dir.appendingPathComponent("late.bin")
        try Data(count: 1_000).write(to: url)
        await model.applyWatcherEvent(.changed([url.path]))
        #expect(child(model.root, "late.bin") == nil)

        model.rescan()
        #expect(!model.liveUpdatesStopped)
        #expect(await waitUntil { model.scanState == .finished })
        #expect(child(model.root, "late.bin") != nil)
    }

    @Test func staleSubScanIsDropped() async throws {
        let (model, dir) = try await scanned()
        defer { try? FileManager.default.removeItem(at: dir) }
        let oldRoot = try #require(model.root)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("new"), withIntermediateDirectories: true)
        let pending = Task { await model.applyWatcherEvent(.changed([dir.appendingPathComponent("new").path])) }
        // Lets the event start its sub-scan, which then finishes after the rescan began.
        await Task.yield()
        model.rescan()
        await pending.value
        #expect(child(oldRoot, "new") == nil)
        #expect(await waitUntil { model.scanState == .finished })
    }

    @Test func watcherRunsOnlyAfterNormalFinish() async throws {
        let dir = try makeTree()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AppModel()
        model.startScan(dir)
        #expect(!model.isFollowingChanges)
        #expect(await waitUntil { model.scanState == .finished })
        #expect(model.isFollowingChanges)

        model.rescan()
        #expect(!model.isFollowingChanges)
        model.stopScan()
        #expect(model.scanState == .cancelled)
        #expect(!model.isFollowingChanges)
    }

    @Test func realWatcherFollowsCreatedFile() async throws {
        let dir = try makeTree()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AppModel()
        model.startScan(dir)
        #expect(await waitUntil { model.scanState == .finished })
        try await Task.sleep(for: .milliseconds(200))
        try Data(count: 3_000).write(to: dir.appendingPathComponent("sub/live.bin"))
        #expect(await waitUntil(timeout: 10) { child(model.root, "sub/live.bin") != nil })
    }
}
