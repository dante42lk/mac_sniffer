import Testing
@testable import SnifferCore

@Suite struct FileNodeTests {
    private func makeTree() -> (root: FileNode, a: FileNode, x: FileNode, y: FileNode) {
        let root = FileNode(name: "/r", isDirectory: true)
        let a = FileNode(name: "a", isDirectory: true)
        root.addChild(a)
        let x = FileNode(name: "x", isDirectory: false, size: 100)
        let y = FileNode(name: "y", isDirectory: false, size: 50)
        a.addChild(x)
        a.addChild(y)
        return (root, a, x, y)
    }

    @Test func setSizePropagatesDelta() {
        let t = makeTree()
        t.x.setSize(400)
        #expect(t.x.size == 400)
        #expect(t.a.size == 450)
        #expect(t.root.size == 450)
        #expect(t.root.fileCount == 2)
        t.a.setSize(1)
        #expect(t.a.size == 450)
    }

    @Test func addChildPropagatesSizeAndCount() {
        let t = makeTree()
        #expect(t.root.size == 150)
        #expect(t.root.fileCount == 2)
        #expect(t.a.size == 150)
    }

    @Test func removeFromParentSubtracts() {
        let t = makeTree()
        t.x.removeFromParent()
        #expect(t.root.size == 50)
        #expect(t.root.fileCount == 1)
        #expect(t.x.parent == nil)
        #expect(t.a.children.count == 1)
    }

    @Test func batchRemovalMatchesOneByOne() {
        let t = makeTree()
        let z = FileNode(name: "z", isDirectory: false, size: 7)
        t.root.addChild(z)
        // A folder and one of its own files in the same batch: totals still match removing them one at a time.
        FileNode.removeFromParents([t.x, z, t.a])
        #expect(t.root.size == 0)
        #expect(t.root.fileCount == 0)
        #expect(t.root.children.isEmpty)
        #expect(t.a.children.map(\.name) == ["y"])
        #expect(t.a.size == 50)
        #expect(t.x.parent == nil && z.parent == nil && t.a.parent == nil)
    }

    @Test func batchRemovalOfManySiblingsIsFast() {
        let root = FileNode(name: "/r", isDirectory: true)
        let files = (0..<50_000).map { FileNode(name: "f\($0)", isDirectory: false, size: 1) }
        root.addChildren(files)
        let clock = ContinuousClock()
        let elapsed = clock.measure { FileNode.removeFromParents(Array(files[..<40_000])) }
        #expect(root.fileCount == 10_000 && root.size == 10_000 && root.children.count == 10_000)
        #expect(elapsed < .seconds(1))
    }

    @Test func pathJoinsAncestors() {
        let root = FileNode(name: "/tmp/r", isDirectory: true)
        let a = FileNode(name: "a", isDirectory: true)
        let b = FileNode(name: "b.txt", isDirectory: false)
        root.addChild(a)
        a.addChild(b)
        #expect(b.path == "/tmp/r/a/b.txt")
        let slash = FileNode(name: "/", isDirectory: true)
        let users = FileNode(name: "Users", isDirectory: true)
        slash.addChild(users)
        #expect(users.path == "/Users")
    }

    @Test func addChildrenAttachesAndPropagatesOnce() {
        let t = makeTree()
        let sub = FileNode(name: "sub", isDirectory: true)
        sub.addChild(FileNode(name: "s", isDirectory: false, size: 7))
        let z = FileNode(name: "z", isDirectory: false, size: 25)
        t.a.addChildren([sub, z])
        #expect(t.a.children.map(\.name) == ["x", "y", "sub", "z"])
        #expect(sub.parent === t.a && z.parent === t.a)
        #expect(t.a.size == 182 && t.a.fileCount == 4)
        #expect(t.root.size == 182 && t.root.fileCount == 4)
        t.a.addChildren([])
        #expect(t.root.size == 182)
        sub.removeFromParent()
        #expect(t.root.size == 175 && t.root.fileCount == 3)
    }
}
