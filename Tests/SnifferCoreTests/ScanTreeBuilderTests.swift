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
}
