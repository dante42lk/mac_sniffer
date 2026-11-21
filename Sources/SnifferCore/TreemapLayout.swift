import CoreGraphics

public struct TreemapOptions: Sendable {
    /// Title strip of a directory that shows children.
    public var headerHeight: CGFloat = 16
    /// Inset between a directory's border and its children.
    public var padding: CGFloat = 2
    /// Children whose rect would have a side below this are not emitted.
    public var minChildSide: CGFloat = 3
    /// A directory smaller than this (either side) is drawn as a leaf.
    public var minSideForChildren: CGFloat = 28
    /// Layout-only weight shared by all unreadable, zero-size directories of one parent, as a fraction of
    /// that parent's real size (each at least 1 byte; exactly 1 when the parent has no real size), so they
    /// get small visible cells. 0 (the default) leaves such directories out. Never changes `FileNode.size`.
    public var unreadableFraction: Double = 0
    /// How many levels below the root are drawn. 1: only the root's children, as leaves. Directories at
    /// this depth are drawn as solid leaves. Unlimited by default.
    public var maxDepth: Int = .max

    public init() {}
}

public struct TreemapCell {
    public let node: FileNode
    public let rect: CGRect
    /// Root == 0.
    public let depth: Int
    /// True: directory drawn as a frame with header; false: solid leaf.
    public let showsChildren: Bool
}

/// Nested squarified treemap (Bruls, Huizing, van Wijk). Coordinates are y-down: the header strip is at `minY`.
public enum TreemapLayout {
    /// Paint order: every cell appears after its parent's cell. The root's own cell is first and fills `rect`.
    public static func layout(root: FileNode, in rect: CGRect,
                              options: TreemapOptions = TreemapOptions()) -> [TreemapCell] {
        let bounds = sanitized(rect)
        var cells: [TreemapCell] = []
        cells.append(TreemapCell(node: root, rect: bounds, depth: 0,
                                 showsChildren: showsChildren(root, bounds, options, depth: 0)))
        // Indices of emitted cells whose children still need laying out. Explicit stack: no recursion depth.
        var pending: [Int] = cells[0].showsChildren ? [0] : []
        var items: [(node: FileNode, area: Double)] = []

        while let index = pending.popLast() {
            let parent = cells[index]
            let content = contentRect(of: parent.rect, options)
            let depth = parent.depth + 1

            items.removeAll(keepingCapacity: true)
            var total: Double = 0
            // Unreadable folders have size 0, so the parent's size is the sum of its real children.
            let unreadableWeight = unreadableWeight(in: parent.node, options)
            for child in parent.node.children {
                let weight = child.size > 0 ? child.size : (isEmptyUnreadable(child) ? unreadableWeight : 0)
                guard weight > 0 else { continue }
                items.append((child, Double(weight)))
                total += Double(weight)
            }
            guard total > 0 else { continue }
            items.sort { $0.area > $1.area }
            let scale = Double(content.width) * Double(content.height) / total
            for i in items.indices { items[i].area *= scale }

            squarify(items, in: content, minSide: options.minChildSide) { node, childRect in
                let shows = showsChildren(node, childRect, options, depth: depth)
                cells.append(TreemapCell(node: node, rect: childRect, depth: depth, showsChildren: shows))
                if shows { pending.append(cells.count - 1) }
            }
        }
        return cells
    }

    /// Deepest cell containing the point (last match in paint order), or nil.
    public static func hitTest(_ cells: [TreemapCell], at point: CGPoint) -> TreemapCell? {
        cells.last { $0.rect.contains(point) }
    }

    // MARK: - Internals

    private static func sanitized(_ rect: CGRect) -> CGRect {
        let r = rect.standardized
        guard r.minX.isFinite, r.minY.isFinite, r.width.isFinite, r.height.isFinite else { return .zero }
        return r
    }

    private static func contentRect(of rect: CGRect, _ options: TreemapOptions) -> CGRect {
        CGRect(x: rect.minX + options.padding,
               y: rect.minY + options.headerHeight + options.padding,
               width: rect.width - 2 * options.padding,
               height: rect.height - options.headerHeight - 2 * options.padding)
    }

    private static func isEmptyUnreadable(_ node: FileNode) -> Bool {
        node.size == 0 && node.isDirectory && node.isUnreadable
    }

    /// 0 when unreadable folders are hidden.
    /// The fraction is shared by all of the parent's unreadable folders, so many of them cannot crowd out
    /// real content.
    private static func unreadableWeight(in parent: FileNode, _ options: TreemapOptions) -> Int64 {
        guard options.unreadableFraction > 0 else { return 0 }
        guard parent.size > 0 else { return 1 }
        let count = parent.children.reduce(0) { $0 + (isEmptyUnreadable($1) ? 1 : 0) }
        guard count > 0 else { return 0 }
        return max(1, Int64(Double(parent.size) * options.unreadableFraction / Double(count)))
    }

    private static func showsChildren(_ node: FileNode, _ rect: CGRect, _ options: TreemapOptions,
                                      depth: Int) -> Bool {
        guard depth < options.maxDepth, node.isDirectory, !node.children.isEmpty,
              node.size > 0 || (options.unreadableFraction > 0 && node.children.contains(where: isEmptyUnreadable)),
              rect.width >= options.minSideForChildren, rect.height >= options.minSideForChildren else { return false }
        let content = contentRect(of: rect, options)
        return content.width > 0 && content.height > 0
    }

    /// Lays out `items` (areas already scaled to `rect`, sorted descending) and calls `emit` for every
    /// cell whose sides are both at least `minSide`. O(n).
    private static func squarify(_ items: [(node: FileNode, area: Double)], in rect: CGRect, minSide: CGFloat,
                                 emit: (FileNode, CGRect) -> Void) {
        var x = Double(rect.minX), y = Double(rect.minY)
        var width = Double(rect.width), height = Double(rect.height)
        let minArea = Double(minSide) * Double(minSide)
        let count = items.count
        var start = 0

        while start < count, width > 0, height > 0 {
            // Sorted descending: once an item's area is below minSide², no later item can have both sides >= minSide.
            if minArea > 0, items[start].area < minArea { return }

            let side = min(width, height)
            let side2 = side * side
            // Grow the row while its worst aspect ratio does not get worse. Row max is items[start], row min the last.
            let rowMax = items[start].area
            var rowSum = rowMax
            var worst = worstRatio(sum: rowSum, max: rowMax, min: rowMax, side2: side2)
            var end = start + 1
            while end < count {
                let candidate = items[end].area
                let newSum = rowSum + candidate
                let newWorst = worstRatio(sum: newSum, max: rowMax, min: candidate, side2: side2)
                if newWorst > worst { break }
                rowSum = newSum
                worst = newWorst
                end += 1
            }

            let isLastRow = end == count
            if width >= height {
                // Column along the left edge, spanning the full height.
                let thickness = isLastRow ? width : min(width, rowSum / height)
                var cursor = y
                for i in start..<end {
                    let length = i == end - 1 ? (y + height - cursor) : items[i].area / thickness
                    emitIfLarge(items[i].node, x, cursor, thickness, length, minSide, emit)
                    cursor += length
                }
                x += thickness
                width -= thickness
            } else {
                // Row along the top edge, spanning the full width.
                let thickness = isLastRow ? height : min(height, rowSum / width)
                var cursor = x
                for i in start..<end {
                    let length = i == end - 1 ? (x + width - cursor) : items[i].area / thickness
                    emitIfLarge(items[i].node, cursor, y, length, thickness, minSide, emit)
                    cursor += length
                }
                y += thickness
                height -= thickness
            }
            start = end
        }
    }

    @inline(__always)
    private static func worstRatio(sum: Double, max: Double, min: Double, side2: Double) -> Double {
        let sum2 = sum * sum
        return Swift.max(side2 * max / sum2, sum2 / (side2 * min))
    }

    @inline(__always)
    private static func emitIfLarge(_ node: FileNode, _ x: Double, _ y: Double, _ w: Double, _ h: Double,
                                    _ minSide: CGFloat, _ emit: (FileNode, CGRect) -> Void) {
        guard w > 0, h > 0, w >= Double(minSide), h >= Double(minSide) else { return }
        emit(node, CGRect(x: x, y: y, width: w, height: h))
    }
}

extension TreemapLayout {
    /// The node one step from `current` through `cells` in paint order, wrapping around at either end. With no
    /// current node (or one not among the cells) the first step lands on the first cell going forward and on the
    /// last going back. Nil only when there are no cells.
    public static func step(in cells: [TreemapCell], from current: FileNode?, forward: Bool) -> FileNode? {
        guard !cells.isEmpty else { return nil }
        guard let current, let index = cells.lastIndex(where: { $0.node === current }) else {
            return forward ? cells.first?.node : cells.last?.node
        }
        let next = (index + (forward ? 1 : cells.count - 1)) % cells.count
        return cells[next].node
    }
}
