import AppKit
import QuickLook
import SnifferCore
import SwiftUI

// MARK: - Drawing (shared by the live view and the offscreen snapshot)

/// Frosted-glass palette: translucent tints that sit on a blurred backdrop, so every colour is chosen per
/// appearance to keep labels legible.
struct TreemapPalette: Equatable {
    var folder: [Color]        // solid (leaf) folder pane: lit corner, body, shaded corner
    var file: [Color]
    var folderLabel: Color
    var fileLabel: Color
    var frame: Color           // open folder pane; nested frames stack and deepen
    var unreadable: Color
    var hatch: Color
    var rim: Color             // hairline around each pane
    var highlight: Color       // lit top edge
    var label: Color
    var sublabel: Color
    var backdropTop: Color     // stand-in for the blurred desktop, used by the offscreen snapshot only
    var backdropBottom: Color
    var grain: Double

    static let dark = TreemapPalette(
        folder: satinSand, file: satinSlate, folderLabel: sandInk, fileLabel: slateInk,
        frame: Color(red: 1.0, green: 0.86, blue: 0.68).opacity(0.075),
        unreadable: Color.white.opacity(0.09),
        hatch: Color.white.opacity(0.13),
        rim: Color.black.opacity(0.38),
        highlight: Color.white.opacity(0.30),
        label: Color.white.opacity(0.94),
        sublabel: Color.white.opacity(0.66),
        backdropTop: Color(red: 0.16, green: 0.18, blue: 0.24),
        backdropBottom: Color(red: 0.09, green: 0.10, blue: 0.13),
        grain: 0.10)

    static let light = TreemapPalette(
        folder: satinSand, file: satinSlate, folderLabel: sandInk, fileLabel: slateInk,
        frame: Color.white.opacity(0.34),
        unreadable: Color.black.opacity(0.10),
        hatch: Color.black.opacity(0.14),
        rim: Color.black.opacity(0.20),
        highlight: Color.white.opacity(0.85),
        label: Color.black.opacity(0.86),
        sublabel: Color.black.opacity(0.58),
        backdropTop: Color(red: 0.90, green: 0.92, blue: 0.95),
        backdropBottom: Color(red: 0.80, green: 0.83, blue: 0.88),
        grain: 0.07)

    static func forScheme(_ scheme: ColorScheme) -> TreemapPalette { scheme == .dark ? dark : light }

    // Soft satin tones: warm sand for folders, cool slate for files, each shading from a lit corner to a
    // shadowed one. Slightly translucent so the frosted backdrop still comes through.
    private static let satinSand: [Color] = [
        Color(red: 0.94, green: 0.84, blue: 0.70).opacity(0.94),
        Color(red: 0.83, green: 0.70, blue: 0.56).opacity(0.92),
        Color(red: 0.66, green: 0.52, blue: 0.40).opacity(0.92),
    ]
    private static let satinSlate: [Color] = [
        Color(red: 0.60, green: 0.65, blue: 0.77).opacity(0.94),
        Color(red: 0.46, green: 0.48, blue: 0.62).opacity(0.92),
        Color(red: 0.32, green: 0.31, blue: 0.46).opacity(0.92),
    ]
    private static let sandInk = Color(red: 0.16, green: 0.11, blue: 0.07)
    private static let slateInk = Color.white.opacity(0.96)
}

/// Fine monochrome noise tile that gives the panes their frosted texture.
@MainActor private let grainTile: Image? = {
    let side = 128
    var generator = SystemRandomNumberGenerator()
    var pixels = [UInt8](repeating: 0, count: side * side * 4)
    for i in 0..<(side * side) {
        let v = UInt8.random(in: 0...255, using: &generator)
        pixels[i * 4] = v; pixels[i * 4 + 1] = v; pixels[i * 4 + 2] = v; pixels[i * 4 + 3] = 255
    }
    guard let provider = CGDataProvider(data: Data(pixels) as CFData),
          let image = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32,
                              bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                              provider: provider, decode: nil, shouldInterpolate: false,
                              intent: .defaultIntent) else { return nil }
    return Image(decorative: image, scale: 2)
}()

/// The rounded pane a cell is drawn as: siblings are separated by a thin gap that lets the backdrop through.
private func paneShape(_ rect: CGRect) -> (rect: CGRect, path: Path, radius: CGFloat) {
    let inset: CGFloat = min(rect.width, rect.height) > 6 ? 1 : 0.25
    let r = rect.insetBy(dx: inset, dy: inset)
    let radius = min(6, min(r.width, r.height) / 3.5)
    return (r, Path(roundedRect: r, cornerRadius: radius, style: .continuous), radius)
}

/// Layout options of the live map and the snapshot: an unreadable, zero-size folder gets about 1 % (shared) of its
/// parent's size so it shows as a small, labelled, hatched cell instead of disappearing.
func treemapOptions(detail: Int) -> TreemapOptions {
    var options = TreemapOptions()
    options.maxDepth = detail
    options.unreadableFraction = 0.01
    return options
}

/// Whether a leaf cell is dimmed by the filter.
private func isDimmed(_ cell: TreemapCell, filter: String) -> Bool {
    !filter.isEmpty && !cell.showsChildren && !cell.node.name.localizedCaseInsensitiveContains(filter)
}

/// Paints the panes and their frosted texture. Depends only on the cells, size, filter and palette.
/// `backdrop` paints a stand-in for the blurred desktop (the live view sits on a real blur instead).
@MainActor
func drawTreemapPanes(_ ctx: GraphicsContext, cells: [TreemapCell], size: CGSize, filter: String,
                     palette: TreemapPalette, backdrop: Bool) {
    let bounds = CGRect(origin: .zero, size: size)
    if backdrop {
        ctx.fill(Path(bounds), with: .linearGradient(
            Gradient(colors: [palette.backdropTop, palette.backdropBottom]),
            startPoint: .zero, endPoint: CGPoint(x: size.width * 0.3, y: size.height)))
    }

    // Pass 1: glass panes, back to front.
    for cell in cells {
        let node = cell.node
        let (rect, path, _) = paneShape(cell.rect)
        var c = ctx
        if isDimmed(cell, filter: filter) { c.opacity = 0.22 }

        let unreadable = !cell.showsChildren && node.isDirectory && node.isUnreadable
        if !cell.showsChildren && !unreadable {
            // Satin sweep from the lit top-left corner to the shaded bottom-right, like folded paper.
            c.fill(path, with: .linearGradient(
                Gradient(stops: zip(node.isDirectory ? palette.folder : palette.file, [0, 0.45, 1])
                    .map { Gradient.Stop(color: $0, location: $1) }),
                startPoint: CGPoint(x: rect.minX, y: rect.minY), endPoint: CGPoint(x: rect.maxX, y: rect.maxY)))
        }
        let tint = cell.showsChildren ? palette.frame : unreadable ? palette.unreadable : Color.clear
        // Lit from above: slightly denser at the top, thinning towards the bottom.
        c.fill(path, with: .linearGradient(
            Gradient(colors: [tint, tint.opacity(cell.showsChildren ? 0.8 : 0.72)]),
            startPoint: CGPoint(x: rect.midX, y: rect.minY), endPoint: CGPoint(x: rect.midX, y: rect.maxY)))

        if unreadable {
            var h = c
            h.clip(to: path)
            var hatch = Path()
            var x = rect.minX - rect.height
            while x < rect.maxX {
                hatch.move(to: CGPoint(x: x, y: rect.maxY))
                hatch.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
                x += 7
            }
            h.stroke(hatch, with: .color(palette.hatch), lineWidth: 1)
        }

        guard rect.width > 5, rect.height > 5 else { continue }
        c.stroke(path, with: .color(palette.rim), lineWidth: 0.5)
        // Bright top edge fading out down the sides, like light catching the rim of a pane.
        let inner = rect.insetBy(dx: 0.75, dy: 0.75)
        let innerRadius = min(5.5, min(inner.width, inner.height) / 3.5)
        c.stroke(Path(roundedRect: inner, cornerRadius: innerRadius, style: .continuous),
                 with: .linearGradient(Gradient(colors: [palette.highlight, palette.highlight.opacity(0)]),
                                       startPoint: CGPoint(x: rect.midX, y: rect.minY),
                                       endPoint: CGPoint(x: rect.midX, y: rect.minY + min(rect.height, 46))),
                 lineWidth: 1)
    }

    // Frosted grain over all the glass.
    if let grainTile {
        var g = ctx
        g.blendMode = .overlay
        g.opacity = palette.grain
        g.fill(Path(bounds), with: .tiledImage(grainTile))
    }
}

/// Soft diagonal glow over a folder pane: lit corner, brighter middle, lit corner (as the Windows version).
struct GlowStyle {
    var color: Color
    var alphas: [Double]

    static let hover = GlowStyle(color: Color(red: 1.0, green: 0xF0 / 255, blue: 0xD4 / 255),
                                 alphas: [26 / 255, 67 / 255, 31 / 255])
    static let scan = GlowStyle(color: Color(red: 1.0, green: 0xC4 / 255, blue: 0x75 / 255),
                                alphas: [16 / 255, 48 / 255, 22 / 255])

    var gradient: Gradient {
        Gradient(stops: zip(alphas, [0, 0.5, 1]).map { Gradient.Stop(color: color.opacity($0), location: $1) })
    }
}

/// Glows over the pane fills and under the labels: the hovered folder (light) and, during a scan, the folders on
/// the active branch (warmer, fainter).
func drawTreemapGlow(_ ctx: GraphicsContext, cells: [TreemapCell], hovered: FileNode?, active: Set<ObjectIdentifier>) {
    for cell in cells where cell.node.isDirectory {
        let style: GlowStyle
        if cell.node === hovered { style = .hover }
        else if active.contains(ObjectIdentifier(cell.node)) { style = .scan }
        else { continue }
        let (rect, path, _) = paneShape(cell.rect)
        ctx.fill(path, with: .linearGradient(style.gradient,
                                             startPoint: CGPoint(x: rect.minX, y: rect.minY),
                                             endPoint: CGPoint(x: rect.maxX, y: rect.maxY)))
    }
}

/// Paints the labels, crisp on top of the panes, grain and glow.
@MainActor
func drawTreemapLabels(_ ctx: GraphicsContext, cells: [TreemapCell], filter: String, palette: TreemapPalette) {
    for cell in cells {
        var c = ctx
        if isDimmed(cell, filter: filter) { c.opacity = 0.3 }
        if cell.showsChildren {
            let rect = cell.rect
            let node = cell.node
            let strip = CGRect(x: rect.minX, y: rect.minY + 1, width: rect.width, height: 16)
            guard strip.width > 36 else { continue }
            let avail = strip.width - 12
            let titles = ["\(node.name) — \(formatBytes(node.size))", node.name]
            for title in titles {
                // Prefer the full "name — size"; fall back to the name alone rather than clipping the size.
                let isLast = title == titles.last
                if let text = fitted(c, title, size: 11, weight: .semibold, color: palette.label,
                                     maxWidth: avail, middle: isLast, allowShortening: isLast) {
                    c.draw(text, at: CGPoint(x: strip.minX + 7, y: strip.midY), anchor: .leading)
                    break
                }
            }
        } else {
            drawLeafLabel(c, cell, palette)
        }
    }
}

private func drawLeafLabel(_ ctx: GraphicsContext, _ cell: TreemapCell, _ palette: TreemapPalette) {
    let unreadable = cell.node.isDirectory && cell.node.isUnreadable
    let ink = unreadable ? palette.label : cell.node.isDirectory ? palette.folderLabel : palette.fileLabel
    let rect = cell.rect
    guard rect.width >= 36, rect.height >= 22 else { return }
    let fontSize: CGFloat = rect.width >= 80 ? 11 : 10
    let maxWidth = rect.width - 8
    let twoLines = rect.height >= 34
    let name = fitted(ctx, cell.node.name, size: fontSize, weight: .medium, color: ink,
                      maxWidth: maxWidth, middle: true)
    let sizeLabel = cell.node.isUnreadable && cell.node.size == 0 ? T("No access") : formatBytes(cell.node.size)
    let sizeText = twoLines
        ? fitted(ctx, sizeLabel, size: fontSize, weight: .regular,
                 color: ink.opacity(0.7), maxWidth: maxWidth, middle: false)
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
        ctx.stroke(paneShape(r).path, with: .color(accent), lineWidth: 2.5)
    }
    if let hovered, let r = rect(of: hovered) {
        // A hovered folder is marked by its glow; files get the outline.
        let pane = paneShape(r).path
        if !hovered.isDirectory { ctx.fill(pane, with: .color(.white.opacity(0.10))) }
        ctx.stroke(pane, with: .color(.white.opacity(hovered.isDirectory ? 0.55 : 0.9)), lineWidth: 1.5)
    }
}

/// Everything in one pass, on a stand-in backdrop; used by the snapshot.
@MainActor
func drawTreemap(_ ctx: GraphicsContext, cells: [TreemapCell], size: CGSize, filter: String,
                 hovered: FileNode?, selection: FileNode?, accent: Color, palette: TreemapPalette) {
    drawTreemapPanes(ctx, cells: cells, size: size, filter: filter, palette: palette, backdrop: true)
    drawTreemapGlow(ctx, cells: cells, hovered: hovered, active: [])
    drawTreemapLabels(ctx, cells: cells, filter: filter, palette: palette)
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

/// The blurred desktop behind the window, which the translucent panes sit on.
private struct FrostedBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState   // no live blur while the window is in the background
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// The expensive layer (panes and grain): redrawn only when the layout token, size or filter changes (not on hover).
private struct TreemapBaseLayer: View, Equatable {
    let cells: [TreemapCell]
    let token: Int
    let size: CGSize
    let filter: String
    let palette: TreemapPalette

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.token == b.token && a.size == b.size && a.filter == b.filter && a.palette == b.palette
    }

    var body: some View {
        Canvas { ctx, size in
            drawTreemapPanes(ctx, cells: cells, size: size, filter: filter, palette: palette, backdrop: false)
        }
    }
}

/// Folder glows, between the panes and the labels. Redrawn when the hovered folder or the active branch changes;
/// hovering files or moving within one folder does not touch it.
private struct TreemapGlowLayer: View, Equatable {
    let cells: [TreemapCell]
    let token: Int
    let hovered: FileNode?
    let active: Set<ObjectIdentifier>
    private let hoveredFolder: ObjectIdentifier?

    init(cells: [TreemapCell], token: Int, hovered: FileNode?, active: Set<ObjectIdentifier>) {
        self.cells = cells
        self.token = token
        let folder = hovered?.isDirectory == true ? hovered : nil
        self.hovered = folder
        self.active = active
        hoveredFolder = folder.map(ObjectIdentifier.init)
    }

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.token == b.token && a.hoveredFolder == b.hoveredFolder && a.active == b.active
    }

    var body: some View {
        Canvas { ctx, _ in drawTreemapGlow(ctx, cells: cells, hovered: hovered, active: active) }
    }
}

/// The labels, redrawn only with the base layer's inputs so a glow change never re-measures text.
private struct TreemapLabelLayer: View, Equatable {
    let cells: [TreemapCell]
    let token: Int
    let filter: String
    let palette: TreemapPalette

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.token == b.token && a.filter == b.filter && a.palette == b.palette
    }

    var body: some View {
        Canvas { ctx, _ in drawTreemapLabels(ctx, cells: cells, filter: filter, palette: palette) }
    }
}

/// Cheap layer with the selection and hover outlines. Takes both as inputs so changes in the parent's body redraw it.
private struct TreemapOverlayLayer: View, Equatable {
    let cells: [TreemapCell]
    let token: Int
    let hovered: FileNode?
    let selection: FileNode?
    private let identity: [ObjectIdentifier?]

    init(cells: [TreemapCell], token: Int, hovered: FileNode?, selection: FileNode?) {
        self.cells = cells
        self.token = token
        self.hovered = hovered
        self.selection = selection
        identity = [hovered.map(ObjectIdentifier.init), selection.map(ObjectIdentifier.init)]
    }

    // Mouse moves re-evaluate the parent constantly; only redraw when the outlined cells actually change.
    nonisolated static func == (a: Self, b: Self) -> Bool { a.token == b.token && a.identity == b.identity }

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
    @Environment(\.colorScheme) private var colorScheme
    @State private var cells: [TreemapCell] = []
    @State private var token = 0
    @State private var pointer: CGPoint?
    @State private var rightClicks = RightClickMonitor()
    @State private var tooltipVisible = false
    @State private var tooltipTask: Task<Void, Never>?
    @State private var tooltipPath: String?
    @FocusState private var focused: Bool

    private struct LayoutKey: Equatable {
        var size: CGSize
        var zoom: ObjectIdentifier?
        var revision: Int
        var detail: Int
    }

    var body: some View {
        GeometryReader { geo in
            let key = LayoutKey(size: geo.size, zoom: model.zoomNode.map(ObjectIdentifier.init),
                                revision: model.treeRevision, detail: model.detailLevel)
            ZStack(alignment: .topLeading) {
                FrostedBackdrop()
                TreemapBaseLayer(cells: cells, token: token, size: geo.size, filter: model.filterText,
                                 palette: .forScheme(colorScheme))
                    .equatable()
                TreemapGlowLayer(cells: cells, token: token, hovered: model.hovered, active: model.activeBranch)
                    .equatable()
                    .allowsHitTesting(false)
                TreemapLabelLayer(cells: cells, token: token, filter: model.filterText,
                                  palette: .forScheme(colorScheme))
                    .equatable()
                    .allowsHitTesting(false)
                TreemapOverlayLayer(cells: cells, token: token, hovered: model.hovered, selection: model.selection)
                    .equatable()
                    .allowsHitTesting(false)
                if tooltipVisible, let pointer, let node = model.hovered {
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
                    tooltipPath = model.hovered?.path
                    restartTooltip()   // any movement hides it; it returns after the pointer rests
                case .ended:
                    // Deliberately keeps `contextMenuTarget`: the menu opening can end the hover.
                    pointer = nil
                    if model.hovered != nil { model.hovered = nil }
                    tooltipPath = nil
                    restartTooltip()
                }
            }
            .onChange(of: model.hovered.map(ObjectIdentifier.init)) { _, _ in
                // A live update can swap the node under a still pointer; the same path keeps the tooltip as is.
                let path = model.hovered?.path
                if path != tooltipPath {
                    tooltipPath = path
                    restartTooltip()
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
            // The map is one drawn canvas, so VoiceOver gets a single element: what it is, the selected tile, and
            // the keys that move through it, like the Windows map's accessible name and description.
            .accessibilityElement()
            .accessibilityLabel(T("Disk usage treemap"))
            .accessibilityValue(accessibilityValue)
            .accessibilityHint(T("Use the arrow keys to select a tile, Return to open it, and Space for Quick Look."))
            // ⌘⌫ and ⌘Y are menu commands (MacSnifferApp); Space works while the map has focus.
            .onKeyPress(.space) {
                guard let node = model.selection else { return .ignored }
                FileActions.quickLook(node, model: model)
                return .handled
            }
            .onKeyPress(.rightArrow) { step(forward: true) }
            .onKeyPress(.downArrow) { step(forward: true) }
            .onKeyPress(.leftArrow) { step(forward: false) }
            .onKeyPress(.upArrow) { step(forward: false) }
            .onKeyPress(.return) {
                // Return zooms into a folder or opens a file, like Enter on Windows.
                guard let node = model.selection else { return .ignored }
                if !node.isDirectory {
                    FileActions.open(node, model: model)
                } else if !node.isUnreadable {
                    model.zoom(to: node)
                } else {
                    return .ignored
                }
                return .handled
            }
            .contextMenu { NodeContextMenu(model: model) }
            .onAppear {
                rightClicks.start { [model] in
                    if let node = model.hovered { model.selection = node }
                }
            }
            .onDisappear {
                rightClicks.stop()
                tooltipTask?.cancel()
                tooltipTask = nil
                tooltipVisible = false
            }
            .quickLookPreview(Bindable(model).quickLookURL)
        }
        .clipped()
    }

    private var accessibilityValue: String {
        guard let node = model.selection ?? model.zoomNode else { return "" }
        return node.isDirectory
            ? "\(node.name), \(formatBytes(node.size)), \(unit(node.fileCount, "file"))"
            : "\(node.name), \(formatBytes(node.size))"
    }

    /// Arrow keys: moves the selection through the cells in paint order.
    private func step(forward: Bool) -> KeyPress.Result {
        guard let node = TreemapLayout.step(in: cells, from: model.selection, forward: forward) else { return .ignored }
        model.selection = node
        return .handled
    }

    private func relayout(_ size: CGSize) {
        guard let zoom = model.zoomNode, size.width > 1, size.height > 1 else {
            cells = []
            token += 1
            return
        }
        cells = TreemapLayout.layout(root: zoom, in: CGRect(origin: .zero, size: size),
                                     options: treemapOptions(detail: model.detailLevel))
        token += 1
        // The cell under a still pointer may have changed (zoom, resize, scan progress, trash).
        model.resolvePointerTarget(cells: cells, at: pointer)
    }

    /// Hides the tooltip and, if the pointer is over something, shows it after 350 ms of stillness.
    private func restartTooltip() {
        tooltipTask?.cancel()
        tooltipTask = nil
        tooltipVisible = false
        guard model.hovered != nil else { return }
        tooltipTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            tooltipVisible = true
        }
    }

    private func tooltip(for node: FileNode) -> some View {
        let lines = tooltipLines(for: node, now: Date().timeIntervalSince1970)
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                if line.isEmpty {
                    Color.clear.frame(height: 4)
                } else if index == 0 {
                    Text(line).font(.system(size: 11, weight: .medium)).lineLimit(3).truncationMode(.middle)
                } else {
                    Text(line).font(.system(size: 11)).foregroundStyle(.secondary)
                }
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
                    y: pointer.y > size.height - 150 ? -120 : 0)
    }
}

/// Acts on `model.contextMenuTarget`: the node under the pointer, kept current by hover and re-resolved after
/// every relayout, so the menu is built for the cell under the pointer when it opens.
struct NodeContextMenu: View {
    let model: AppModel

    var body: some View {
        if let node = model.contextMenuTarget {
            // Same order as the Windows menu: open first, the destructive action last and set apart.
            if node.isDirectory {
                if node !== model.zoomNode { Button(T("Zoom In")) { model.zoom(to: node) } }
            } else {
                Button(T("Open")) { FileActions.open(node, model: model) }
            }
            Button(T("Reveal in Finder")) { FileActions.reveal(node) }
            Button(T("Quick Look")) { FileActions.quickLook(node, model: model) }
            Button(T("Copy Path")) { FileActions.copyPath(node) }
            if node !== model.root {
                Divider()
                Button(T("Move to Trash\u{2026}")) { FileActions.confirmAndTrash(node, model: model) }
                    .disabled(model.scanState == .scanning)
            }
        }
    }
}
