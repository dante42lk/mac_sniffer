import Testing
@testable import SnifferCore

@Suite struct ScanTreeBuilderTests {
    private func rootListing() -> DirectoryListing {
        DirectoryListing(id: 0, path: "/r", entries: [
            ScannedEntry(name: "f", size: 10, directoryID: nil),
            ScannedEntry(name: "d", size: 0, directoryID: 1),
        ], unreadable: false)
    }

    @Test func builderAppliesOutOfOrderSafeListings() {
        let b = ScanTreeBuilder(rootPath: "/r")
        b.apply(rootListing())
        b.apply(DirectoryListing(id: 1, path: "/r/d",
                                 entries: [ScannedEntry(name: "g", size: 5, directoryID: nil)],
                                 unreadable: false))
        let d = b.root.children.first { $0.name == "d" }
        #expect(b.root.size == 15)
        #expect(b.root.fileCount == 2)
        #expect(d?.size == 5)
        #expect(b.progress.bytes == 15)
        #expect(b.progress.files == 2)
        #expect(b.progress.directories == 2)
        #expect(b.progress.directoriesFound == 2)
        #expect(b.progress.estimatedPercent == 99)
    }

    @Test func builderMarksUnreadable() {
        let b = ScanTreeBuilder(rootPath: "/r")
        b.apply(rootListing())
        b.apply(DirectoryListing(id: 1, path: "/r/d", entries: [], unreadable: true))
        let d = b.root.children.first { $0.name == "d" }
        #expect(d?.isUnreadable == true)
        #expect(d?.size == 0)
    }

    @Test func builderIgnoresUnknownID() {
        let b = ScanTreeBuilder(rootPath: "/r")
        b.apply(DirectoryListing(id: 99, path: "/x",
                                 entries: [ScannedEntry(name: "f", size: 10, directoryID: nil)],
                                 unreadable: false))
        #expect(b.root.size == 0)
        #expect(b.root.children.isEmpty)
    }

    @Test func builderCountsUnreadable() {
        let b = ScanTreeBuilder(rootPath: "/r")
        #expect(b.unreadableCount == 0)
        b.apply(DirectoryListing(id: 0, path: "/r", entries: [
            ScannedEntry(name: "d", size: 0, directoryID: 1),
            ScannedEntry(name: "e", size: 0, directoryID: 2),
            ScannedEntry(name: "f", size: 0, directoryID: 3),
        ], unreadable: false))
        #expect(b.unreadableCount == 0)
        b.apply([DirectoryListing(id: 1, path: "/r/d", entries: [], unreadable: true),
                 DirectoryListing(id: 2, path: "/r/e", entries: [], unreadable: false),
                 DirectoryListing(id: 3, path: "/r/f", entries: [], unreadable: true)])
        #expect(b.unreadableCount == 2)
    }

    @Test func builderNestedListingsPropagateToRoot() {
        let b = ScanTreeBuilder(rootPath: "/r")
        b.apply(rootListing())
        b.apply(DirectoryListing(id: 1, path: "/r/d", entries: [
            ScannedEntry(name: "g", size: 5, directoryID: nil),
            ScannedEntry(name: "h", size: 0, directoryID: 2),
        ], unreadable: false))
        b.apply(DirectoryListing(id: 2, path: "/r/d/h", entries: [
            ScannedEntry(name: "i", size: 7, directoryID: nil),
            ScannedEntry(name: "j", size: 3, directoryID: nil),
        ], unreadable: false))
        let d = b.root.children.first { $0.name == "d" }
        let h = d?.children.first { $0.name == "h" }
        #expect(h?.size == 10 && h?.fileCount == 2)
        #expect(d?.size == 15 && d?.fileCount == 3)
        #expect(b.root.size == 25 && b.root.fileCount == 4)
        #expect(h?.children.allSatisfy { $0.parent === h } == true)
    }
}
