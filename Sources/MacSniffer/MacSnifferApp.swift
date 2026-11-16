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
            CommandGroup(after: .toolbar) {
                Button("Back") { model.goBack() }
                    .keyboardShortcut("[", modifiers: .command).disabled(!model.canGoBack)
                Button("Forward") { model.goForward() }
                    .keyboardShortcut("]", modifiers: .command).disabled(!model.canGoForward)
                Button("Up") { model.goUp() }
                    .keyboardShortcut(.upArrow, modifiers: .command).disabled(!model.canGoUp)
            }
        }
    }
}
