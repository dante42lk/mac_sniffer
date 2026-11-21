import Foundation
import Testing
@testable import MacSniffer

@Suite struct VolumeListingTests {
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
