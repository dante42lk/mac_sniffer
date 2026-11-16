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
private func waitFor(_ model: AppModel, _ states: Set<ScanState>, timeout: Double = 5) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if states.contains(model.scanState) { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return states.contains(model.scanState)
}

@MainActor
@Suite struct AppModelTests {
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

    @Test func systemTrasherMovesFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("MacSnifferTrash-\(UUID().uuidString).bin")
        try Data(count: 100).write(to: url)
        let trashed = try SystemTrasher().trash(url)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        if let trashed { try? FileManager.default.removeItem(at: trashed) }
    }
}

private final class RecordingTrasher: Trasher, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [URL] = []
    var urls: [URL] { lock.withLock { recorded } }
    func trash(_ url: URL) throws -> URL? { lock.withLock { recorded.append(url) }; return nil }
}

private struct ThrowingTrasher: Trasher {
    func trash(_ url: URL) throws -> URL? { throw CocoaError(.fileWriteNoPermission) }
}
