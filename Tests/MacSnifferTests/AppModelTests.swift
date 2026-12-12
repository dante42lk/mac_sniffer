import Foundation
import Testing
import SnifferCore
@testable import MacSniffer

@MainActor
private func makeTree(dirs: Int = 0) throws -> URL {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("AppModelTests-\(UUID().uuidString)")
    let fm = FileManager.default
    try fm.createDirectory(at: base.appendingPathComponent("sub"), withIntermediateDirectories: true)
    try Data(count: 10_000).write(to: base.appendingPathComponent("a.bin"))
    try Data(count: 20_000).write(to: base.appendingPathComponent("sub/b.bin"))
    try Data(count: 30_000).write(to: base.appendingPathComponent("sub/c.bin"))
    for i in 0..<dirs {
        try fm.createDirectory(at: base.appendingPathComponent("d\(i)/e"), withIntermediateDirectories: true)
        try Data(count: 100).write(to: base.appendingPathComponent("d\(i)/e/f.bin"))
    }
    return base
}

@MainActor
private func waitFor(_ model: AppModel, _ states: Set<ScanState>, timeout: Double = 30) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if states.contains(model.scanState) { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return states.contains(model.scanState)
}

@MainActor
@Suite(.english) struct AppModelTests {
    @Test func scanPopulatesTree() async throws {
        let dir = try makeTree()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AppModel()
        model.startScan(dir)
        #expect(await waitFor(model, [.finished]))
        let root = try #require(model.root)
        #expect(root.fileCount == 3)
        #expect(root.size >= 60_000)
        #expect(model.zoomNode === root)
        #expect(model.scanState == .finished)
        #expect(model.progress.files == 3)
    }

    @Test func zoomAndHistory() async throws {
        let dir = try makeTree()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AppModel()
        model.startScan(dir)
        #expect(await waitFor(model, [.finished]))
        let root = try #require(model.root)
        let sub = try #require(root.children.first { $0.name == "sub" })
        model.zoom(to: sub)
        #expect(model.zoomNode === sub)
        #expect(model.canGoBack)
        #expect(model.breadcrumb.map(\.name).last == "sub")
        model.goBack()
        #expect(model.zoomNode === root)
        model.goForward()
        #expect(model.zoomNode === sub)
        model.goUp()
        #expect(model.zoomNode === root)
    }

    @Test func zoomIgnoresFiles() async throws {
        let dir = try makeTree()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AppModel()
        model.startScan(dir)
        #expect(await waitFor(model, [.finished]))
        let file = try #require(model.root?.children.first { !$0.isDirectory })
        model.zoom(to: file)
        #expect(model.zoomNode === model.root)
    }

    @Test func rescanReplacesTree() async throws {
        let dir = try makeTree()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AppModel()
        model.startScan(dir)
        #expect(await waitFor(model, [.finished]))
        let oldRoot = try #require(model.root)
        let count = oldRoot.fileCount
        try Data(count: 5_000).write(to: dir.appendingPathComponent("new.bin"))
        model.rescan()
        #expect(await waitFor(model, [.finished]))
        let newRoot = try #require(model.root)
        #expect(newRoot !== oldRoot)
        #expect(newRoot.fileCount == count + 1)
        #expect(model.zoomNode === newRoot)
    }

    @Test func stopScanCancels() async throws {
        let dir = try makeTree(dirs: 200)
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AppModel()
        model.startScan(dir)
        model.stopScan()
        #expect(await waitFor(model, [.cancelled, .finished], timeout: 2))
        #expect(model.scanState != .scanning)
    }

    // MARK: - Trash

    private func scanned(_ trasher: any Trasher) async throws -> (AppModel, URL) {
        let dir = try makeTree()
        let model = AppModel()
        model.trasher = trasher
        model.startScan(dir)
        #expect(await waitFor(model, [.finished]))
        return (model, dir)
    }

    @Test func trashRemovesNodeAndUpdatesSizes() async throws {
        let recorder = RecordingTrasher()
        let (model, dir) = try await scanned(recorder)
        defer { try? FileManager.default.removeItem(at: dir) }
        let root = try #require(model.root)
        let sub = try #require(root.children.first { $0.name == "sub" })
        let node = try #require(sub.children.first { $0.name == "b.bin" })
        model.selection = node
        let size = node.size, rootSize = root.size, count = root.fileCount, path = node.path
        let revision = model.treeRevision

        model.trash(node)

        #expect(recorder.urls.map(\.path) == [path])
        #expect(root.size == rootSize - size)
        #expect(root.fileCount == count - 1)
        #expect(model.treeRevision > revision)
        #expect(model.selection == nil)
        #expect(!sub.children.contains { $0 === node })
        #expect(model.trashedBytes == size)
        #expect(model.lastError == nil)
    }

    @Test func trashFailureChangesNothing() async throws {
        let (model, dir) = try await scanned(ThrowingTrasher())
        defer { try? FileManager.default.removeItem(at: dir) }
        let root = try #require(model.root)
        let sub = try #require(root.children.first { $0.name == "sub" })
        let node = try #require(sub.children.first { $0.name == "b.bin" })
        model.selection = node
        let size = root.size, count = root.fileCount, kids = sub.children.count
        let revision = model.treeRevision

        model.trash(node)

        #expect(model.lastError != nil)
        #expect(root.size == size)
        #expect(root.fileCount == count)
        #expect(sub.children.count == kids)
        #expect(model.treeRevision == revision)
        #expect(model.trashedBytes == 0)
        #expect(model.selection === node)
    }

    @Test func trashingZoomedAncestorResetsZoom() async throws {
        let dir = try makeTree()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sub/deep"),
                                                withIntermediateDirectories: true)
        try Data(count: 1_000).write(to: dir.appendingPathComponent("sub/deep/x.bin"))
        let model = AppModel()
        model.trasher = RecordingTrasher()
        model.startScan(dir)
        #expect(await waitFor(model, [.finished]))
        let root = try #require(model.root)
        let sub = try #require(root.children.first { $0.name == "sub" })
        let deep = try #require(sub.children.first { $0.name == "deep" })
        model.zoom(to: sub)
        model.zoom(to: deep)
        model.hovered = deep.children.first

        model.trash(sub)

        #expect(model.zoomNode === root)
        #expect(model.hovered == nil)
        #expect(!model.canGoBack || model.zoomNode === root)
    }

    @Test func trashingRetainedDescendantOfTrashedNodeIsRefused() async throws {
        let recorder = RecordingTrasher()
        let (model, dir) = try await scanned(recorder)
        defer { try? FileManager.default.removeItem(at: dir) }
        let root = try #require(model.root)
        let sub = try #require(root.children.first { $0.name == "sub" })
        let child = try #require(sub.children.first)
        model.trash(sub)
        #expect(recorder.urls.count == 1)
        let size = root.size, count = root.fileCount, revision = model.treeRevision, trashed = model.trashedBytes

        model.trash(child)

        #expect(recorder.urls.count == 1)
        #expect(model.lastError == nil)
        #expect(root.size == size && root.fileCount == count)
        #expect(model.treeRevision == revision)
        #expect(model.trashedBytes == trashed)
    }

    @Test func trashRootIsRefused() async throws {
        let recorder = RecordingTrasher()
        let (model, dir) = try await scanned(recorder)
        defer { try? FileManager.default.removeItem(at: dir) }
        model.trash(try #require(model.root))
        #expect(recorder.urls.isEmpty)
        #expect(model.root != nil)
    }

    // MARK: - Final fix wave

    @Test func staleScanIsIgnored() async throws {
        let a = try makeTree(dirs: 200)
        defer { try? FileManager.default.removeItem(at: a) }
        let b = FileManager.default.temporaryDirectory.appendingPathComponent("AppModelTests-B-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: b) }
        try FileManager.default.createDirectory(at: b, withIntermediateDirectories: true)
        try Data(count: 4_000).write(to: b.appendingPathComponent("only-b.bin"))

        let model = AppModel()
        model.startScan(a)
        model.startScan(b)
        #expect(await waitFor(model, [.finished]))
        // Give any leftover consumer of A a chance to (wrongly) touch state.
        try await Task.sleep(for: .milliseconds(200))
        let root = try #require(model.root)
        #expect(root.name == b.path)
        #expect(root.fileCount == 1)
        #expect(root.children.map(\.name) == ["only-b.bin"])
        #expect(model.progress.files == 1)
    }

    @Test func foldersOpenWhileScanning() async throws {
        let dir = try makeTree(dirs: 2_000)
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AppModel()
        model.startScan(dir)
        var folder: FileNode?
        while folder == nil, model.scanState == .scanning {
            await Task.yield()
            folder = model.root?.children.first { $0.name == "d0" }
        }
        let d0 = try #require(folder)
        try #require(model.scanState == .scanning)
        model.zoom(to: d0)
        #expect(model.zoomNode === d0)
        #expect(model.canGoBack)
        // The folder keeps filling in as its listing arrives, and the zoom survives the rest of the scan.
        #expect(await waitFor(model, [.finished], timeout: 20))
        #expect(model.zoomNode === d0)
        #expect(d0.children.contains { $0.name == "e" && $0.size > 0 })
        model.goBack()
        #expect(model.zoomNode === model.root)
    }

    @Test func trashRefusedWhileScanning() async throws {
        let dir = try makeTree(dirs: 2_000)
        defer { try? FileManager.default.removeItem(at: dir) }
        let recorder = RecordingTrasher()
        let model = AppModel()
        model.trasher = recorder
        model.startScan(dir)
        var file: FileNode?
        while file == nil, model.scanState == .scanning {
            await Task.yield()
            file = model.root?.children.first { $0.name == "a.bin" }
        }
        let node = try #require(file)
        try #require(model.scanState == .scanning)
        model.trash(node)
        #expect(recorder.urls.isEmpty)
        #expect(model.root?.children.contains { $0 === node } == true)
        model.stopScan()
    }

    @Test func trashAllowedAfterStoppedScan() async throws {
        let dir = try makeTree(dirs: 2_000)
        defer { try? FileManager.default.removeItem(at: dir) }
        let recorder = RecordingTrasher()
        let model = AppModel()
        model.trasher = recorder
        model.startScan(dir)
        var file: FileNode?
        while file == nil, model.scanState == .scanning {
            await Task.yield()
            file = model.root?.children.first { $0.name == "a.bin" }
        }
        let node = try #require(file)
        model.stopScan()
        try #require(model.scanState == .cancelled)
        model.selection = node
        #expect(model.canTrashSelection)
        let path = node.path
        model.trash(node)
        #expect(recorder.urls.map(\.path) == [path])
        #expect(model.trashedBytes == node.size)
    }

    @Test func stopKeepsProgressAndShowsFreeSpace() async throws {
        let dir = try makeTree(dirs: 2_000)
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AppModel()
        model.startScan(dir)
        while model.root?.children.isEmpty != false, model.scanState == .scanning { await Task.yield() }
        model.stopScan()
        try #require(model.scanState == .cancelled)
        #expect(model.progress.files == model.root?.fileCount)
        let deadline = Date().addingTimeInterval(3)
        while model.volumeFreeBytes == nil, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.volumeFreeBytes != nil)
        #expect(model.volumeTotalBytes != nil)
    }

    @Test func trashingMissingItemRemovesGhost() async throws {
        let (model, dir) = try await scanned(MissingTrasher())
        defer { try? FileManager.default.removeItem(at: dir) }
        let root = try #require(model.root)
        let sub = try #require(root.children.first { $0.name == "sub" })
        let node = try #require(sub.children.first { $0.name == "b.bin" })
        let size = root.size, count = root.fileCount, nodeSize = node.size
        model.selection = node

        model.trash(node)

        #expect(!sub.children.contains { $0 === node })
        #expect(root.size == size - nodeSize)
        #expect(root.fileCount == count - 1)
        #expect(model.trashedBytes == 0)
        #expect(model.selection == nil)
        #expect(model.lastError == "\u{201C}b.bin\u{201D} no longer exists on disk. It was removed from the map.")
    }

    @Test func navigationClearsSelectionOutsideZoom() async throws {
        let dir = try makeTree()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sub/deep"),
                                                withIntermediateDirectories: true)
        try Data(count: 1_000).write(to: dir.appendingPathComponent("sub/deep/x.bin"))
        let model = AppModel()
        model.startScan(dir)
        #expect(await waitFor(model, [.finished]))
        let root = try #require(model.root)
        let a = try #require(root.children.first { $0.name == "a.bin" })
        let sub = try #require(root.children.first { $0.name == "sub" })
        let deep = try #require(sub.children.first { $0.name == "deep" })
        let b = try #require(sub.children.first { $0.name == "b.bin" })

        model.selection = a
        model.zoom(to: sub)
        #expect(model.selection == nil, "zoom away from the selection clears it")

        model.selection = b
        model.zoom(to: deep)
        #expect(model.selection == nil)

        model.selection = deep.children.first
        model.goBack()  // to sub: deep/x.bin is inside sub
        #expect(model.selection === deep.children.first)
        model.goForward()  // to deep
        #expect(model.selection === deep.children.first)

        model.selection = b
        model.goForward()  // no forward: unchanged zoom, keep nothing outside deep anyway
        model.goBack()  // to sub, b inside
        #expect(model.selection === b)
        model.goBack()  // to root, b inside
        #expect(model.selection === b)
        model.goForward()  // to sub
        #expect(model.selection === b)

        model.zoom(to: deep)
        #expect(model.selection == nil)
        model.selection = deep.children.first
        model.goUp()  // to sub
        #expect(model.selection === deep.children.first)
        model.selection = b
        model.zoom(to: deep)
        model.selection = nil
        model.goBack()
        model.selection = a
        model.goForward()  // to deep, a outside
        #expect(model.selection == nil)
    }

    @Test func trashClearsQuickLookOfNodeOrDescendant() async throws {
        let (model, dir) = try await scanned(RecordingTrasher())
        defer { try? FileManager.default.removeItem(at: dir) }
        let root = try #require(model.root)
        let a = try #require(root.children.first { $0.name == "a.bin" })
        let sub = try #require(root.children.first { $0.name == "sub" })
        let b = try #require(sub.children.first { $0.name == "b.bin" })

        model.quickLookURL = b.url
        model.trash(a)
        #expect(model.quickLookURL == b.url, "unrelated trash keeps the preview")

        model.trash(sub)
        #expect(model.quickLookURL == nil, "trashing an ancestor clears the preview")

        let (model2, dir2) = try await scanned(RecordingTrasher())
        defer { try? FileManager.default.removeItem(at: dir2) }
        let a2 = try #require(model2.root?.children.first { $0.name == "a.bin" })
        model2.quickLookURL = a2.url
        model2.trash(a2)
        #expect(model2.quickLookURL == nil)
    }

    @Test func pointerTargetReResolvesAfterRelayout() async throws {
        let dir = try makeTree()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AppModel()
        model.startScan(dir)
        #expect(await waitFor(model, [.finished]))
        let root = try #require(model.root)
        let sub = try #require(root.children.first { $0.name == "sub" })
        let frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        let point = CGPoint(x: 400, y: 300)

        let before = TreemapLayout.layout(root: root, in: frame)
        model.resolvePointerTarget(cells: before, at: point)
        let first = try #require(model.hovered)
        #expect(model.contextMenuTarget === first)

        model.zoom(to: sub)
        let after = TreemapLayout.layout(root: sub, in: frame)
        model.resolvePointerTarget(cells: after, at: point)
        let expected = TreemapLayout.hitTest(after, at: point)?.node
        #expect(model.hovered === expected)
        #expect(model.contextMenuTarget === expected)
        #expect(model.hovered?.isDescendant(of: sub) == true)

        model.resolvePointerTarget(cells: after, at: CGPoint(x: -50, y: -50))
        #expect(model.hovered == nil && model.contextMenuTarget == nil)

        model.hovered = sub
        model.contextMenuTarget = sub
        model.resolvePointerTarget(cells: after, at: nil)
        #expect(model.hovered === sub && model.contextMenuTarget === sub, "pointer outside the view: untouched")
    }

    @Test func newScanClearsPointerState() async throws {
        let dir = try makeTree()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AppModel()
        model.startScan(dir)
        #expect(await waitFor(model, [.finished]))
        let node = try #require(model.root?.children.first)
        model.selection = node
        model.hovered = node
        model.contextMenuTarget = node
        model.rescan()
        #expect(model.selection == nil && model.hovered == nil && model.contextMenuTarget == nil)
        #expect(await waitFor(model, [.finished]))
    }

    @Test func canTrashSelectionRules() async throws {
        let (model, dir) = try await scanned(RecordingTrasher())
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(!model.canTrashSelection)
        model.selection = model.root
        #expect(!model.canTrashSelection)
        model.selection = model.root?.children.first
        #expect(model.canTrashSelection)
    }

    @Test func confirmationTextFinished() {
        let text = FileActions.trashConfirmationText(name: "big.mov", sizeText: "1.2 GB", path: "/x/big.mov",
                                                     scanState: .finished)
        #expect(text.title == "Move \u{201C}big.mov\u{201D} to the Trash?")
        #expect(text.message == "1.2 GB in /x/big.mov. You can restore it from the Trash.")
    }

    @Test func confirmationTextAfterStoppedScan() {
        let text = FileActions.trashConfirmationText(name: "dir", sizeText: "3 MB", path: "/x/dir",
                                                     scanState: .cancelled)
        #expect(text.title == "Move \u{201C}dir\u{201D} to the Trash?")
        #expect(text.message == "3 MB in /x/dir. You can restore it from the Trash. "
                + "The scan was stopped early, so the real size may be larger.")
    }

    @Test func fullDiskAccessGrantOffersRescan() async throws {
        let dir = try makeTree()
        defer { try? FileManager.default.removeItem(at: dir) }
        let locked = dir.appendingPathComponent("locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }

        let model = AppModel()
        model.fullDiskAccessGranted = false
        model.startScan(dir)
        #expect(await waitFor(model, [.finished]))
        #expect(model.unreadableCount == 1)
        #expect(model.fullDiskAccessBanner == .needsAccess)

        model.updateFullDiskAccess(granted: true)
        #expect(model.fullDiskAccessBanner == .rescanNeeded)
        model.updateFullDiskAccess(granted: true)
        #expect(model.fullDiskAccessBanner == .rescanNeeded)

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
        model.rescan()
        #expect(model.fullDiskAccessBanner == nil)
        #expect(await waitFor(model, [.finished]))
        #expect(model.unreadableCount == 0)
        #expect(model.fullDiskAccessBanner == nil)
    }

    @Test func trashingUnreadableFolderUpdatesUnreadableCount() async throws {
        let dir = try makeTree()
        defer { try? FileManager.default.removeItem(at: dir) }
        let locked = dir.appendingPathComponent("locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        let model = AppModel()
        model.watchesFileSystem = false
        model.trasher = RecordingTrasher()
        model.startScan(dir)
        #expect(await waitFor(model, [.finished]))
        #expect(model.unreadableCount == 1)
        let node = try #require(model.root?.children.first { $0.name == "locked" })

        model.trash(node)

        #expect(model.lastError == nil)
        #expect(model.unreadableCount == 0)
    }

    @Test func fullDiskAccessGrantDuringScanOffersRescanWhenItEnds() async throws {
        let dir = try makeTree()
        defer { try? FileManager.default.removeItem(at: dir) }
        let locked = dir.appendingPathComponent("locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }

        let model = AppModel()
        model.fullDiskAccessGranted = false
        model.startScan(dir)
        try #require(model.scanState == .scanning)
        model.updateFullDiskAccess(granted: true)
        #expect(model.fullDiskAccessBanner != .rescanNeeded)
        #expect(await waitFor(model, [.finished]))
        #expect(model.unreadableCount == 1)
        #expect(model.fullDiskAccessBanner == .rescanNeeded)
    }

    @Test func fullDiskAccessGrantDuringScanWithoutUnreadableShowsNothing() async throws {
        let dir = try makeTree()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AppModel()
        model.fullDiskAccessGranted = false
        model.startScan(dir)
        model.updateFullDiskAccess(granted: true)
        #expect(await waitFor(model, [.finished]))
        #expect(model.fullDiskAccessBanner == nil)
    }

    @Test func fullDiskAccessGrantWithoutUnreadableHidesBanner() async throws {
        let dir = try makeTree()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AppModel()
        model.fullDiskAccessGranted = false
        model.startScan(dir)
        #expect(await waitFor(model, [.finished]))
        model.updateFullDiskAccess(granted: true)
        #expect(model.fullDiskAccessBanner == nil)
    }

    @Test func systemTrasherMovesFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("MacSnifferTrash-\(UUID().uuidString).bin")
        try Data(count: 100).write(to: url)
        let trashed = try SystemTrasher().trash(url)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        if let trashed { try? FileManager.default.removeItem(at: trashed) }
    }

    // MARK: - Rescan restore and trash revalidation

    @Test func rescanRestoresZoomedFolder() async throws {
        let dir = try makeTree()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AppModel()
        model.watchesFileSystem = false
        model.startScan(dir)
        #expect(await waitFor(model, [.finished]))
        let sub = try #require(model.root?.children.first { $0.name == "sub" })
        model.zoom(to: sub)

        model.rescan()
        #expect(await waitFor(model, [.finished]))

        let newSub = try #require(model.root?.children.first { $0.name == "sub" })
        #expect(model.zoomNode === newSub)
        #expect(!model.canGoBack && !model.canGoForward, "history starts fresh")
    }

    @Test func rescanRestoreFallsBackToDeepestExistingFolder() async throws {
        let dir = try makeTree()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sub/deep"), withIntermediateDirectories: true)
        let model = AppModel()
        model.watchesFileSystem = false
        model.startScan(dir)
        #expect(await waitFor(model, [.finished]))
        let deep = try #require(model.root?.children.first { $0.name == "sub" }?.children.first { $0.name == "deep" })
        model.zoom(to: deep)
        try FileManager.default.removeItem(at: dir.appendingPathComponent("sub/deep"))

        model.rescan()
        #expect(await waitFor(model, [.finished]))

        #expect(model.zoomNode?.name == "sub")
    }

    @Test func navigatingAfterRescanCancelsRestore() async throws {
        let dir = try makeTree()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AppModel()
        model.watchesFileSystem = false
        model.startScan(dir)
        #expect(await waitFor(model, [.finished]))
        let sub = try #require(model.root?.children.first { $0.name == "sub" })
        model.zoom(to: sub)

        model.rescan()
        let root = try #require(model.root)
        model.zoom(to: root) // no-op zoom still counts as the user navigating
        #expect(await waitFor(model, [.finished]))

        #expect(model.zoomNode === model.root)
    }

    @Test func startingAnotherScanDropsPendingRestore() async throws {
        let dir = try makeTree()
        let other = try makeTree()
        defer { try? FileManager.default.removeItem(at: dir); try? FileManager.default.removeItem(at: other) }
        let model = AppModel()
        model.watchesFileSystem = false
        model.startScan(dir)
        #expect(await waitFor(model, [.finished]))
        model.zoom(to: try #require(model.root?.children.first { $0.name == "sub" }))

        model.rescan()
        model.startScan(other)
        #expect(model.pendingZoomRestore == nil)
        #expect(await waitFor(model, [.finished]))

        #expect(model.zoomNode === model.root)
    }

    @Test func stoppingRescanDropsPendingRestore() async throws {
        let dir = try makeTree()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AppModel()
        model.watchesFileSystem = false
        model.startScan(dir)
        #expect(await waitFor(model, [.finished]))
        model.zoom(to: try #require(model.root?.children.first { $0.name == "sub" }))

        model.rescan()
        #expect(model.pendingZoomRestore != nil)
        model.stopScan()

        #expect(model.pendingZoomRestore == nil)
    }

    @Test func trashRefusesReplacedFile() async throws {
        let recorder = RecordingTrasher()
        let (model, dir) = try await scanned(recorder)
        defer { try? FileManager.default.removeItem(at: dir) }
        let root = try #require(model.root)
        let node = try #require(root.children.first { $0.name == "a.bin" })
        let url = dir.appendingPathComponent("a.bin")
        try FileManager.default.removeItem(at: url)
        try Data(count: 10_000).write(to: url) // new inode
        let revision = model.treeRevision

        model.trash(node)

        #expect(recorder.urls.isEmpty)
        #expect(model.lastError == "\u{201C}a.bin\u{201D} changed since the scan; rescan first.")
        #expect(model.treeRevision == revision)
        #expect(root.children.contains { $0 === node })
    }

    @Test func trashRefusesFolderReplacedBySymlink() async throws {
        let recorder = RecordingTrasher()
        let (model, dir) = try await scanned(recorder)
        defer { try? FileManager.default.removeItem(at: dir) }
        let sub = try #require(model.root?.children.first { $0.name == "sub" })
        let url = dir.appendingPathComponent("sub")
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: dir.appendingPathComponent("a.bin"))

        model.trash(sub)

        #expect(recorder.urls.isEmpty)
        #expect(model.lastError?.contains("changed since the scan") == true)
    }
}

private final class RecordingTrasher: Trasher, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [URL] = []
    var urls: [URL] { lock.withLock { recorded } }
    func trash(_ url: URL) throws -> URL? { lock.withLock { recorded.append(url) }; return nil }
}

private struct MissingTrasher: Trasher {
    func trash(_ url: URL) throws -> URL? { throw CocoaError(.fileNoSuchFile) }
}

private struct ThrowingTrasher: Trasher {
    func trash(_ url: URL) throws -> URL? { throw CocoaError(.fileWriteNoPermission) }
}
