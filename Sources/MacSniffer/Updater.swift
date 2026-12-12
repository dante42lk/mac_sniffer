import AppKit
import CryptoKit
import Foundation

/// A release version such as 1.2.0 or 1.2.0-rc.1. A candidate sorts before its full release.
struct AppVersion: Comparable, CustomStringConvertible, Sendable {
    let major, minor, patch: Int
    let candidate: Int?

    init?(_ text: String) {
        guard let match = text.wholeMatch(of: /([0-9]{1,6})\.([0-9]{1,6})\.([0-9]{1,6})(?:-rc\.([0-9]{1,6}))?/),
              let major = Int(match.1), let minor = Int(match.2), let patch = Int(match.3) else { return nil }
        (self.major, self.minor, self.patch) = (major, minor, patch)
        candidate = match.4.flatMap { Int($0) }
    }

    var description: String { "\(major).\(minor).\(patch)" + (candidate.map { "-rc.\($0)" } ?? "") }

    static func < (a: Self, b: Self) -> Bool {
        (a.major, a.minor, a.patch, a.candidate ?? .max) < (b.major, b.minor, b.patch, b.candidate ?? .max)
    }
}

struct AppRelease: Equatable, Sendable {
    let version: AppVersion
    let archiveName: String
    let archive, checksums: URL
}

enum UpdateError: Error, LocalizedError {
    case unreachable, badChecksum, badArchive, notInstalled, notWritable

    var errorDescription: String? {
        switch self {
        case .unreachable: T("Could not reach GitHub. Check your connection and try again.")
        case .badChecksum: T("The download does not match its published checksum.")
        case .badArchive: T("The update does not contain a valid MacSniffer app.")
        case .notInstalled: T("This is a development build. Download a release to use updates.")
        case .notWritable: T("MacSniffer can\u{2019}t replace itself here. Move it to the Applications folder, open it from there, and try again.")
        }
    }
}

/// Finds, verifies, and installs MacSniffer releases from GitHub. It contacts GitHub only when asked.
enum Updater {
    static let releasesPage = "https://github.com/dante42lk/mac_sniffer/releases"
    static let channelKey = "UpdateChannel"
    private static let listing = "https://api.github.com/repos/dante42lk/mac_sniffer/releases?per_page=100"

    static var current: AppVersion? {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).flatMap { AppVersion($0) }
    }

    /// Until a choice is saved, the channel follows the running build.
    static var defaultChannel: String { current?.candidate == nil ? "latest" : "candidate" }

    private struct Listing: Decodable {
        struct Asset: Decodable { let name, browser_download_url: String }
        let tag_name: String
        let prerelease, draft: Bool
        let assets: [Asset]
    }

    /// The newest macOS release of the channel. The candidate channel also takes a newer full release.
    static func choose(from json: Data, candidates: Bool) throws -> AppRelease? {
        try JSONDecoder().decode([Listing].self, from: json).compactMap { release -> AppRelease? in
            let prefix = "mac-v"
            guard release.tag_name.hasPrefix(prefix), !release.draft,
                  let version = AppVersion(String(release.tag_name.dropFirst(prefix.count))),
                  candidates || !(release.prerelease || version.candidate != nil) else { return nil }
            // Only this repository's own release files are accepted, whatever the listing says.
            func asset(_ name: String) -> URL? {
                let expected = "\(releasesPage)/download/\(release.tag_name)/\(name)"
                return release.assets.contains { $0.name == name && $0.browser_download_url == expected } ? URL(string: expected) : nil
            }
            let name = "MacSniffer-\(version).zip"
            guard let archive = asset(name), let checksums = asset("SHA256SUMS.txt") else { return nil }
            return AppRelease(version: version, archiveName: name, archive: archive, checksums: checksums)
        }.max { $0.version < $1.version }
    }

    static func find(candidates: Bool) async throws -> AppRelease? {
        try choose(from: await fetch(URL(string: listing)!), candidates: candidates)
    }

    private static func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("MacSniffer", forHTTPHeaderField: "User-Agent")
        return request
    }

    private static func check(_ response: URLResponse) throws {
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError.unreachable }
    }

    private static func fetch(_ url: URL) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request(url))
        try check(response)
        return data
    }

    static func verify(_ archive: URL, name: String, checksums: String) throws {
        let digest = SHA256.hash(data: try Data(contentsOf: archive, options: .mappedIfSafe))
        let actual = digest.map { String(format: "%02x", $0) }.joined()
        let listed = checksums.split(whereSeparator: \.isNewline).contains { line in
            let parts = line.split(whereSeparator: \.isWhitespace)
            return parts.count == 2 && parts[1] == name && parts[0].lowercased() == actual
        }
        guard listed else { throw UpdateError.badChecksum }
    }

    /// Why the running copy can't replace itself, or nil when it can.
    static func blocked(_ app: URL) -> UpdateError? {
        guard app.pathExtension == "app" else { return .notInstalled }
        // macOS runs a freshly downloaded app from a read-only copy until it is moved.
        guard !app.path.contains("/AppTranslocation/"), FileManager.default.isWritableFile(atPath: app.path),
              FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path) else { return .notWritable }
        return nil
    }

    static func install(_ release: AppRelease, over app: URL) async throws {
        let checksums = String(decoding: try await fetch(release.checksums), as: UTF8.self)
        let (archive, response) = try await URLSession.shared.download(for: request(release.archive))
        defer { try? FileManager.default.removeItem(at: archive) }
        try check(response)
        try verify(archive, name: release.archiveName, checksums: checksums)
        try await replace(app, with: archive, version: release.version)
    }

    /// Unpacks the archive next to the app, checks the new copy, and swaps it in. A failure leaves the app as it was.
    static func replace(_ app: URL, with archive: URL, version: AppVersion) async throws {
        let files = FileManager.default
        let work = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        defer { try? files.removeItem(at: work) }
        try await run("/usr/bin/ditto", "-x", "-k", archive.path, work.path)
        let fresh = work.appendingPathComponent("MacSniffer.app")
        guard let info = NSDictionary(contentsOf: fresh.appendingPathComponent("Contents/Info.plist")),
              info["CFBundleIdentifier"] as? String == "dev.macsniffer.app",
              info["CFBundleShortVersionString"] as? String == version.description else { throw UpdateError.badArchive }
        try await run("/usr/bin/codesign", "--verify", "--deep", "--strict", fresh.path)
        _ = try files.replaceItemAt(app, withItemAt: fresh)
    }

    private static func run(_ tool: String, _ arguments: String...) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let status: Int32 = try await withCheckedThrowingContinuation { done in
            process.terminationHandler = { done.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch {
                process.terminationHandler = nil
                done.resume(throwing: error)
            }
        }
        guard status == 0 else { throw UpdateError.badArchive }
    }
}

/// The MacSniffer > Updates menu: the check, its questions, and the restart.
@MainActor @Observable
final class UpdateController {
    static let shared = UpdateController()
    private(set) var status: String?

    func check(candidates: Bool) {
        guard status == nil else { return }
        status = T("Checking\u{2026}")
        Task {
            defer { status = nil }
            do { try await update(candidates: candidates) }
            catch let error as UpdateError { tell(T("The update was not installed."), error.localizedDescription) }
            catch is URLError { tell(T("The update was not installed."), UpdateError.unreachable.localizedDescription) }
            catch is DecodingError { tell(T("The update was not installed."), UpdateError.unreachable.localizedDescription) }
            catch { tell(T("The update was not installed."), error.localizedDescription) }
        }
    }

    private func update(candidates: Bool) async throws {
        let app = Bundle.main.bundleURL
        guard let installed = Updater.current else { throw UpdateError.notInstalled }
        if let reason = Updater.blocked(app) { throw reason }
        guard let release = try await Updater.find(candidates: candidates) else {
            return tell(T("No release is available for this choice yet."), "")
        }
        // Only leaving the candidates goes back; an older candidate than the installed build is not offered.
        guard release.version > installed || release.version < installed && !candidates && installed.candidate != nil else {
            return tell(F("MacSniffer {0} is up to date.", "\(installed)"), "")
        }
        let newer = release.version > installed
        let alert = NSAlert()
        alert.messageText = newer
            ? F("MacSniffer {0} is available. You have {1}.", "\(release.version)", "\(installed)")
            : F("The latest full release is MacSniffer {0}, which is older than your {1}. Go back to it?", "\(release.version)", "\(installed)")
        alert.informativeText = T("MacSniffer will download it from GitHub and restart. If you gave it Full Disk Access, macOS will ask you to turn that on again.")
        alert.addButton(withTitle: T("Update and Restart"))
        alert.addButton(withTitle: T("Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        status = T("Downloading\u{2026}")
        try await Updater.install(release, over: app)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        _ = try await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
        NSApp.terminate(nil)
    }

    private func tell(_ message: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.addButton(withTitle: T("OK"))
        alert.runModal()
    }
}
