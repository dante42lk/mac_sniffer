import CoreGraphics
import Foundation
import Testing
import SnifferCore

/// Nested literal describing a tree for tests.
private indirect enum T {
    case file(String, Int64)
    case dir(String, [T])

    func build() -> FileNode {
        switch self {
        case let .file(name, size):
            return FileNode(name: name, isDirectory: false, size: size)
        case let .dir(name, children):
            let node = FileNode(name: name, isDirectory: true)
            for child in children { node.addChild(child.build()) }
            return node
        }
    }
}

private func flatOptions() -> TreemapOptions {
    var options = TreemapOptions()
    options.headerHeight = 0
    options.padding = 0
    options.minChildSide = 0
    return options
}

private func contentRect(of cell: TreemapCell, _ options: TreemapOptions) -> CGRect {
    CGRect(x: cell.rect.minX + options.padding,
           y: cell.rect.minY + options.headerHeight + options.padding,
           width: cell.rect.width - 2 * options.padding,
           height: cell.rect.height - options.headerHeight - 2 * options.padding)
}

private func isFinite(_ r: CGRect) -> Bool {
    r.minX.isFinite && r.minY.isFinite && r.width.isFinite && r.height.isFinite
        && r.width >= 0 && r.height >= 0
}

private func cell(named name: String, in cells: [TreemapCell]) -> TreemapCell? {
    cells.first { $0.node.name == name }
}

/// A mixed tree: nested directories of varied sizes.
private func sampleTree() -> FileNode {
    T.dir("/root", [
        .dir("big", [
            .file("b1", 5_000), .file("b2", 3_000), .file("b3", 1_000),
            .dir("bsub", [.file("bs1", 2_000), .file("bs2", 1_500), .file("bs3", 500)]),
        ]),
        .dir("mid", [.file("m1", 2_000), .file("m2", 2_000), .file("m3", 1_000)]),
        .file("f1", 4_000), .file("f2", 1_200), .file("f3", 300), .file("f4", 7),
    ]).build()
}

@Suite struct TreemapLayoutTests {
    let frame = CGRect(x: 0, y: 0, width: 800, height: 600)

    @Test func rootFillsRect() throws {
        let root = sampleTree()
        let cells = TreemapLayout.layout(root: root, in: frame)
        let first = try #require(cells.first)
        #expect(first.node === root)
        #expect(first.rect == CGRect(x: 0, y: 0, width: 800, height: 600))
        #expect(first.depth == 0)
        #expect(first.showsChildren)
    }

    @Test func childrenStayInsideParentContent() {
        let options = TreemapOptions()
        let cells = TreemapLayout.layout(root: sampleTree(), in: frame, options: options)
        let byNode = Dictionary(cells.map { (ObjectIdentifier($0.node), $0) }, uniquingKeysWith: { a, _ in a })
        var checked = 0
        for cell in cells {
            guard let parent = cell.node.parent, let parentCell = byNode[ObjectIdentifier(parent)] else { continue }
            #expect(parentCell.showsChildren)
            #expect(cell.depth == parentCell.depth + 1)
            #expect(contentRect(of: parentCell, options).insetBy(dx: -0.01, dy: -0.01).contains(cell.rect),
                    "\(cell.node.name) \(cell.rect) escapes \(parentCell.node.name)")
            checked += 1
        }
        #expect(checked == cells.count - 1)
        #expect(checked >= 10)
    }

    @Test func siblingsDoNotOverlap() {
        let cells = TreemapLayout.layout(root: sampleTree(), in: frame)
        for i in cells.indices {
            for j in cells.indices where j > i && cells[i].node.parent === cells[j].node.parent {
                let overlap = cells[i].rect.intersection(cells[j].rect)
                let area = overlap.isNull ? 0 : overlap.width * overlap.height
                #expect(area < 0.01, "\(cells[i].node.name) overlaps \(cells[j].node.name)")
            }
        }
    }

    @Test func areasAreProportional() throws {
        let root = T.dir("/r", [.file("a", 600), .file("b", 300), .file("c", 100)]).build()
        let cells = TreemapLayout.layout(root: root, in: CGRect(x: 0, y: 0, width: 1000, height: 100),
                                         options: flatOptions())
        #expect(cells.count == 4)
        for (name, expected) in [("a", 60_000.0), ("b", 30_000.0), ("c", 10_000.0)] {
            let r = try #require(cell(named: name, in: cells)).rect
            #expect(abs(Double(r.width * r.height) - expected) <= 1, "\(name): \(r)")
        }
    }

    @Test func aspectRatiosAreReasonable() {
        let root = T.dir("/r", (0..<20).map { .file("f\($0)", 100) }).build()
        let cells = TreemapLayout.layout(root: root, in: frame, options: flatOptions())
        #expect(cells.count == 21)
        for cell in cells.dropFirst() {
            let r = cell.rect
            #expect(max(r.width / r.height, r.height / r.width) < 3, "\(cell.node.name): \(r)")
        }
    }

    @Test func unreadableFoldersShareOneFraction() {
        let builder = ScanTreeBuilder(rootPath: "/r")
        builder.apply(DirectoryListing(id: 0, path: "/r", entries:
            [ScannedEntry(name: "real", size: 1_000_000, directoryID: nil)]
            + (1...20).map { ScannedEntry(name: "locked\($0)", size: 0, directoryID: $0) }, unreadable: false))
        for id in 1...20 {
            builder.apply(DirectoryListing(id: id, path: "/r/locked\(id)", entries: [], unreadable: true))
        }
        let root = builder.root
        var options = TreemapOptions()
        options.unreadableFraction = 0.03
        options.minChildSide = 0
        let cells = TreemapLayout.layout(root: root, in: CGRect(x: 0, y: 0, width: 1000, height: 1000),
                                         options: options)
        let lockedArea = cells.filter { $0.node.isUnreadable }.reduce(0.0) { $0 + $1.rect.width * $1.rect.height }
        let realArea = cells.first { $0.node.name == "real" }.map { $0.rect.width * $0.rect.height } ?? 0
        #expect(cells.filter { $0.node.isUnreadable }.count == 20)
        #expect(lockedArea < 0.04 * realArea)
    }

    @Test func maxDepthStopsNesting() {
        let root = T.dir("/r", [
            .dir("a", [.dir("b", [.file("deep", 600)]), .file("f", 400)]),
        ]).build()
        var options = TreemapOptions()
        let rect = CGRect(x: 0, y: 0, width: 800, height: 600)

        options.maxDepth = 1
        var cells = TreemapLayout.layout(root: root, in: rect, options: options)
        #expect(cells.map(\.node.name) == ["/r", "a"])
        #expect(cells[1].showsChildren == false)

        options.maxDepth = 2
        cells = TreemapLayout.layout(root: root, in: rect, options: options)
        #expect(Set(cells.map(\.node.name)) == ["/r", "a", "b", "f"])
        #expect(cells.first { $0.node.name == "b" }?.showsChildren == false)

        options.maxDepth = .max
        cells = TreemapLayout.layout(root: root, in: rect, options: options)
        #expect(cells.contains { $0.node.name == "deep" })
    }

    @Test func smallDirectoryIsLeaf() throws {
        // "small" gets ~1% of a 400x300 area: well under 28pt on at least one side.
        let root = T.dir("/r", [
            .file("huge", 99_000),
            .dir("small", [.file("s1", 500), .file("s2", 500)]),
        ]).build()
        let cells = TreemapLayout.layout(root: root, in: CGRect(x: 0, y: 0, width: 400, height: 300))
        let small = try #require(cell(named: "small", in: cells))
        #expect(min(small.rect.width, small.rect.height) < TreemapOptions().minSideForChildren)
        #expect(small.showsChildren == false)
        #expect(cell(named: "s1", in: cells) == nil)
        #expect(cell(named: "s2", in: cells) == nil)
    }

    @Test func parentBeforeChildren() throws {
        let cells = TreemapLayout.layout(root: sampleTree(), in: frame)
        var index: [ObjectIdentifier: Int] = [:]
        for (i, cell) in cells.enumerated() { index[ObjectIdentifier(cell.node)] = i }
        for (i, cell) in cells.enumerated() {
            guard let parent = cell.node.parent else { continue }
            let parentIndex = try #require(index[ObjectIdentifier(parent)])
            #expect(i > parentIndex)
        }
    }

    @Test func degenerateInputs() {
        // (a) Zero-size root with zero-size files: only the root.
        let a = T.dir("/a", [.file("x", 0), .file("y", 0), .file("z", 0)]).build()
        let cellsA = TreemapLayout.layout(root: a, in: frame)
        #expect(cellsA.count == 1)
        #expect(cellsA.first?.node === a)
        #expect(cellsA.allSatisfy { isFinite($0.rect) })

        // (b) An empty directory next to a 10-byte file.
        let b = T.dir("/b", [.dir("empty", []), .file("ten", 10)]).build()
        let cellsB = TreemapLayout.layout(root: b, in: frame)
        #expect(cellsB.allSatisfy { isFinite($0.rect) })
        #expect(cell(named: "empty", in: cellsB) == nil)
        #expect(cell(named: "ten", in: cellsB) != nil)

        // (c) A zero-size rect.
        let cellsC = TreemapLayout.layout(root: sampleTree(), in: .zero)
        #expect(cellsC.count >= 1)
        #expect(cellsC.allSatisfy { isFinite($0.rect) })
        let cellsD = TreemapLayout.layout(root: sampleTree(), in: CGRect(x: 0, y: 0, width: 800, height: 0),
                                          options: flatOptions())
        #expect(cellsD.allSatisfy { isFinite($0.rect) })
    }

    @Test func hitTestReturnsDeepest() throws {
        let options = TreemapOptions()
        let cells = TreemapLayout.layout(root: sampleTree(), in: frame, options: options)
        let bs1 = try #require(cell(named: "bs1", in: cells))
        #expect(TreemapLayout.hitTest(cells, at: CGPoint(x: bs1.rect.midX, y: bs1.rect.midY))?.node === bs1.node)

        let bsub = try #require(cell(named: "bsub", in: cells))
        #expect(bsub.showsChildren)
        let headerPoint = CGPoint(x: bsub.rect.midX, y: bsub.rect.minY + options.headerHeight / 2)
        #expect(TreemapLayout.hitTest(cells, at: headerPoint)?.node === bsub.node)

        #expect(TreemapLayout.hitTest(cells, at: CGPoint(x: -5, y: 10)) == nil)
        #expect(TreemapLayout.hitTest(cells, at: CGPoint(x: 900, y: 700)) == nil)
    }

    @Test func deepTreeDoesNotCrash() {
        var node = T.file("bottom", 1_000)
        for level in (0..<60).reversed() { node = .dir(level == 0 ? "/deep" : "d\(level)", [node]) }
        let root = node.build()
        let cells = TreemapLayout.layout(root: root, in: CGRect(x: 0, y: 0, width: 2000, height: 2000))
        #expect(cells.count > 1)
        #expect(cells.allSatisfy { isFinite($0.rect) })
        for (i, cell) in cells.enumerated() { #expect(cell.depth == i) }
    }

    /// Timed check for the "100 000 children" requirement. The bound is deliberately loose (debug builds,
    /// shared CI machines); the real target is well under 100 ms in release.
    @Test func hundredThousandChildrenLayOutQuickly() {
        let root = FileNode(name: "/many", isDirectory: true)
        for i in 0..<100_000 {
            root.addChild(FileNode(name: "f\(i)", isDirectory: false, size: Int64(1 + (i * 7919) % 10_000)))
        }
        let clock = ContinuousClock()
        var cells: [TreemapCell] = []
        let elapsed = clock.measure {
            cells = TreemapLayout.layout(root: root, in: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        }
        #expect(cells.count > 1)
        #expect(cells.allSatisfy { isFinite($0.rect) })
        #expect(elapsed < .seconds(3), "layout of 100 000 children took \(elapsed)")
    }

    // MARK: - Unreadable directories

    /// Root "/r" with files a (600), b (300) and an unreadable, zero-size directory "locked".
    private func treeWithUnreadable() -> FileNode {
        let builder = ScanTreeBuilder(rootPath: "/r")
        builder.apply(DirectoryListing(id: 0, path: "/r", entries: [
            ScannedEntry(name: "a", size: 600, directoryID: nil),
            ScannedEntry(name: "b", size: 300, directoryID: nil),
            ScannedEntry(name: "locked", size: 0, directoryID: 1),
        ], unreadable: false))
        builder.apply(DirectoryListing(id: 1, path: "/r/locked", entries: [], unreadable: true))
        return builder.root
    }

    @Test func unreadableDirectoryHiddenWithoutWeight() {
        let root = treeWithUnreadable()
        let cells = TreemapLayout.layout(root: root, in: CGRect(x: 0, y: 0, width: 1000, height: 100),
                                         options: flatOptions())
        #expect(cell(named: "locked", in: cells) == nil)
        #expect(cells.count == 3)
    }

    @Test func unreadableDirectoryGetsCellWithWeight() throws {
        let root = treeWithUnreadable()
        #expect(root.size == 900)
        var options = flatOptions()
        options.unreadableFraction = 0.25  // 225 of the parent's 900 real bytes
        let cells = TreemapLayout.layout(root: root, in: CGRect(x: 0, y: 0, width: 1000, height: 100),
                                         options: options)
        let locked = try #require(cell(named: "locked", in: cells))
        #expect(locked.node.isUnreadable)
        #expect(!locked.showsChildren)
        #expect(abs(Double(locked.rect.width * locked.rect.height) - 20_000) <= 1)
        let a = try #require(cell(named: "a", in: cells)).rect
        let b = try #require(cell(named: "b", in: cells)).rect
        #expect(abs(Double(a.width * a.height) / Double(b.width * b.height) - 2) < 0.001)
        #expect(root.size == 900, "layout must not change sizes")
    }

    @Test func zeroSizeDirectoryWithOnlyUnreadableChildShowsIt() throws {
        let builder = ScanTreeBuilder(rootPath: "/r")
        builder.apply(DirectoryListing(id: 0, path: "/r", entries: [
            ScannedEntry(name: "locked", size: 0, directoryID: 1),
        ], unreadable: false))
        builder.apply(DirectoryListing(id: 1, path: "/r/locked", entries: [], unreadable: true))
        var options = flatOptions()
        options.unreadableFraction = 0.03
        let cells = TreemapLayout.layout(root: builder.root, in: frame, options: options)
        #expect(cells.first?.showsChildren == true)
        #expect(cell(named: "locked", in: cells) != nil)
    }

    @Test func unreadableWeightIsRelativeToItsOwnParent() throws {
        // Root 200 GB: one huge file and a 10 MB folder "small" holding files plus an unreadable folder.
        let mb: Int64 = 1_000_000
        let builder = ScanTreeBuilder(rootPath: "/r")
        builder.apply(DirectoryListing(id: 0, path: "/r", entries: [
            ScannedEntry(name: "huge", size: 200_000 * mb - 10 * mb, directoryID: nil),
            ScannedEntry(name: "small", size: 0, directoryID: 1),
        ], unreadable: false))
        builder.apply(DirectoryListing(id: 1, path: "/r/small", entries: [
            ScannedEntry(name: "s1", size: 5 * mb, directoryID: nil),
            ScannedEntry(name: "s2", size: 3 * mb, directoryID: nil),
            ScannedEntry(name: "s3", size: 1_500_000, directoryID: nil),
            ScannedEntry(name: "s4", size: 500_000, directoryID: nil),
            ScannedEntry(name: "locked", size: 0, directoryID: 2),
        ], unreadable: false))
        builder.apply(DirectoryListing(id: 2, path: "/r/small/locked", entries: [], unreadable: true))
        let root = builder.root
        // "huge" takes a full-height column; the 10 MB folder gets the remaining ~200 x 300 strip.
        let frame = CGRect(x: 0, y: 0, width: 4_000_000, height: 300)
        var options = flatOptions()
        options.minChildSide = 3

        let without = TreemapLayout.layout(root: root, in: frame, options: options)
        options.unreadableFraction = 0.03
        let with = TreemapLayout.layout(root: root, in: frame, options: options)

        let small = try #require(cell(named: "small", in: with))
        #expect(small.showsChildren)
        let locked = try #require(cell(named: "locked", in: with))
        let parentArea = Double(small.rect.width * small.rect.height)
        #expect(Double(locked.rect.width * locked.rect.height) < 0.05 * parentArea)
        let realBefore = Set(without.filter { $0.node.parent === small.node }.map(\.node.name))
        let realAfter = Set(with.filter { $0.node.parent === small.node && !$0.node.isUnreadable }.map(\.node.name))
        #expect(realBefore == ["s1", "s2", "s3", "s4"])
        #expect(realAfter == realBefore)
    }
}

@Suite struct TreemapStepTests {
    private func cells() -> (cells: [TreemapCell], nodes: [FileNode]) {
        let root = T.dir("r", [.file("a", 1), .file("b", 1)]).build()
        let cells = TreemapLayout.layout(root: root, in: CGRect(x: 0, y: 0, width: 100, height: 100))
        return (cells, cells.map(\.node))
    }

    @Test func noSelectionPicksFirstForwardAndLastBackward() {
        let (cells, nodes) = cells()
        #expect(TreemapLayout.step(in: cells, from: nil, forward: true) === nodes[0])
        #expect(TreemapLayout.step(in: cells, from: nil, forward: false) === nodes[2])
    }

    @Test func stepsAndWrapsAround() {
        let (cells, nodes) = cells()
        #expect(TreemapLayout.step(in: cells, from: nodes[0], forward: true) === nodes[1])
        #expect(TreemapLayout.step(in: cells, from: nodes[2], forward: true) === nodes[0])
        #expect(TreemapLayout.step(in: cells, from: nodes[1], forward: false) === nodes[0])
        #expect(TreemapLayout.step(in: cells, from: nodes[0], forward: false) === nodes[2])
    }

    @Test func selectionOutsideCellsBehavesLikeNone() {
        let (cells, nodes) = cells()
        let stranger = FileNode(name: "x", isDirectory: false, size: 1)
        #expect(TreemapLayout.step(in: cells, from: stranger, forward: true) === nodes[0])
    }

    @Test func emptyCellsGiveNil() {
        #expect(TreemapLayout.step(in: [], from: nil, forward: true) == nil)
    }
}
