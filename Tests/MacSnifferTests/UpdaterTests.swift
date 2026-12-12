import CryptoKit
import Foundation
import Testing
@testable import MacSniffer

struct UpdaterTests {
    private func release(_ tag: String, preview: Bool = false, draft: Bool = false,
                         host: String = "https://github.com/dante42lk/mac_sniffer") -> String {
        let assets = ["MacSniffer-\(tag.replacingOccurrences(of: "mac-v", with: "")).zip", "SHA256SUMS.txt"].map {
            #"{"name":"\#($0)","browser_download_url":"\#(host)/releases/download/\#(tag)/\#($0)"}"#
        }
        return #"{"tag_name":"\#(tag)","prerelease":\#(preview),"draft":\#(draft),"assets":[\#(assets.joined(separator: ","))]}"#
    }

    private func choose(_ releases: String..., candidates: Bool) throws -> String? {
        try Updater.choose(from: Data("[\(releases.joined(separator: ","))]".utf8), candidates: candidates)?.version.description
    }

    @Test func versionsOrderCandidatesBeforeTheirRelease() throws {
        let ordered = try ["1.1.9", "1.2.0-rc.2", "1.2.0-rc.10", "1.2.0", "1.10.0"].map { try #require(AppVersion($0)) }
        #expect(ordered.shuffled().sorted() == ordered)
        #expect(AppVersion("1.2") == nil && AppVersion("1.2.0-beta") == nil && AppVersion("x1.2.0") == nil)
    }

    @Test func channelsPickTheRightRelease() throws {
        let full = release("mac-v1.1.0"), candidate = release("mac-v1.2.0-rc.1", preview: true)
        let ignored = [release("mac-v3.0.0", draft: true), release("mac-v9.0.0", host: "https://example.com"), release("windows-v8.0.0")]
            .joined(separator: ",")
        #expect(try choose(full, candidate, ignored, candidates: false) == "1.1.0")
        #expect(try choose(full, candidate, ignored, candidates: true) == "1.2.0-rc.1")
        #expect(try choose(candidate, release("mac-v1.2.0"), candidates: true) == "1.2.0")
        #expect(try choose(candidate, candidates: false) == nil)
    }

    @Test func onlyInstalledAppsUpdate() {
        #expect(Updater.blocked(URL(fileURLWithPath: "/tmp/MacSniffer")) == .notInstalled)
        #expect(Updater.blocked(URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/y/d/MacSniffer.app")) == .notWritable)
    }

    /// A signed stand-in app: a copied system tool with the given version.
    private func makeApp(in folder: URL, version: String, sign: Bool = true) throws -> URL {
        let app = folder.appendingPathComponent("MacSniffer.app")
        let binary = app.appendingPathComponent("Contents/MacOS/MacSniffer")
        try FileManager.default.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: binary.path)
        let info: NSDictionary = ["CFBundleIdentifier": "dev.macsniffer.app", "CFBundleExecutable": "MacSniffer",
                                  "CFBundlePackageType": "APPL", "CFBundleShortVersionString": version]
        try info.write(to: app.appendingPathComponent("Contents/Info.plist"))
        if sign { try run("/usr/bin/codesign", "--force", "--sign", "-", app.path) }
        return app
    }

    private func run(_ tool: String, _ arguments: String...) throws {
        let process = try Process.run(URL(fileURLWithPath: tool), arguments: arguments)
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    private func version(of app: URL) -> String? {
        NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String
    }

    @Test func verifiedUpdateReplacesTheAppAndBadOnesDoNot() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UpdaterTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let installed = try makeApp(in: root.appendingPathComponent("installed"), version: "1.2.0-rc.1")
        let fresh = try makeApp(in: root.appendingPathComponent("fresh"), version: "1.2.0")
        let archive = root.appendingPathComponent("MacSniffer-1.2.0.zip")
        try run("/usr/bin/ditto", "-c", "-k", "--keepParent", fresh.path, archive.path)

        let hash = SHA256.hash(data: try Data(contentsOf: archive)).map { String(format: "%02x", $0) }.joined()
        try Updater.verify(archive, name: "MacSniffer-1.2.0.zip", checksums: "\(hash)  MacSniffer-1.2.0.zip\n")
        #expect(throws: UpdateError.badChecksum) {
            try Updater.verify(archive, name: "MacSniffer-1.2.0.zip", checksums: "\(hash)  Other.zip\n")
        }

        // The archive's version must be the one that was offered.
        await #expect(throws: UpdateError.badArchive) {
            try await Updater.replace(installed, with: archive, version: try #require(AppVersion("1.3.0")))
        }
        #expect(version(of: installed) == "1.2.0-rc.1")

        // A copy altered after signing is refused.
        try Data("x".utf8).write(to: fresh.appendingPathComponent("Contents/MacOS/MacSniffer"))
        let altered = root.appendingPathComponent("altered.zip")
        try run("/usr/bin/ditto", "-c", "-k", "--keepParent", fresh.path, altered.path)
        await #expect(throws: UpdateError.badArchive) {
            try await Updater.replace(installed, with: altered, version: try #require(AppVersion("1.2.0")))
        }
        #expect(version(of: installed) == "1.2.0-rc.1")

        try await Updater.replace(installed, with: archive, version: try #require(AppVersion("1.2.0")))
        #expect(version(of: installed) == "1.2.0")
        #expect(try FileManager.default.contentsOfDirectory(atPath: installed.deletingLastPathComponent().path) == ["MacSniffer.app"])
    }
}
