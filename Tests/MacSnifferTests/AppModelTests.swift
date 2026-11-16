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
}
