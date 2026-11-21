import Foundation
import Observation
import SnifferCore

enum ScanState: Equatable { case idle, scanning, finished, cancelled }

enum FullDiskAccessBannerKind: Equatable {
    /// Access not granted and the scan is likely to miss folders.
    case needsAccess
    /// Access was granted after a scan that could not read some folders.
    case rescanNeeded
}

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
    /// How many folder levels the map draws below the zoomed folder; deeper folders are solid blocks.
    nonisolated static let defaultDetailLevel = 2
    static let detailLevels = 1...8
    var detailLevel = AppModel.defaultDetailLevel
    var canShowLessDetail: Bool { detailLevel > Self.detailLevels.lowerBound }
    var canShowMoreDetail: Bool { detailLevel < Self.detailLevels.upperBound }
    func showLessDetail() { if canShowLessDetail { detailLevel -= 1 } }
    func showMoreDetail() { if canShowMoreDetail { detailLevel += 1 } }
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
    /// Set when access is granted after a scan that had unreadable folders; cleared by the next scan.
    private(set) var fullDiskAccessRescanNeeded = false
    /// Access was granted while the current scan was running; checked when it finishes or is stopped.
    @ObservationIgnored private var fullDiskAccessGrantedDuringScan = false
    /// Directories of the current scan that could not be listed.
    private(set) var unreadableCount = 0
    @ObservationIgnored var trasher: any Trasher = SystemTrasher()

    @ObservationIgnored private var history = NavigationHistory<FileNode>()
    @ObservationIgnored private var scanner: DiskScanner?
    @ObservationIgnored private var builder: ScanTreeBuilder?
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    /// Identifies the current scan; a consuming task whose token no longer matches must not touch state.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var rootURL: URL?

    /// How often the map and the status bar are refreshed while a scan is running.
    private static let revisionInterval: Duration = .milliseconds(400)

    var canGoBack: Bool { history.canGoBack }
    var canGoForward: Bool { history.canGoForward }
    var fullDiskAccessBanner: FullDiskAccessBannerKind? {
        guard let root, !fullDiskAccessBannerDismissed else { return nil }
        if fullDiskAccessRescanNeeded { return .rescanNeeded }
        guard !fullDiskAccessGranted else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let insideHome = root.name == home || root.name.hasPrefix(home + "/")
        return !insideHome || unreadableCount > 0 ? .needsAccess : nil
    }

    /// The selection can be moved to the Trash: live, not the scan root, and no scan running.
    var canTrashSelection: Bool {
        guard let selection, let root else { return false }
        return selection !== root && isLive(selection) && scanState != .scanning
    }

    /// Records the latest Full Disk Access probe. A grant after a scan that could not read some folders
    /// turns the banner into a rescan prompt.
    func updateFullDiskAccess(granted: Bool) {
        if granted, !fullDiskAccessGranted, root != nil {
            if scanState == .scanning {
                fullDiskAccessGrantedDuringScan = true
            } else {
                offerRescanIfUnreadable()
            }
        }
        fullDiskAccessGranted = granted
    }

    /// Called once access is known to be granted after (or during) the current scan.
    private func offerRescanIfUnreadable() {
        guard unreadableCount > 0 else { return }
        fullDiskAccessRescanNeeded = true
        fullDiskAccessBannerDismissed = false
    }

    /// End of a scan (finished or stopped): a grant that arrived meanwhile may now call for a rescan.
    private func scanEnded() {
        if fullDiskAccessGrantedDuringScan {
            fullDiskAccessGrantedDuringScan = false
            offerRescanIfUnreadable()
        }
    }

    /// Re-resolves the node under the pointer after the cells changed (or the pointer moved).
    /// `point` nil means the pointer is outside the view: hover and context-menu target are left alone.
    func resolvePointerTarget(cells: [TreemapCell], at point: CGPoint?) {
        guard let point else { return }
        let node = TreemapLayout.hitTest(cells, at: point)?.node
        if hovered !== node { hovered = node }
        if contextMenuTarget !== node { contextMenuTarget = node }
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
        self.builder = builder
        rootURL = url
        root = builder.root
        zoomNode = builder.root
        selection = nil
        hovered = nil
        contextMenuTarget = nil
        history.reset()
        history.visit(builder.root)
        progress = ScanProgress()
        volumeFreeBytes = nil
        volumeTotalBytes = nil
        unreadableCount = 0
        fullDiskAccessRescanNeeded = false
        fullDiskAccessGrantedDuringScan = false
        trashedBytes = 0
        quickLookURL = nil
        scanState = .scanning
        treeRevision += 1

        scanTask = Task { [weak self] in
            let capacity = await Task.detached { Self.volumeCapacity(of: url) }.value
            // Shown as soon as known, also if the scan is stopped meanwhile.
            if let self, self.generation == token {
                self.volumeFreeBytes = capacity.free
                self.volumeTotalBytes = capacity.total
            }
            var lastBump = ContinuousClock.now
            for await batch in scanner.listings() {
                guard let self, self.generation == token, !Task.isCancelled else { return }
                builder.apply(batch)
                // Batches arrive ~20 times a second; redrawing the map and status text that often only burns CPU.
                if ContinuousClock.now - lastBump >= Self.revisionInterval {
                    lastBump = .now
                    self.progress = builder.progress
                    if self.unreadableCount != builder.unreadableCount { self.unreadableCount = builder.unreadableCount }
                    self.treeRevision += 1
                }
            }
            guard let self, self.generation == token, !Task.isCancelled else { return }
            self.progress = builder.progress
            self.unreadableCount = builder.unreadableCount
            self.treeRevision += 1
            self.scanState = .finished
            self.scanEnded()
            self.scanTask = nil
            self.scanner = nil
            self.builder = nil
        }
    }

    func stopScan() {
        guard scanState == .scanning else { return }
        let builder = self.builder
        cancelRunningScan()
        if let builder {
            // Nothing is applied after cancellation, so this matches the tree on the map.
            progress = builder.progress
            unreadableCount = builder.unreadableCount
        }
        scanState = .cancelled
        scanEnded()
        treeRevision += 1
    }

    func rescan() {
        guard let rootURL else { return }
        startScan(rootURL)
    }

    func zoom(to node: FileNode) {
        guard node.isDirectory, node !== zoomNode else { return }
        history.visit(node)
        setZoomNode(node)
    }

    func goBack() {
        while let node = history.goBack() {
            if isLive(node) { setZoomNode(node); return }
        }
    }

    func goForward() {
        while let node = history.goForward() {
            if isLive(node) { setZoomNode(node); return }
        }
    }

    /// The selection never outlives navigation away from it.
    private func setZoomNode(_ node: FileNode) {
        zoomNode = node
        if let selected = selection, !selected.isDescendant(of: node) { selection = nil }
    }

    /// Whether `node` is still part of the current tree (history can hold trashed directories).
    func isLive(_ node: FileNode) -> Bool {
        guard let root else { return false }
        return node.isDescendant(of: root)
    }

    /// Moves the node's file or folder to the Trash and removes it from the tree. The scan root is never trashed,
    /// nor anything while a scan is still filling the tree. If the item is already gone from disk, the node is
    /// removed as a ghost and `lastError` says so. On any other failure sets `lastError` and changes nothing else.
    func trash(_ node: FileNode) {
        guard let root, node !== root, isLive(node), node.path.hasPrefix("/"), scanState != .scanning else { return }
        do {
            try trasher.trash(node.url)
        } catch {
            if Self.isNoSuchFile(error) {
                removeFromTree(node)
                lastError = "\u{201C}\(node.name)\u{201D} no longer exists on disk. It was removed from the map."
            } else {
                lastError = "Couldn\u{2019}t move \u{201C}\(node.name)\u{201D} to the Trash. \(error.localizedDescription)"
            }
            return
        }
        let size = node.size
        removeFromTree(node)
        trashedBytes += size
        refreshVolumeCapacity()
    }

    private func removeFromTree(_ node: FileNode) {
        if let zoom = zoomNode, zoom.isDescendant(of: node), let parent = node.parent {
            history.visit(parent)
            zoomNode = parent
        }
        if let selected = selection, selected.isDescendant(of: node) { selection = nil }
        if let over = hovered, over.isDescendant(of: node) { hovered = nil }
        if let target = contextMenuTarget, target.isDescendant(of: node) { contextMenuTarget = nil }
        if let previewed = quickLookURL?.standardizedFileURL.path {
            let path = node.path
            if previewed == path || previewed.hasPrefix(path + "/") { quickLookURL = nil }
        }
        node.removeFromParent()
        treeRevision += 1
    }

    private static func isNoSuchFile(_ error: any Error) -> Bool {
        let error = error as NSError
        return error.domain == NSCocoaErrorDomain
            && (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError)
    }

    func goUp() {
        if let parent = zoomNode?.parent { zoom(to: parent) }
    }

    /// Re-reads free space off the main thread; ignored if a new scan started meanwhile.
    /// Re-reads the scanned volume's free space off the main thread; called once a second by the window.
    func refreshVolumeCapacity() {
        guard let url = rootURL else { return }
        let token = generation
        Task { [weak self] in
            let capacity = await Task.detached { Self.volumeCapacity(of: url) }.value
            guard let self, self.generation == token, self.volumeTotalBytes != nil else { return }
            if self.volumeFreeBytes != capacity.free { self.volumeFreeBytes = capacity.free }
        }
    }

    private func cancelRunningScan() {
        scanTask?.cancel()
        scanTask = nil
        scanner?.cancel()
        scanner = nil
        builder = nil
    }

    private nonisolated static func volumeCapacity(of url: URL) -> (free: Int64?, total: Int64?) {
        // A URL caches its resource values, so re-reading through the same URL returns the first answer
        // forever. Ask through a fresh URL with an empty cache every time.
        var fresh = URL(fileURLWithPath: url.path)
        fresh.removeAllCachedResourceValues()
        let values = try? fresh.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey,
                                                       .volumeTotalCapacityKey])
        return (values?.volumeAvailableCapacityForImportantUsage,
                values?.volumeTotalCapacity.map(Int64.init))
    }
}
