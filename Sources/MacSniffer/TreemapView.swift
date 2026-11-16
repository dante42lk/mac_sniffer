import AppKit
import QuickLook
import SnifferCore
import SwiftUI

// MARK: - Drawing (shared by the live view and the offscreen snapshot)

enum TreemapPalette {
    static let folder = Color(red: 0xE8 / 255, green: 0xB7 / 255, blue: 0x7A / 255)
    static let header = Color(red: 0xD9 / 255, green: 0x9A / 255, blue: 0x4E / 255)
    static let file = Color(red: 0x5B / 255, green: 0x9B / 255, blue: 0xD5 / 255)
    static let unreadable = Color(red: 0x9A / 255, green: 0x9A / 255, blue: 0x9A / 255)
    static let border = Color.black.opacity(0.45)
    static let labelDark = Color(red: 0.08, green: 0.09, blue: 0.11)
    static let background = Color(red: 0.17, green: 0.17, blue: 0.18)
}

/// Layout options of the live map and the snapshot: an unreadable, zero-size folder gets about 3 % of its
/// parent's size so it shows as a small, labelled, hatched cell instead of disappearing.
func treemapOptions() -> TreemapOptions {
    var options = TreemapOptions()
    options.unreadableFraction = 0.03
    return options
}

/// Whether a leaf cell is dimmed by the filter.
private func isDimmed(_ cell: TreemapCell, filter: String) -> Bool {
    !filter.isEmpty && !cell.showsChildren && !cell.node.name.localizedCaseInsensitiveContains(filter)
}

/// Paints background, fills, borders and labels. Depends only on the cells, size and filter.
func drawTreemapBase(_ ctx: GraphicsContext, cells: [TreemapCell], size: CGSize, filter: String) {
    ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(TreemapPalette.background))
    for cell in cells {
        let rect = cell.rect
        let node = cell.node
        var c = ctx
        if isDimmed(cell, filter: filter) { c.opacity = 0.25 }

        if cell.showsChildren {
            c.fill(Path(rect), with: .color(TreemapPalette.folder))
            let strip = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: 16)
            c.fill(Path(strip), with: .color(TreemapPalette.header))
            c.stroke(Path(CGRect(x: strip.minX, y: strip.maxY, width: strip.width, height: 0)),
                     with: .color(TreemapPalette.border), lineWidth: 0.5)
            if strip.width > 36 {
                let avail = strip.width - 8
                let titles = ["\(node.name) — \(formatBytes(node.size))", node.name]
                for title in titles {
                    // Prefer the full "name — size"; fall back to the name alone rather than clipping the size.
                    let isLast = title == titles.last
                    if let text = fitted(c, title, size: 11, weight: .semibold, color: TreemapPalette.labelDark,
                                         maxWidth: avail, middle: isLast, allowShortening: isLast) {
                        c.draw(text, at: CGPoint(x: strip.minX + 4, y: strip.midY), anchor: .leading)
                        break
                    }
                }
            }
        } else if node.isDirectory && node.isUnreadable {
            c.fill(Path(rect), with: .color(TreemapPalette.unreadable))
            var h = c
            h.clip(to: Path(rect))
            var hatch = Path()
            var x = rect.minX - rect.height
            while x < rect.maxX {
                hatch.move(to: CGPoint(x: x, y: rect.maxY))
                hatch.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
                x += 6
            }
            h.stroke(hatch, with: .color(.black.opacity(0.22)), lineWidth: 1)
        } else {
            c.fill(Path(rect), with: .color(node.isDirectory ? TreemapPalette.folder : TreemapPalette.file))
        }
        c.stroke(Path(rect.insetBy(dx: 0.25, dy: 0.25)), with: .color(TreemapPalette.border), lineWidth: 0.5)

        if !cell.showsChildren { drawLeafLabel(c, cell) }
    }
}

private func drawLeafLabel(_ ctx: GraphicsContext, _ cell: TreemapCell) {
    let rect = cell.rect
    guard rect.width >= 36, rect.height >= 22 else { return }
    let fontSize: CGFloat = rect.width >= 80 ? 11 : 10
    let maxWidth = rect.width - 8
    let twoLines = rect.height >= 34
    let name = fitted(ctx, cell.node.name, size: fontSize, weight: .medium, color: TreemapPalette.labelDark,
                      maxWidth: maxWidth, middle: true)
    let sizeText = twoLines
        ? fitted(ctx, formatBytes(cell.node.size), size: fontSize, weight: .regular,
                 color: TreemapPalette.labelDark.opacity(0.75), maxWidth: maxWidth, middle: false)
        : nil
    let lineHeight = fontSize + 3
    let total = (name != nil ? lineHeight : 0) + (sizeText != nil ? lineHeight : 0)
    var y = rect.midY - total / 2 + lineHeight / 2
    if let name { ctx.draw(name, at: CGPoint(x: rect.midX, y: y), anchor: .center); y += lineHeight }
    if let sizeText { ctx.draw(sizeText, at: CGPoint(x: rect.midX, y: y), anchor: .center) }
}

/// Resolves `string` in the given style, shortened with an ellipsis (middle or tail) to fit `maxWidth`.
private func fitted(_ ctx: GraphicsContext, _ string: String, size: CGFloat, weight: Font.Weight,
                    color: Color, maxWidth: CGFloat, middle: Bool, allowShortening: Bool = true) -> GraphicsContext.ResolvedText? {
    guard maxWidth > 10 else { return nil }
    func resolve(_ s: String) -> GraphicsContext.ResolvedText {
        ctx.resolve(Text(s).font(.system(size: size, weight: weight)).foregroundColor(color))
    }
    func width(_ t: GraphicsContext.ResolvedText) -> CGFloat {
        t.measure(in: CGSize(width: 10_000, height: 100)).width
    }
    let full = resolve(string)
    let fullWidth = width(full)
    if fullWidth <= maxWidth { return full }
    if !allowShortening { return nil }

    let chars = Array(string)
    func shortened(_ keep: Int) -> String {
        guard keep > 0 else { return "…" }
        if middle {
            let head = (keep + 1) / 2, tail = keep / 2
            return String(chars.prefix(head)) + "…" + String(chars.suffix(tail))
        }
        return String(chars.prefix(keep)) + "…"
    }
    // Start from a proportional guess, then step down until it fits.
    var keep = min(chars.count - 1, max(0, Int(Double(chars.count) * Double(maxWidth / fullWidth)) - 1))
    while keep >= 1 {
        let candidate = resolve(shortened(keep))
        if width(candidate) <= maxWidth { return candidate }
        keep -= max(1, keep / 8)
    }
    let minimal = resolve("…")
    return width(minimal) <= maxWidth ? minimal : nil
}

/// Outlines for the selected and hovered cells.
func drawTreemapOverlay(_ ctx: GraphicsContext, cells: [TreemapCell], hovered: FileNode?, selection: FileNode?,
                        accent: Color) {
    func rect(of node: FileNode?) -> CGRect? {
        guard let node else { return nil }
        return cells.last { $0.node === node }?.rect
    }
    if let r = rect(of: selection) {
        ctx.stroke(Path(r.insetBy(dx: 1, dy: 1)), with: .color(accent), lineWidth: 2)
    }
    if let r = rect(of: hovered) {
        ctx.stroke(Path(r.insetBy(dx: 1, dy: 1)), with: .color(.black.opacity(0.5)), lineWidth: 4)
        ctx.stroke(Path(r.insetBy(dx: 1, dy: 1)), with: .color(.white), lineWidth: 2)
    }
}

/// Everything in one pass; used by the snapshot.
func drawTreemap(_ ctx: GraphicsContext, cells: [TreemapCell], size: CGSize, filter: String,
                 hovered: FileNode?, selection: FileNode?, accent: Color) {
    drawTreemapBase(ctx, cells: cells, size: size, filter: filter)
    drawTreemapOverlay(ctx, cells: cells, hovered: hovered, selection: selection, accent: accent)
}

// MARK: - Live view

/// Whether the treemap has keyboard focus; menu commands that act on the selection read it.
struct TreemapFocusedKey: FocusedValueKey {
    typealias Value = Bool
}

extension FocusedValues {
    var treemapFocused: Bool? {
        get { self[TreemapFocusedKey.self] }
        set { self[TreemapFocusedKey.self] = newValue }
    }
}

/// The expensive layer: redrawn only when the layout token, size or filter changes (not on hover).
private struct TreemapBaseLayer: View, Equatable {
    let cells: [TreemapCell]
    let token: Int
    let size: CGSize
    let filter: String

    nonisolated static func == (a: Self, b: Self) -> Bool { a.token == b.token && a.size == b.size && a.filter == b.filter }

    var body: some View {
        Canvas { ctx, size in drawTreemapBase(ctx, cells: cells, size: size, filter: filter) }
    }
}

/// Cheap layer with the selection and hover outlines. Takes both as inputs so changes in the parent's body redraw it.
private struct TreemapOverlayLayer: View {
    let cells: [TreemapCell]
    let hovered: FileNode?
    let selection: FileNode?

    var body: some View {
        Canvas { ctx, _ in
            drawTreemapOverlay(ctx, cells: cells, hovered: hovered, selection: selection, accent: .accentColor)
        }
    }
}

/// Selects the hovered cell on right-click / control-click.
@MainActor private final class RightClickMonitor {
    private var token: Any?

    func start(_ handler: @escaping @MainActor () -> Void) {
        guard token == nil else { return }
        token = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { event in
            if event.type == .rightMouseDown || event.modifierFlags.contains(.control) {
                MainActor.assumeIsolated { handler() }
            }
            return event
        }
    }

    func stop() {
        if let token { NSEvent.removeMonitor(token) }
        token = nil
    }
}

struct TreemapView: View {
    let model: AppModel
    @State private var cells: [TreemapCell] = []
    @State private var token = 0
    @State private var pointer: CGPoint?
    @State private var rightClicks = RightClickMonitor()
    @FocusState private var focused: Bool

    private struct LayoutKey: Equatable {
        var size: CGSize
        var zoom: ObjectIdentifier?
        var revision: Int
    }

    var body: some View {
        GeometryReader { geo in
            let key = LayoutKey(size: geo.size, zoom: model.zoomNode.map(ObjectIdentifier.init),
                                revision: model.treeRevision)
            ZStack(alignment: .topLeading) {
                TreemapBaseLayer(cells: cells, token: token, size: geo.size, filter: model.filterText)
                    .equatable()
                TreemapOverlayLayer(cells: cells, hovered: model.hovered, selection: model.selection)
                    .allowsHitTesting(false)
                if let pointer, let node = model.hovered {
                    tooltip(for: node)
                        .offset(x: pointer.x + 14, y: pointer.y + 18)
                        .modifier(TooltipFlip(pointer: pointer, size: geo.size))
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .onChange(of: key, initial: true) { _, new in relayout(new.size) }
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    pointer = point
                    // Hover stops while a menu is tracking, so the menu is always built for the cell under the pointer.
                    model.resolvePointerTarget(cells: cells, at: point)
                case .ended:
                    // Deliberately keeps `contextMenuTarget`: the menu opening can end the hover.
                    pointer = nil
                    if model.hovered != nil { model.hovered = nil }
                }
            }
            .simultaneousGesture(SpatialTapGesture(count: 1).onEnded { tap in
                focused = true
                model.selection = TreemapLayout.hitTest(cells, at: tap.location)?.node
            })
            .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { tap in
                guard let node = TreemapLayout.hitTest(cells, at: tap.location)?.node else { return }
                let target = node.isDirectory ? node : node.parent
                if let target, target !== model.zoomNode { model.zoom(to: target) }
            })
            .focusable()
            .focused($focused)
            .focusedSceneValue(\.treemapFocused, focused)
            .focusEffectDisabled()
            // ⌘⌫ and ⌘Y are menu commands (MacSnifferApp); Space works while the map has focus.
            .onKeyPress(.space) {
                guard let node = model.selection else { return .ignored }
                FileActions.quickLook(node, model: model)
                return .handled
            }
            .contextMenu { NodeContextMenu(model: model) }
            .onAppear {
                rightClicks.start { [model] in
                    if let node = model.hovered { model.selection = node }
                }
            }
            .onDisappear { rightClicks.stop() }
            .quickLookPreview(Bindable(model).quickLookURL)
        }
        .clipped()
    }

    private func relayout(_ size: CGSize) {
        guard let zoom = model.zoomNode, size.width > 1, size.height > 1 else {
            cells = []
            token += 1
            return
        }
        cells = TreemapLayout.layout(root: zoom, in: CGRect(origin: .zero, size: size),
                                     options: treemapOptions())
        token += 1
        // The cell under a still pointer may have changed (zoom, resize, scan progress, trash).
        model.resolvePointerTarget(cells: cells, at: pointer)
    }

    private func tooltip(for node: FileNode) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(node.path).font(.system(size: 11, weight: .medium)).lineLimit(3).truncationMode(.middle)
            Text(node.isDirectory ? "\(formatBytes(node.size)) — \(node.fileCount) files" : formatBytes(node.size))
                .font(.system(size: 11)).foregroundStyle(.secondary)
            if node.isDirectory && node.isUnreadable {
                Text("Can\u{2019}t be read without permission").font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .frame(maxWidth: 360, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.black.opacity(0.2), lineWidth: 0.5))
        .shadow(radius: 4, y: 2)
    }
}

/// Keeps the tooltip inside the view: flips it to the left of / above the pointer near the right/bottom edge.
private struct TooltipFlip: ViewModifier {
    let pointer: CGPoint
    let size: CGSize

    func body(content: Content) -> some View {
        content
            .offset(x: pointer.x > size.width - 380 ? -(pointer.x - (size.width - 380)) - 0 : 0,
                    y: pointer.y > size.height - 90 ? -60 : 0)
    }
}

/// Acts on `model.contextMenuTarget`: the node under the pointer, kept current by hover and re-resolved after
/// every relayout, so the menu is built for the cell under the pointer when it opens.
struct NodeContextMenu: View {
    let model: AppModel

    var body: some View {
        if let node = model.contextMenuTarget {
            if node !== model.root {
                Button("Move to Trash…") { FileActions.confirmAndTrash(node, model: model) }
                    .disabled(model.scanState == .scanning)
            }
            Button("Reveal in Finder") { FileActions.reveal(node) }
            Button("Quick Look") { FileActions.quickLook(node, model: model) }
            Button("Copy Path") { FileActions.copyPath(node) }
            if node.isDirectory, node !== model.zoomNode {
                Button("Zoom In") { model.zoom(to: node) }
            }
        }
    }
}
