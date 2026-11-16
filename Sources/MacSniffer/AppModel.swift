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

    @ObservationIgnored private var history = NavigationHistory<FileNode>()
    @ObservationIgnored private var scanner: DiskScanner?
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    /// Identifies the current scan; a consuming task whose token no longer matches must not touch state.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var rootURL: URL?

    private static let revisionInterval: Duration = .milliseconds(200)

    var canGoBack: Bool { history.canGoBack }
    var canGoForward: Bool { history.canGoForward }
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
        if let node = history.goBack() { zoomNode = node }
    }

    func goForward() {
        if let node = history.goForward() { zoomNode = node }
    }

    func goUp() {
        if let parent = zoomNode?.parent { zoom(to: parent) }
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
