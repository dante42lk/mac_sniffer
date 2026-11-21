import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched unbundled (`swift run`), where the process starts as a background tool.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
}

@main
enum MacSnifferLauncher {
    @MainActor static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.first == "--snapshot" {
            SnapshotCommand.run(arguments: Array(arguments.dropFirst()))  // never returns
        }
        MacSnifferApp.main()
    }
}

struct MacSnifferApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("Choose Folder\u{2026}") { chooseFolder(model) }
                    .keyboardShortcut("o", modifiers: .command)
                Menu("Scan Volume") {
                    ForEach(VolumeList.shared.entries) { volume in
                        Button(volume.title) { model.startScan(volume.scanURL) }
                    }
                }
                Button("Rescan") { model.rescan() }
                    .keyboardShortcut("r", modifiers: .command).disabled(model.root == nil)
            }
            CommandGroup(after: .toolbar) {
                Button("Back") { model.goBack() }
                    .keyboardShortcut("[", modifiers: .command).disabled(!model.canGoBack)
                Button("Forward") { model.goForward() }
                    .keyboardShortcut("]", modifiers: .command).disabled(!model.canGoForward)
                Button("Up") { model.goUp() }
                    .keyboardShortcut(.upArrow, modifiers: .command).disabled(!model.canGoUp)
                Divider()
                Button("Less Detail") { model.showLessDetail() }
                    .keyboardShortcut("-", modifiers: .command).disabled(!model.canShowLessDetail)
                Button("More Detail") { model.showMoreDetail() }
                    .keyboardShortcut("=", modifiers: .command).disabled(!model.canShowMoreDetail)
            }
            SelectionCommands(model: model)
        }
    }
}

/// Edit-menu commands on the selected node. Move to Trash (⌘⌫) needs the map to have keyboard focus, so the
/// shortcut keeps deleting text while the Filter field is being edited.
struct SelectionCommands: Commands {
    let model: AppModel
    @FocusedValue(\.treemapFocused) private var treemapFocused

    var body: some Commands {
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Move to Trash\u{2026}") {
                if let node = model.selection { FileActions.confirmAndTrash(node, model: model) }
            }
            .keyboardShortcut(.delete, modifiers: .command)
            .disabled(treemapFocused != true || !model.canTrashSelection)
            Button("Quick Look") {
                if let node = model.selection { FileActions.quickLook(node, model: model) }
            }
            .keyboardShortcut("y", modifiers: .command)
            .disabled(model.selection.map { !model.isLive($0) } ?? true)
        }
    }
}
