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
    /// Folders on the path to the directory most recently listed by a running scan (updated on the throttle
    /// ticks); empty when no scan is running.
    private(set) var activeBranch: Set<ObjectIdentifier> = []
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
    /// The watcher overflowed or could not start: the map no longer follows changes on disk.
    private(set) var liveUpdatesStopped = false
    /// Off in tests that feed `applyWatcherEvent` directly.
    @ObservationIgnored var watchesFileSystem = true
    /// Live changes bump `treeRevision` at most this often (a trailing bump shows the last change), so background
    /// churn doesn't redraw the map every second. Zero bumps at once (tests).
    @ObservationIgnored var liveRevisionInterval: Duration = .seconds(3)
    @ObservationIgnored private var lastLiveBump: ContinuousClock.Instant?
    @ObservationIgnored private var pendingLiveBump: Task<Void, Never>?
    /// A watcher is running on the current root.
    var isFollowingChanges: Bool { watcher != nil }
    @ObservationIgnored var trasher: any Trasher = SystemTrasher()

    @ObservationIgnored private var history = NavigationHistory<FileNode>()
    /// Path below the root of the folder that was zoomed when a rescan began; nil once the user navigates.
    @ObservationIgnored private(set) var pendingZoomRestore: [String]?
    @ObservationIgnored private var scanner: DiskScanner?
    @ObservationIgnored private var builder: ScanTreeBuilder?
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    /// Identifies the current scan; a consuming task whose token no longer matches must not touch state.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var rootURL: URL?
    /// Follows the finished scan's root; its deinit stops the stream when the model goes away.
    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private var watchTask: Task<Void, Never>?
    /// Reconciles change batches with the tree; set when a scan finishes.
    @ObservationIgnored private var treeChanges: TreeChanges?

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

    private var launchScanHandled = false

    /// Starts the scan named on the command line, once per launch.
    func startLaunchScanIfNeeded(arguments: [String]) {
        guard !launchScanHandled else { return }
        launchScanHandled = true
        if let url = LaunchArguments.scanPath(from: arguments) { startScan(url) }
    }

    func startScan(_ url: URL) {
        cancelRunningScan()
        stopWatching()
        pendingZoomRestore = nil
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
        activeBranch = []
        volumeFreeBytes = nil
        volumeTotalBytes = nil
        unreadableCount = 0
        fullDiskAccessRescanNeeded = false
        fullDiskAccessGrantedDuringScan = false
        trashedBytes = 0
        quickLookURL = nil
        liveUpdatesStopped = false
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
                    self.activeBranch = activeBranchIdentities(root: builder.root, path: builder.progress.currentPath)
                    if self.unreadableCount != builder.unreadableCount { self.unreadableCount = builder.unreadableCount }
                    self.restoreZoomIfPending()
                    self.treeRevision += 1
                }
            }
            guard let self, self.generation == token, !Task.isCancelled else { return }
            self.restoreZoomIfPending()
            self.pendingZoomRestore = nil
            self.progress = builder.progress
            self.activeBranch = []
            self.unreadableCount = builder.unreadableCount
            self.treeRevision += 1
            self.scanState = .finished
            self.scanEnded()
            self.startWatching(root: builder.root, scanner: scanner, token: token)
            self.scanTask = nil
            self.scanner = nil
            self.builder = nil
        }
    }

    func stopScan() {
        guard scanState == .scanning else { return }
        let builder = self.builder
        pendingZoomRestore = nil
        cancelRunningScan()
        stopWatching()
        if let builder {
            // Nothing is applied after cancellation, so this matches the tree on the map.
            progress = builder.progress
            unreadableCount = builder.unreadableCount
        }
        activeBranch = []
        scanState = .cancelled
        scanEnded()
        treeRevision += 1
    }

    func rescan() {
        guard let rootURL else { return }
        // A restore still pending (rescan during a rescan) keeps its full target.
        let path = pendingZoomRestore ?? breadcrumb.dropFirst().map(\.name)
        startScan(rootURL)
        pendingZoomRestore = path.isEmpty ? nil : path
    }

    /// Zooms to the deepest existing folder along the path recorded by `rescan()`, without touching history.
    private func restoreZoomIfPending() {
        guard let path = pendingZoomRestore, let root else { return }
        var target = root
        for name in path {
            guard let next = target.children.first(where: { $0.name == name && $0.isDirectory }) else { break }
            target = next
        }
        if target !== zoomNode { setZoomNode(target) }
    }

    func zoom(to node: FileNode) {
        pendingZoomRestore = nil
        guard node.isDirectory, node !== zoomNode else { return }
        history.visit(node)
        setZoomNode(node)
    }

    func goBack() {
        pendingZoomRestore = nil
        while let node = history.goBack() {
            // A live removal can leave the current zoom folder off its history entry; skip that repeat too.
            if isLive(node), node !== zoomNode { setZoomNode(node); return }
        }
    }

    func goForward() {
        pendingZoomRestore = nil
        while let node = history.goForward() {
            // A live removal can leave the current zoom folder off its history entry; skip that repeat too.
            if isLive(node), node !== zoomNode { setZoomNode(node); return }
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
        var st = stat()
        let statted = lstat(node.path, &st) == 0
        // Only a path that is gone is left to the trasher (ghost handling); any other stat failure is unverifiable.
        if statted ? Self.changedSinceScan(node, st) : errno != ENOENT {
            lastError = F("\u{201C}{0}\u{201D} changed since the scan; rescan first.", node.name)
            return
        }
        do {
            try trasher.trash(node.url)
        } catch {
            if Self.isNoSuchFile(error) {
                removeFromTree(node)
                lastError = F("\u{201C}{0}\u{201D} no longer exists on disk. It was removed from the map.", node.name)
            } else {
                lastError = F("Couldn\u{2019}t move \u{201C}{0}\u{201D} to the Trash. {1}", node.name, error.localizedDescription)
            }
            return
        }
        let size = node.size
        removeFromTree(node)
        trashedBytes += size
        refreshVolumeCapacity()
    }

    /// `recordsHistory` false (live removals): a removed zoom folder falls back to its parent without a
    /// history entry. `bumpsRevision` false lets a batch bump `treeRevision` once.
    private func removeFromTree(_ node: FileNode, recordsHistory: Bool = true, bumpsRevision: Bool = true) {
        removeFromTree([node], recordsHistory: recordsHistory, bumpsRevision: bumpsRevision)
    }

    private func removeFromTree(_ nodes: [FileNode], recordsHistory: Bool = true, bumpsRevision: Bool = true) {
        // Clears every reference first, while the tree is still whole, then detaches all nodes in one pass.
        for node in nodes { releaseReferences(to: node, recordsHistory: recordsHistory) }
        FileNode.removeFromParents(nodes)
        if let root, unreadableCount != root.unreadableCount { unreadableCount = root.unreadableCount }
        if bumpsRevision { treeRevision += 1 }
    }

    private func releaseReferences(to node: FileNode, recordsHistory: Bool) {
        if let zoom = zoomNode, zoom.isDescendant(of: node), let parent = node.parent {
            if recordsHistory { history.visit(parent) }
            zoomNode = parent
        }
        if let selected = selection, selected.isDescendant(of: node) { selection = nil }
        if let over = hovered, over.isDescendant(of: node) { hovered = nil }
        if let target = contextMenuTarget, target.isDescendant(of: node) { contextMenuTarget = nil }
        if let previewed = quickLookURL?.standardizedFileURL.path {
            let path = node.path
            if previewed == path || previewed.hasPrefix(path + "/") { quickLookURL = nil }
        }
    }

    // MARK: - Live changes

    /// Starts following the root of a scan that finished normally.
    private func startWatching(root: FileNode, scanner: DiskScanner, token: Int) {
        let excluded = scanner.excludedPaths
        treeChanges = TreeChanges(root: root, ignoredPaths: excluded, knownHardLinks: scanner.seenHardLinks(),
                                  allowedDevices: Set(scanner.allowedDevices))
        guard watchesFileSystem else { return }
        guard let watcher = FolderWatcher(rootPath: root.name, ignoredPaths: excluded) else {
            liveUpdatesStopped = true
            return
        }
        self.watcher = watcher
        let events = watcher.events
        // Batches are applied one at a time, so a batch never races a sub-scan started by the previous one.
        watchTask = Task { [weak self] in
            for await event in events {
                guard let self, self.generation == token, !Task.isCancelled else { return }
                await self.applyWatcherEvent(event)
            }
        }
    }

    private func stopWatching() {
        watchTask?.cancel()
        watchTask = nil
        watcher?.stop()
        watcher = nil
        treeChanges = nil
        pendingLiveBump?.cancel()
        pendingLiveBump = nil
        lastLiveBump = nil
    }

    /// Applies one watcher event: removals, renames, resizes and added files at once, then sub-scans added folders
    /// and attaches them. Requests a coalesced `treeRevision` bump after the immediate changes and another after
    /// the attached folders, each only if something was applied. Results of a superseded scan are dropped.
    func applyWatcherEvent(_ event: WatcherEvent) async {
        guard scanState == .finished, let root, let changes = treeChanges, changes.root === root else { return }
        let token = generation
        let paths: [String]
        switch event {
        case .overflow:
            let hadPendingBump = pendingLiveBump != nil
            liveUpdatesStopped = true
            stopWatching()
            if hadPendingBump { bumpLiveRevision() }
            return
        case .changed(let changed):
            paths = changed
        }

        var applied = false
        var folders: [(parent: FileNode, path: String)] = []
        let plan = changes.plan(for: paths)
        // Removals first and together: a remove never depends on an addition, and a later rename or addition
        // must not see a name that is about to go.
        var removals: [FileNode] = []
        for case .remove(let node) in plan where node !== root && isLive(node) { removals.append(node) }
        if !removals.isEmpty {
            removeFromTree(removals, recordsHistory: false, bumpsRevision: false)
            applied = true
        }
        for change in plan {
            switch change {
            case .remove:
                continue
            case .rename(let node, let name):
                guard isLive(node), let parent = node.parent, !Self.hasChild(parent, named: name) else { continue }
                node.rename(to: name)
                applied = true
            case .resize(let node, let size, let times):
                guard isLive(node) else { continue }
                node.setSize(size)
                node.created = times.created
                node.modified = times.modified
                node.accessed = times.accessed
                applied = true
            case .addFile(let parent, let entry):
                // The plan saw no such child just now, and nothing in this loop adds one with that name.
                guard isLive(parent) else { continue }
                let file = FileNode(name: entry.name, isDirectory: false, size: entry.size)
                file.created = entry.created
                file.modified = entry.modified
                file.accessed = entry.accessed
                file.device = entry.device
                file.fileID = entry.fileID
                parent.addChild(file)
                applied = true
            case .addFolder(let parent, let path):
                folders.append((parent, path))
            }
        }
        // Show what is already applied before the sub-scans, which can take a while.
        if applied { liveTreeChanged() }
        guard !folders.isEmpty else { return }
        applied = false
        var options = ScanOptions()
        options.excludedPaths = changes.ignoredPaths
        options.excludesTrash = false // Already in the ignored set.
        for (parent, path) in folders {
            options.knownHardLinks = changes.knownHardLinks
            let scanner = DiskScanner(root: URL(fileURLWithPath: path), options: options)
            let builder = ScanTreeBuilder(subtreeRootPath: path)
            await withTaskCancellationHandler {
                for await batch in scanner.listings() { builder.apply(batch) }
            } onCancel: {
                scanner.cancel()
            }
            guard generation == token, !Task.isCancelled else { return }
            var st = stat()
            guard isLive(parent), !Self.hasChild(parent, named: builder.root.name),
                  lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { continue }
            parent.addChild(builder.root)
            changes.knownHardLinks.formUnion(scanner.seenHardLinks())
            applied = true
        }
        if applied { liveTreeChanged() }
    }

    /// Bumps now, or schedules one trailing bump when the last one was less than `liveRevisionInterval` ago.
    private func liveTreeChanged() {
        guard pendingLiveBump == nil else { return }
        let now = ContinuousClock.now
        guard let last = lastLiveBump, now - last < liveRevisionInterval else {
            bumpLiveRevision()
            return
        }
        let token = generation
        let due = last + liveRevisionInterval
        pendingLiveBump = Task { [weak self] in
            try? await Task.sleep(until: due, clock: .continuous)
            guard let self, self.generation == token, !Task.isCancelled else { return }
            self.pendingLiveBump = nil
            self.bumpLiveRevision()
        }
    }

    private func bumpLiveRevision() {
        lastLiveBump = .now
        if let root, unreadableCount != root.unreadableCount { unreadableCount = root.unreadableCount }
        treeRevision += 1
    }

    /// The path now names a different file than the node: other device or inode (where the node knows them) or
    /// another type (a folder replaced by a symlink, a file by a folder).
    private static func changedSinceScan(_ node: FileNode, _ st: stat) -> Bool {
        let isDirectory = (st.st_mode & S_IFMT) == S_IFDIR
        if isDirectory != node.isDirectory { return true }
        if node.device != 0, node.device != st.st_dev { return true }
        if node.fileID != 0, node.fileID != UInt64(st.st_ino) { return true }
        return false
    }

    private static func hasChild(_ node: FileNode, named name: String) -> Bool {
        node.children.contains { $0.name == name }
    }

    private static func isNoSuchFile(_ error: any Error) -> Bool {
        let error = error as NSError
        return error.domain == NSCocoaErrorDomain
            && (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError)
    }

    func goUp() {
        pendingZoomRestore = nil
        if let parent = zoomNode?.parent { zoom(to: parent) }
    }

    /// Re-reads the scanned volume's free space off the main thread; ignored if a new scan started meanwhile.
    /// Called every few seconds by the window and after a trash.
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
