import AppKit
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

    /// Toggles the preview: dismisses it if showing, otherwise previews a live node.
    static func quickLook(_ node: FileNode, model: AppModel) {
        if model.quickLookURL != nil {
            model.quickLookURL = nil
        } else if model.isLive(node) {
            model.quickLookURL = node.url
        }
    }

    static func copyPath(_ node: FileNode) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(node.path, forType: .string)
    }

    /// Title and informative text of the trash confirmation. After a stopped scan the size is a lower bound.
    nonisolated static func trashConfirmationText(name: String, sizeText: String, path: String,
                                                  scanState: ScanState) -> (title: String, message: String) {
        var message = "\(sizeText) in \(path). You can restore it from the Trash."
        if scanState == .cancelled {
            message += " The scan was stopped early, so the real size may be larger."
        }
        return ("Move \u{201C}\(name)\u{201D} to the Trash?", message)
    }

    /// The only route from the UI to `AppModel.trash`: asks first, names the item and size.
    static func confirmAndTrash(_ node: FileNode, model: AppModel) {
        guard node !== model.root, model.isLive(node), model.scanState != .scanning else { return }
        let text = trashConfirmationText(name: node.name, sizeText: formatBytes(node.size), path: node.path,
                                         scanState: model.scanState)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = text.title
        alert.informativeText = text.message
        let trashButton = alert.addButton(withTitle: "Move to Trash")
        trashButton.hasDestructiveAction = true
        trashButton.keyEquivalent = ""
        let cancel = alert.addButton(withTitle: "Cancel")
        cancel.keyEquivalent = "\r"
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        model.trash(node)
    }
}
