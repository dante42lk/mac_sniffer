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

    /// Opens a live file with its default app, as Windows does for a double-click or Enter. Refuses anything that
    /// is no longer the regular file that was scanned.
    static func open(_ node: FileNode, model: AppModel) {
        guard !node.isDirectory, model.isLive(node) else { return }
        var st = stat()
        guard lstat(node.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG,
              node.fileID == 0 || node.fileID == UInt64(st.st_ino) else {
            model.lastError = F("\u{201C}{0}\u{201D} changed since the scan; rescan first.", node.name)
            return
        }
        if runsAsProgram(name: node.name, mode: st.st_mode) {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = F("Run \u{201C}{0}\u{201D}?", node.name)
            alert.informativeText = T("Opening this file runs it as a program or script.") + "\n\n" + node.path
            alert.addButton(withTitle: T("Run")).keyEquivalent = ""
            alert.addButton(withTitle: T("Cancel")).keyEquivalent = "\r"
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        NSWorkspace.shared.open(node.url)
    }

    /// True when the default app runs the file instead of showing it: Terminal runs `.command` files and
    /// extensionless executables, and installers and launchers act on open.
    nonisolated static func runsAsProgram(name: String, mode: mode_t) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        if ext.isEmpty { return mode & 0o111 != 0 }
        return ["command", "tool", "terminal", "pkg", "mpkg", "jar", "fileloc", "inetloc", "webloc",
                "workflow", "scpt", "applescript", "action", "prefpane", "mobileconfig"].contains(ext)
    }

    static func copyPath(_ node: FileNode) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(node.path, forType: .string)
    }

    /// Title and informative text of the trash confirmation. After a stopped scan the size is a lower bound.
    nonisolated static func trashConfirmationText(name: String, sizeText: String, path: String,
                                                  scanState: ScanState) -> (title: String, message: String) {
        var message = F("{0} in {1}. You can restore it from the Trash.", sizeText, path)
        if scanState == .cancelled {
            message += T(" The scan was stopped early, so the real size may be larger.")
        }
        return (F("Move \u{201C}{0}\u{201D} to the Trash?", name), message)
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
        let trashButton = alert.addButton(withTitle: T("Move to Trash"))
        trashButton.hasDestructiveAction = true
        trashButton.keyEquivalent = ""
        let cancel = alert.addButton(withTitle: T("Cancel"))
        cancel.keyEquivalent = "\r"
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        model.trash(node)
    }
}
