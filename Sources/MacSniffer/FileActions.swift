import AppKit
import Quartz
import SnifferCore

protocol Trasher: Sendable {
    /// Moves the item to the Trash; returns its new location when the system reports one.
    @discardableResult func trash(_ url: URL) throws -> URL?
}

struct SystemTrasher: Trasher {
    @discardableResult func trash(_ url: URL) throws -> URL? {
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return result as URL?
    }
}

@MainActor
enum FileActions {
    static func reveal(_ node: FileNode) {
        NSWorkspace.shared.activateFileViewerSelecting([node.url])
    }

    static func quickLook(_ node: FileNode) {
        QuickLookCoordinator.shared.show(node.url)
    }

    static func copyPath(_ node: FileNode) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(node.path, forType: .string)
    }

    /// The only route from the UI to `AppModel.trash`: asks first, names the item and size.
    static func confirmAndTrash(_ node: FileNode, model: AppModel) {
        guard node !== model.root, model.scanState != .scanning else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Move \u{201C}\(node.name)\u{201D} to the Trash?"
        alert.informativeText = "\(formatBytes(node.size)) in \(node.path). You can restore it from the Trash."
        let trashButton = alert.addButton(withTitle: "Move to Trash")
        trashButton.hasDestructiveAction = true
        trashButton.keyEquivalent = ""
        let cancel = alert.addButton(withTitle: "Cancel")
        cancel.keyEquivalent = "\r"
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        model.trash(node)
    }
}

/// Drives the shared QLPreviewPanel for one file at a time.
@MainActor
private final class QuickLookCoordinator: NSObject, @MainActor QLPreviewPanelDataSource {
    static let shared = QuickLookCoordinator()
    private var item: NSURL?

    func show(_ url: URL) {
        item = url as NSURL
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.dataSource = self
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { item == nil ? 0 : 1 }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! { item }
}
