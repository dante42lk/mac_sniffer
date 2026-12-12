import Foundation
import Testing
@testable import MacSniffer

@Suite(.english) struct VolumeListingTests {
    private func volume(_ path: String, _ name: String?, _ bytes: Int64? = nil, browsable: Bool = true,
                        local: Bool = true, root: Bool = false) -> VolumeCandidate {
        VolumeCandidate(url: URL(fileURLWithPath: path), name: name, totalBytes: bytes, isBrowsable: browsable,
                        isLocal: local, isRootFileSystem: root)
    }

    @Test func filtersAndNames() {
        let entries = VolumeListing.entries(from: [
            volume("/", "Macintosh HD", 494_000_000_000, root: true),
            volume("/Volumes/Hidden", "VM", 1_000_000_000, browsable: false),
            volume("/Volumes/Share", "Share", 5_000_000_000, local: false),
            volume("/Volumes/Backup", "Backup", 2_000_000_000_000),
            volume("/Volumes/NoSize", nil),
        ])
        #expect(entries.map(\.title) == ["Macintosh HD \u{2014} 494 GB", "Backup \u{2014} 2 TB", "NoSize"])
        #expect(entries.map(\.scanURL.path) == ["/", "/Volumes/Backup", "/Volumes/NoSize"])
    }

    @Test func startupVolumeMapsToSlash() {
        let entries = VolumeListing.entries(from: [volume("/System/Volumes/Data", "Data", 1_000, root: true)])
        #expect(entries.first?.scanURL.path == "/")
    }

    @Test func mountedEntriesAreUsable() {
        let entries = VolumeListing.mountedEntries()
        #expect(entries.contains { $0.scanURL.path == "/" })
    }
}

/// Counts listings; each takes `delay` and returns one entry titled with its number.
private final class CountingLoader: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    let delay: TimeInterval
    init(delay: TimeInterval) { self.delay = delay }
    var calls: Int { lock.withLock { count } }
    func load() -> [VolumeEntry] {
        let n = lock.withLock { count += 1; return count }
        Thread.sleep(forTimeInterval: delay)
        return [VolumeEntry(title: "\(n)", scanURL: URL(fileURLWithPath: "/"))]
    }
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

@MainActor
@Suite struct VolumeListTests {
    @Test func slowListingDoesNotBlockTheMainActor() async {
        let loader = CountingLoader(delay: 0.5)
        let start = Date()
        let list = VolumeList(load: { loader.load() }, observesWorkspace: false)
        #expect(Date().timeIntervalSince(start) < 0.25)
        #expect(list.entries.isEmpty)
        #expect(await waitUntil(timeout: 30) { list.entries.map(\.title) == ["1"] })
    }

    @Test func overlappingRefreshesCoalesceAndNewestWins() async throws {
        let loader = CountingLoader(delay: 0.2)
        let list = VolumeList(load: { loader.load() }, observesWorkspace: false)
        list.refresh()
        list.refresh()
        list.refresh()
        // Generous: the listing runs at utility priority, which a busy parallel test run can delay for seconds.
        #expect(await waitUntil(timeout: 30) { list.entries.map(\.title) == ["2"] })
        try await Task.sleep(for: .milliseconds(400))
        #expect(loader.calls == 2, "the three requests during the first listing ran as one")
        #expect(list.entries.map(\.title) == ["2"])
    }
}

@Suite struct LaunchArgumentsTests {
    private func tempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func firstExistingDirectoryWins() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(LaunchArguments.scanPath(from: ["--flag", "/no/such/dir", dir.path])?.path == dir.path)
        #expect(LaunchArguments.scanPath(from: ["/no/such/dir"]) == nil)
        #expect(LaunchArguments.scanPath(from: []) == nil)
    }

    @Test func filePathIsNotPromotedOnCommandLine() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("a.txt")
        try Data("x".utf8).write(to: file)
        #expect(LaunchArguments.scanPath(from: [file.path]) == nil)
    }

    @Test func dropDirectoryScansItselfFileScansParent() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("a.txt")
        try Data("x".utf8).write(to: file)
        #expect(LaunchArguments.dropTarget(from: [dir])?.path == dir.path)
        #expect(LaunchArguments.dropTarget(from: [file])?.path == dir.path)
        #expect(LaunchArguments.dropTarget(from: [URL(string: "https://x.test")!]) == nil)
        #expect(LaunchArguments.dropTarget(from: [URL(fileURLWithPath: "/no/such/thing")]) == nil)
    }
}
