import Foundation
import Observation
import SnifferCore

enum ScanState: Equatable { case idle, scanning, finished, cancelled }

@MainActor @Observable final class AppModel {
    private(set) var root: FileNode?
    /// Directory currently filling the map; `root` after a scan starts.
    private(set) var zoomNode: FileNode?
    private(set) var scanState: ScanState = .idle
    private(set) var progress = ScanProgress()
    /// Bumped whenever the tree or its sizes change; views observe this.
    private(set) var treeRevision = 0
    private(set) var volumeFreeBytes: Int64?
    private(set) var volumeTotalBytes: Int64?
    var filterText = ""
    var selection: FileNode?
    var hovered: FileNode?
    /// Node under the pointer when a context menu opens.
    var contextMenuTarget: FileNode?
    /// Message of the last failed action; ContentView shows it in an alert and clears it.
    var lastError: String?
    /// File being previewed by Quick Look; bound to `.quickLookPreview`.
    var quickLookURL: URL?
    /// Bytes moved to the Trash since the scan started; they stay allocated until the Trash is emptied.
    private(set) var trashedBytes: Int64 = 0
    /// Re-checked on app activation.
    var fullDiskAccessGranted = FullDiskAccess.isGranted()
    var fullDiskAccessBannerDismissed = false
    /// Set when a finished scan contains a directory that could not be listed.
    private(set) var hasUnreadableDirectories = false
    @ObservationIgnored var trasher: any Trasher = SystemTrasher()

    @ObservationIgnored private var history = NavigationHistory<FileNode>()
    @ObservationIgnored private var scanner: DiskScanner?
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    /// Identifies the current scan; a consuming task whose token no longer matches must not touch state.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var rootURL: URL?

    private static let revisionInterval: Duration = .milliseconds(200)

    var canGoBack: Bool { history.canGoBack }
    var canGoForward: Bool { history.canGoForward }
    var showsFullDiskAccessBanner: Bool {
        guard let root, !fullDiskAccessGranted, !fullDiskAccessBannerDismissed else { return false }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let insideHome = root.name == home || root.name.hasPrefix(home + "/")
        return !insideHome || hasUnreadableDirectories
    }

    var canGoUp: Bool { zoomNode?.parent != nil }

    /// root ... zoomNode
    var breadcrumb: [FileNode] {
        var chain: [FileNode] = []
        var node = zoomNode
        while let current = node {
            chain.append(current)
            node = current.parent
        }
        return chain.reversed()
    }

    func startScan(_ url: URL) {
        cancelRunningScan()
        generation += 1
        let token = generation

        let builder = ScanTreeBuilder(rootPath: url.path)
        let scanner = DiskScanner(root: url)
        self.scanner = scanner
        rootURL = url
        root = builder.root
        zoomNode = builder.root
        selection = nil
        hovered = nil
        history.reset()
        history.visit(builder.root)
        progress = ScanProgress()
        volumeFreeBytes = nil
        volumeTotalBytes = nil
        hasUnreadableDirectories = false
        trashedBytes = 0
        quickLookURL = nil
        scanState = .scanning
        treeRevision += 1

        scanTask = Task { [weak self] in
            let capacity = await Task.detached { Self.volumeCapacity(of: url) }.value
            var lastBump = ContinuousClock.now
            for await batch in scanner.listings() {
                guard let self, self.generation == token, !Task.isCancelled else { return }
                builder.apply(batch)
                self.progress = builder.progress
                if ContinuousClock.now - lastBump >= Self.revisionInterval {
                    lastBump = .now
                    self.treeRevision += 1
                }
            }
            guard let self, self.generation == token, !Task.isCancelled else { return }
            self.progress = builder.progress
            self.volumeFreeBytes = capacity.free
            self.volumeTotalBytes = capacity.total
            self.hasUnreadableDirectories = Self.containsUnreadable(builder.root)
            self.treeRevision += 1
            self.scanState = .finished
            self.scanTask = nil
            self.scanner = nil
        }
    }

    func stopScan() {
        guard scanState == .scanning else { return }
        cancelRunningScan()
        scanState = .cancelled
        treeRevision += 1
    }

    func rescan() {
        guard let rootURL else { return }
        startScan(rootURL)
    }

    func zoom(to node: FileNode) {
        guard node.isDirectory, node !== zoomNode else { return }
        history.visit(node)
        zoomNode = node
    }

    func goBack() {
        while let node = history.goBack() {
            if isLive(node) { zoomNode = node; return }
        }
    }

    func goForward() {
        while let node = history.goForward() {
            if isLive(node) { zoomNode = node; return }
        }
    }

    /// Whether `node` is still part of the current tree (history can hold trashed directories).
    func isLive(_ node: FileNode) -> Bool {
        guard let root else { return false }
        return node.isDescendant(of: root)
    }

    /// Moves the node's file or folder to the Trash and removes it from the tree. The scan root is never trashed,
    /// nor anything while a scan is still filling the tree. On failure sets `lastError` and changes nothing else.
    func trash(_ node: FileNode) {
        guard let root, node !== root, isLive(node), node.path.hasPrefix("/"), scanState != .scanning else { return }
        do {
            try trasher.trash(node.url)
        } catch {
            lastError = "Couldn\u{2019}t move \u{201C}\(node.name)\u{201D} to the Trash. \(error.localizedDescription)"
            return
        }
        let parent = node.parent
        let size = node.size
        if let zoom = zoomNode, zoom.isDescendant(of: node), let parent {
            history.visit(parent)
            zoomNode = parent
        }
        if let selected = selection, selected.isDescendant(of: node) { selection = nil }
        if let over = hovered, over.isDescendant(of: node) { hovered = nil }
        if let target = contextMenuTarget, target.isDescendant(of: node) { contextMenuTarget = nil }
        node.removeFromParent()
        trashedBytes += size
        treeRevision += 1
        refreshVolumeCapacity()
    }

    func goUp() {
        if let parent = zoomNode?.parent { zoom(to: parent) }
    }

    /// Re-reads free space off the main thread; ignored if a new scan started meanwhile.
    private func refreshVolumeCapacity() {
        guard let url = rootURL else { return }
        let token = generation
        Task { [weak self] in
            let capacity = await Task.detached { Self.volumeCapacity(of: url) }.value
            guard let self, self.generation == token, self.volumeTotalBytes != nil else { return }
            self.volumeFreeBytes = capacity.free
        }
    }

    private static func containsUnreadable(_ root: FileNode) -> Bool {
        var stack = [root]
        while let node = stack.popLast() {
            if node.isUnreadable { return true }
            stack.append(contentsOf: node.children.lazy.filter(\.isDirectory))
        }
        return false
    }

    private func cancelRunningScan() {
        scanTask?.cancel()
        scanTask = nil
        scanner?.cancel()
        scanner = nil
    }

    private nonisolated static func volumeCapacity(of url: URL) -> (free: Int64?, total: Int64?) {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey,
                                                       .volumeTotalCapacityKey])
        return (values?.volumeAvailableCapacityForImportantUsage,
                values?.volumeTotalCapacity.map(Int64.init))
    }
}
