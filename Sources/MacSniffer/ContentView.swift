import AppKit
import SnifferCore
import SwiftUI

func formatBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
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
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.updateFullDiskAccess(granted: FullDiskAccess.isGranted())
        }
        .alert("Couldn\u{2019}t Move to Trash", isPresented: Binding(
            get: { model.lastError != nil }, set: { if !$0 { model.lastError = nil } })
        ) {
            Button("OK") { model.lastError = nil }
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
                Button { model.goBack() } label: { Label("Back", systemImage: "chevron.left") }
                    .disabled(!model.canGoBack)
                Button { model.goForward() } label: { Label("Forward", systemImage: "chevron.right") }
                    .disabled(!model.canGoForward)
                Button { model.goUp() } label: { Label("Up", systemImage: "arrow.up") }
                    .disabled(!model.canGoUp)
            }
            ToolbarItemGroup {
                Button { chooseFolder(model) } label: { Label("Choose Folder…", systemImage: "folder") }
                Menu {
                    ForEach(VolumeList.shared.entries) { volume in
                        Button(volume.title) { model.startScan(volume.scanURL) }
                    }
                } label: {
                    Label("Scan Disk", systemImage: "internaldrive")
                } primaryAction: {
                    model.startScan(URL(fileURLWithPath: "/"))
                }
                .help("Scan the startup disk, or pick a volume")
                Button { model.startScan(FileManager.default.homeDirectoryForCurrentUser) } label: {
                    Label("Home", systemImage: "house")
                }
                Button { model.rescan() } label: { Label("Rescan", systemImage: "arrow.clockwise") }
                    .disabled(model.root == nil)
                if model.scanState == .scanning {
                    Button { model.stopScan() } label: { Label("Stop", systemImage: "stop.circle") }
                        .keyboardShortcut(.cancelAction)
                }
            }
            ToolbarItemGroup {
                Button { model.showLessDetail() } label: { Label("Less Detail", systemImage: "square.grid.2x2") }
                    .disabled(!model.canShowLessDetail)
                    .help("Show fewer folder levels")
                Button { model.showMoreDetail() } label: { Label("More Detail", systemImage: "square.grid.3x3") }
                    .disabled(!model.canShowMoreDetail)
                    .help("Show more folder levels")
            }
            // Its own item: inside a button group the field is laid out underneath the buttons.
            ToolbarItem {
                TextField("Filter by name", text: $model.filterText)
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
    panel.prompt = "Scan"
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
                Text("Some folders can\u{2019}t be read without Full Disk Access.")
                Button("Open System Settings") { FullDiskAccess.openSettings() }
            case .rescanNeeded:
                Text("Full Disk Access granted. Rescan to include the folders that couldn\u{2019}t be read.")
                Button("Rescan") { model.rescan() }
            }
            Spacer()
            Button { model.fullDiskAccessBannerDismissed = true } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain)
                .help("Dismiss")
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
            Text("What do you want to scan?").font(.title2)
            HStack(spacing: 20) {
                bigButton("Scan Disk", "internaldrive") { model.startScan(URL(fileURLWithPath: "/")) }
                bigButton("Home", "house") { model.startScan(FileManager.default.homeDirectoryForCurrentUser) }
                bigButton("Choose Folder…", "folder") { chooseFolder(model) }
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
                ProgressView().controlSize(.small)
                Text("\(model.progress.files) files, \(formatBytes(model.progress.bytes)) scanned — \(model.progress.currentPath)")
                    .lineLimit(1).truncationMode(.middle)
            } else if model.scanState == .cancelled {
                Text("Scan stopped — \(formatBytes(model.progress.bytes)) in \(model.progress.files) files")
            } else {
                Text("\(formatBytes(model.root?.size ?? 0)) in \(model.root?.fileCount ?? 0) files")
            }
            if model.unreadableCount > 0 {
                Text(model.unreadableCount == 1
                     ? "1 folder couldn\u{2019}t be read"
                     : "\(model.unreadableCount) folders couldn\u{2019}t be read")
                    .foregroundStyle(.secondary)
            }
            if model.liveUpdatesStopped {
                Text("Changes are no longer followed \u{2014} Rescan to refresh")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if model.trashedBytes > 0 {
                Text("Moved to Trash: \(formatBytes(model.trashedBytes)) \u{2014} empty the Trash to free it")
            }
            if let free = model.volumeFreeBytes, let total = model.volumeTotalBytes {
                Text("Free: \(formatBytes(free)) of \(formatBytes(total))")
            }
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .frame(height: 26)
    }
}
