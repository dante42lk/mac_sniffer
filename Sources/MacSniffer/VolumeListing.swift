import AppKit
import Foundation
import Observation

/// What the volume menu needs to know about one mounted volume.
struct VolumeCandidate: Equatable {
    var url: URL
    var name: String?
    var totalBytes: Int64?
    var isBrowsable: Bool
    var isLocal: Bool
    var isRootFileSystem: Bool
}

/// One entry of the Scan Volume menu.
struct VolumeEntry: Equatable, Identifiable {
    let title: String
    /// What to scan; the startup volume maps to "/" so its firmlinked data volume is covered.
    let scanURL: URL
    var id: String { scanURL.path }
}

enum VolumeListing {
    /// Keeps local browsable volumes and names them "Name — 494 GB".
    static func entries(from candidates: [VolumeCandidate]) -> [VolumeEntry] {
        candidates.filter { $0.isBrowsable && $0.isLocal }.map { volume in
            let name = volume.name.flatMap { $0.isEmpty ? nil : $0 }
                ?? (volume.url.lastPathComponent.isEmpty ? T("Volume") : volume.url.lastPathComponent)
            let title = volume.totalBytes.map { "\(name) \u{2014} \(formatBytes($0))" } ?? name
            let isStartup = volume.isRootFileSystem || volume.url.path == "/"
            return VolumeEntry(title: title, scanURL: isStartup ? URL(fileURLWithPath: "/") : volume.url)
        }
    }

    /// Mounted volumes without the hidden system ones (Recovery, Preboot, VM, ...).
    static func mountedEntries() -> [VolumeEntry] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeTotalCapacityKey, .volumeIsBrowsableKey,
                                      .volumeIsLocalKey, .volumeIsRootFileSystemKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys,
                                                         options: [.skipHiddenVolumes]) ?? []
        return entries(from: urls.map { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            return VolumeCandidate(url: url, name: values?.volumeName,
                                   totalBytes: values?.volumeTotalCapacity.map(Int64.init),
                                   isBrowsable: values?.volumeIsBrowsable ?? false,
                                   isLocal: values?.volumeIsLocal ?? false,
                                   isRootFileSystem: values?.volumeIsRootFileSystem ?? false)
        })
    }
}

enum LaunchArguments {
    /// The first non-flag argument that is an existing directory; anything else is ignored.
    static func scanPath(from arguments: [String]) -> URL? {
        for argument in arguments where !argument.hasPrefix("-") {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: argument, isDirectory: &isDirectory), isDirectory.boolValue {
                return URL(fileURLWithPath: argument)
            }
        }
        return nil
    }

    /// A dropped directory scans itself, a dropped file its parent; non-file URLs and missing paths are skipped.
    static func dropTarget(from urls: [URL]) -> URL? {
        for url in urls where url.isFileURL {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { continue }
            return isDirectory.boolValue ? url : url.deletingLastPathComponent()
        }
        return nil
    }
}

/// The mounted volumes shown in the Scan Volume menus; refreshed when a volume is mounted, unmounted or renamed.
/// Listing reads volume resource values, which can block on a stale network mount, so it runs off the main actor;
/// the list starts empty and fills in when the first listing returns.
@MainActor @Observable final class VolumeList {
    static let shared = VolumeList(load: VolumeListing.mountedEntries)
    private(set) var entries: [VolumeEntry] = []
    @ObservationIgnored private let load: @Sendable () -> [VolumeEntry]
    /// A listing is running; a refresh requested meanwhile sets `refreshAgain` instead of starting another.
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var refreshAgain = false

    init(load: @escaping @Sendable () -> [VolumeEntry], observesWorkspace: Bool = true) {
        self.load = load
        if observesWorkspace {
            for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification,
                         NSWorkspace.didRenameVolumeNotification] {
                NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) {
                    [weak self] _ in
                    MainActor.assumeIsolated { self?.refresh() }
                }
            }
        }
        refresh()
    }

    /// Lists the volumes in the background. At most one listing runs at a time; requests that arrive meanwhile
    /// coalesce into one more listing after it, so results are published in order and the newest one wins.
    func refresh() {
        guard !refreshing else { refreshAgain = true; return }
        refreshing = true
        let load = self.load
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) { load() }.value
            guard let self else { return }
            self.refreshing = false
            if self.entries != result { self.entries = result }
            if self.refreshAgain {
                self.refreshAgain = false
                self.refresh()
            }
        }
    }
}
