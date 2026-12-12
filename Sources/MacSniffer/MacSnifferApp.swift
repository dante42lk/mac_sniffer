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
    @AppStorage(Localization.choiceKey) private var language = "system"
    @AppStorage("Appearance") private var appearance = "system"
    @AppStorage(Updater.channelKey) private var channel = Updater.defaultChannel
    private let updates = UpdateController.shared

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
                // A new identity rebuilds every view, so all text is drawn again in the chosen language.
                .id(language)
                .onChange(of: appearance, initial: true) { _, choice in NSApp.appearance = Self.appearance(choice) }
        }
        .commands {
            CommandGroup(after: .appInfo) {
                // Like the Windows toolbar's Updates menu. Picking a channel checks it right away.
                Menu(T("Updates")) {
                    Button(updates.status ?? T("Check for Updates\u{2026}")) { updates.check(candidates: channel == "candidate") }
                        .disabled(updates.status != nil)
                    Picker(T("Updates"), selection: Binding(get: { channel }, set: { choice in
                        channel = choice
                        updates.check(candidates: choice == "candidate")
                    })) {
                        Text(T("Latest Release")).tag("latest")
                        Text(T("Release Candidates")).tag("candidate")
                    }
                    .pickerStyle(.inline).labelsHidden().disabled(updates.status != nil)
                    Link(T("Open Releases Page"), destination: URL(string: Updater.releasesPage)!)
                }
            }
            CommandGroup(after: .newItem) {
                Button(T("Choose Folder\u{2026}")) { chooseFolder(model) }
                    .keyboardShortcut("o", modifiers: .command)
                Menu(T("Scan Volume")) {
                    ForEach(VolumeList.shared.entries) { volume in
                        Button(volume.title) { model.startScan(volume.scanURL) }
                    }
                }
                Button(T("Rescan")) { model.rescan() }
                    .keyboardShortcut("r", modifiers: .command).disabled(model.root == nil)
            }
            CommandGroup(after: .toolbar) {
                Button(T("Back")) { model.goBack() }
                    .keyboardShortcut("[", modifiers: .command).disabled(!model.canGoBack)
                Button(T("Forward")) { model.goForward() }
                    .keyboardShortcut("]", modifiers: .command).disabled(!model.canGoForward)
                Button(T("Up")) { model.goUp() }
                    .keyboardShortcut(.upArrow, modifiers: .command).disabled(!model.canGoUp)
                Divider()
                Button(T("Less Detail")) { model.showLessDetail() }
                    .keyboardShortcut("-", modifiers: .command).disabled(!model.canShowLessDetail)
                Button(T("More Detail")) { model.showMoreDetail() }
                    .keyboardShortcut("=", modifiers: .command).disabled(!model.canShowMoreDetail)
                Divider()
                // Like the Windows toolbar's Appearance and Language menus.
                Picker(T("Appearance"), selection: $appearance) {
                    Text(T("Use System Setting")).tag("system")
                    Text(T("Light")).tag("light")
                    Text(T("Dark")).tag("dark")
                }
                // The choice is applied before the stored value changes, so the rebuilt views already use it.
                Picker(T("Language"), selection: Binding(get: { language }, set: { choice in
                    Localization.choose(choice)
                    language = choice
                })) {
                    Text(T("System Language")).tag("system")
                    Text("English").tag("en")
                    Text("Русский").tag("ru")
                }
            }
            SelectionCommands(model: model)
        }
    }
}

extension MacSnifferApp {
    /// The app-wide appearance for a View > Appearance choice; nil follows the system.
    static func appearance(_ choice: String) -> NSAppearance? {
        switch choice {
        case "light": NSAppearance(named: .aqua)
        case "dark": NSAppearance(named: .darkAqua)
        default: nil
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
            Button(T("Move to Trash\u{2026}")) {
                if let node = model.selection { FileActions.confirmAndTrash(node, model: model) }
            }
            .keyboardShortcut(.delete, modifiers: .command)
            .disabled(treemapFocused != true || !model.canTrashSelection)
            Button(T("Quick Look")) {
                if let node = model.selection { FileActions.quickLook(node, model: model) }
            }
            .keyboardShortcut("y", modifiers: .command)
            .disabled(model.selection.map { !model.isLive($0) } ?? true)
            // Finder's Copy as Pathname shortcut; Ctrl+C on the Windows map.
            Button(T("Copy Path")) {
                if let node = model.selection { FileActions.copyPath(node) }
            }
            .keyboardShortcut("c", modifiers: [.command, .option])
            .disabled(model.selection.map { !model.isLive($0) } ?? true)
        }
    }
}
