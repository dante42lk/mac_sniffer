import AppKit
import SnifferCore
import SwiftUI

func formatBytes(_ bytes: Int64) -> String {
    // ByteCountFormatter always speaks the system language; a View > Language choice that differs from it
    // formats in the chosen one instead.
    guard Localization.current != Localization.detected else {
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
    return bytes.formatted(.byteCount(style: .file).locale(Localization.locale))
}

struct ContentView: View {
    @Bindable var model: AppModel
    @State private var dropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            if model.root == nil {
                EmptyStateView(model: model)
            } else {
                if let kind = model.fullDiskAccessBanner { FullDiskAccessBanner(model: model, kind: kind) }
                BreadcrumbBar(model: model)
                Divider()
                TreemapView(model: model)
                Divider()
                StatusBar(model: model)
            }
        }
        .frame(minWidth: 900, minHeight: 600)
        .task {
            // Keep the free-space readout live while files are trashed, emptied or written elsewhere.
            while !Task.isCancelled {
                model.refreshVolumeCapacity()
                // Every few seconds, like Windows: often enough after a trash, without idle churn.
                try? await Task.sleep(for: .seconds(4))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.updateFullDiskAccess(granted: FullDiskAccess.isGranted())
        }
        .alert("MacSniffer", isPresented: Binding(
            get: { model.lastError != nil }, set: { if !$0 { model.lastError = nil } })
        ) {
            Button(T("OK")) { model.lastError = nil }
        } message: {
            Text(model.lastError ?? "")
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor.opacity(0.7), lineWidth: 3)
                    .background(Color.accentColor.opacity(0.08)).padding(2).allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let target = LaunchArguments.dropTarget(from: urls) else { return false }
            model.startScan(target)
            return true
        } isTargeted: { dropTargeted = $0 }
        .task { model.startLaunchScanIfNeeded(arguments: Array(CommandLine.arguments.dropFirst())) }
        .navigationTitle(model.root.map { "MacSniffer — \($0.name)" } ?? "MacSniffer")
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button { model.goBack() } label: { Label(T("Back"), systemImage: "chevron.left") }
                    .disabled(!model.canGoBack)
                Button { model.goForward() } label: { Label(T("Forward"), systemImage: "chevron.right") }
                    .disabled(!model.canGoForward)
                Button { model.goUp() } label: { Label(T("Up"), systemImage: "arrow.up") }
                    .disabled(!model.canGoUp)
            }
            ToolbarItemGroup {
                Button { chooseFolder(model) } label: { Label(T("Choose Folder\u{2026}"), systemImage: "folder") }
                Menu {
                    ForEach(VolumeList.shared.entries) { volume in
                        Button(volume.title) { model.startScan(volume.scanURL) }
                    }
                } label: {
                    Label(T("Scan Disk"), systemImage: "internaldrive")
                } primaryAction: {
                    model.startScan(URL(fileURLWithPath: "/"))
                }
                .help(T("Scan the startup disk, or pick a volume"))
                Button { model.startScan(FileManager.default.homeDirectoryForCurrentUser) } label: {
                    Label(T("Home"), systemImage: "house")
                }
                Button { model.rescan() } label: { Label(T("Rescan"), systemImage: "arrow.clockwise") }
                    .disabled(model.root == nil)
                if model.scanState == .scanning {
                    Button { model.stopScan() } label: { Label(T("Stop"), systemImage: "stop.circle") }
                        .keyboardShortcut(.cancelAction)
                }
            }
            ToolbarItemGroup {
                Button { model.showLessDetail() } label: { Label(T("Less Detail"), systemImage: "square.grid.2x2") }
                    .disabled(!model.canShowLessDetail)
                    .help(T("Show fewer folder levels"))
                Button { model.showMoreDetail() } label: { Label(T("More Detail"), systemImage: "square.grid.3x3") }
                    .disabled(!model.canShowMoreDetail)
                    .help(T("Show more folder levels"))
            }
            // Its own item: inside a button group the field is laid out underneath the buttons.
            ToolbarItem {
                TextField(T("Filter by name"), text: $model.filterText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
            }
        }
    }
}

@MainActor
func chooseFolder(_ model: AppModel) {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.prompt = T("Scan")
    if panel.runModal() == .OK, let url = panel.url { model.startScan(url) }
}

struct FullDiskAccessBanner: View {
    let model: AppModel
    let kind: FullDiskAccessBannerKind

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.shield")
            switch kind {
            case .needsAccess:
                Text(T("Some folders can\u{2019}t be read without Full Disk Access."))
                Button(T("Open System Settings")) { FullDiskAccess.openSettings() }
            case .rescanNeeded:
                Text(T("Full Disk Access granted. Rescan to include the folders that couldn\u{2019}t be read."))
                Button(T("Rescan")) { model.rescan() }
            }
            Spacer()
            Button { model.fullDiskAccessBannerDismissed = true } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain)
                .help(T("Dismiss"))
        }
        .font(.callout)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Color.yellow.opacity(0.25))
    }
}

struct EmptyStateView: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 24) {
            Text(T("What do you want to scan?")).font(.title2)
            HStack(spacing: 20) {
                bigButton(T("Scan Disk"), "internaldrive") { model.startScan(URL(fileURLWithPath: "/")) }
                bigButton(T("Home"), "house") { model.startScan(FileManager.default.homeDirectoryForCurrentUser) }
                bigButton(T("Choose Folder\u{2026}"), "folder") { chooseFolder(model) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func bigButton(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 40))
                Text(title).font(.headline)
            }
            .frame(width: 160, height: 120)
        }
        .buttonStyle(.bordered)
        .controlSize(.extraLarge)
    }
}

struct BreadcrumbBar: View {
    let model: AppModel

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                ForEach(Array(model.breadcrumb.enumerated()), id: \.offset) { index, node in
                    if index > 0 { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary) }
                    Button(node.name) { model.zoom(to: node) }
                        .buttonStyle(.plain)
                        .foregroundStyle(node === model.zoomNode ? Color.primary : Color.accentColor)
                        .padding(.horizontal, 4)
                }
            }
            .padding(.horizontal, 8)
        }
        .frame(height: 28)
    }
}

struct StatusBar: View {
    let model: AppModel

    var body: some View {
        let _ = model.treeRevision
        HStack(spacing: 8) {
            if model.scanState == .scanning {
                // Estimated from folders listed out of those found so far, as on Windows; 100 % only when done.
                let percent = model.progress.estimatedPercent
                ProgressView(value: Double(percent), total: 100)
                    .progressViewStyle(.linear).controlSize(.small).frame(width: 80)
                    .help(T("Estimate from folders discovered so far"))
                Text("\u{2248}\(percent)%").monospacedDigit().foregroundStyle(.secondary)
                Text(F("{0} files, {1} scanned", model.progress.files.formatted(.number.locale(Localization.locale)),
                       formatBytes(model.progress.bytes)))
                    .lineLimit(1)
            } else if model.scanState == .cancelled {
                Text(F("Scan stopped \u{2014} {0} in {1}", formatBytes(model.progress.bytes), unit(model.progress.files, "file")))
            } else {
                Text(F("{0} in {1}", formatBytes(model.root?.size ?? 0), unit(model.root?.fileCount ?? 0, "file")))
            }
            // The selected item (or the zoomed folder), like the Windows summary, also while a scan fills it in.
            if let item = model.selection ?? model.zoomNode, item !== model.root {
                Text(selectionSummary(item)).lineLimit(1).truncationMode(.middle).layoutPriority(1)
            }
            if model.scanState == .scanning {
                // The folder being read gives way first when the bar is narrow.
                Text(model.progress.currentPath).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            }
            if model.unreadableCount > 0 {
                Text(model.unreadableCount == 1 && Localization.current == .english
                     ? "1 folder couldn\u{2019}t be read"
                     : F("{0} folders couldn\u{2019}t be read", model.unreadableCount.formatted(.number.locale(Localization.locale))))
                    .foregroundStyle(.secondary)
            }
            if model.liveUpdatesStopped {
                Text(T("Changes are no longer followed \u{2014} Rescan to refresh"))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if model.trashedBytes > 0 {
                Text(F("Moved to Trash: {0} \u{2014} empty the Trash to free it", formatBytes(model.trashedBytes)))
            }
            if let free = model.volumeFreeBytes, let total = model.volumeTotalBytes {
                Text(F("Free: {0} of {1}", formatBytes(free), formatBytes(total)))
            }
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .frame(height: 26)
    }

    private func selectionSummary(_ node: FileNode) -> String {
        var text = "\u{00B7}  \(node.name) \u{2014} \(formatBytes(node.size))"
        if node.isDirectory { text += " \u{00B7} " + unit(node.fileCount, "file") }
        if node.unreadableCount > 0 {
            text += ", " + F("{0} unreadable", node.unreadableCount.formatted(.number.locale(Localization.locale)))
        }
        return text
    }
}
