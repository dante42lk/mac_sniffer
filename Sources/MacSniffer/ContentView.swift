import AppKit
import SnifferCore
import SwiftUI

func formatBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

struct ContentView: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            if model.root == nil {
                EmptyStateView(model: model)
            } else {
                BreadcrumbBar(model: model)
                Divider()
                TreemapPlaceholderView(model: model)
                Divider()
                StatusBar(model: model)
            }
        }
        .frame(minWidth: 900, minHeight: 600)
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
                Button { model.startScan(URL(fileURLWithPath: "/")) } label: {
                    Label("Scan Disk", systemImage: "internaldrive")
                }
                Button { model.startScan(FileManager.default.homeDirectoryForCurrentUser) } label: {
                    Label("Home", systemImage: "house")
                }
                Button { model.rescan() } label: { Label("Rescan", systemImage: "arrow.clockwise") }
                    .disabled(model.root == nil)
                if model.scanState == .scanning {
                    Button { model.stopScan() } label: { Label("Stop", systemImage: "stop.circle") }
                }
                TextField("Filter by name", text: $model.filterText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
            }
        }
    }
}

@MainActor
private func chooseFolder(_ model: AppModel) {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.prompt = "Scan"
    if panel.runModal() == .OK, let url = panel.url { model.startScan(url) }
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

/// Stand-in for the treemap: lists the zoom node's children by size. Replaced by `TreemapView` in Task 5.
struct TreemapPlaceholderView: View {
    let model: AppModel
    private static let maxRows = 500

    var body: some View {
        // Reading treeRevision makes the view refresh as the (non-observable) tree grows.
        let _ = model.treeRevision
        let children = visibleChildren()
        List(children.indices, id: \.self) { index in
            let node = children[index]
            HStack {
                Image(systemName: node.isDirectory ? "folder" : "doc")
                Text(node.name).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(formatBytes(node.size)).monospacedDigit().foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { model.zoom(to: node) }
        }
    }

    private func visibleChildren() -> [FileNode] {
        guard let zoom = model.zoomNode else { return [] }
        var nodes = zoom.children
        let filter = model.filterText
        if !filter.isEmpty { nodes = nodes.filter { $0.name.localizedCaseInsensitiveContains(filter) } }
        nodes.sort { $0.size > $1.size }
        return Array(nodes.prefix(Self.maxRows))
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
            Spacer()
            if let free = model.volumeFreeBytes, let total = model.volumeTotalBytes {
                Text("Free: \(formatBytes(free)) of \(formatBytes(total))")
            }
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .frame(height: 26)
    }
}
