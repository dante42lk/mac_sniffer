import Foundation
import Testing
@testable import SnifferCore
@testable import MacSniffer

@Suite(.english) struct RelativeAgeTests {
    private let now = 2_000_000_000.0

    @Test func unavailableAndJustNow() {
        #expect(relativeAge(0, now: now) == "Unavailable")
        #expect(relativeAge(now - 0.4, now: now) == "just now")
        #expect(relativeAge(now + 0.9, now: now) == "just now")
    }

    @Test func pastUnits() {
        #expect(relativeAge(now - 1, now: now) == "1 second ago")
        #expect(relativeAge(now - 45, now: now) == "45 seconds ago")
        #expect(relativeAge(now - 60, now: now) == "1 minute ago")
        #expect(relativeAge(now - 125, now: now) == "2 minutes 5 seconds ago")
        #expect(relativeAge(now - 3600, now: now) == "1 hour ago")
        #expect(relativeAge(now - 3600 * 5 - 60, now: now) == "5 hours 1 minute ago")
        #expect(relativeAge(now - 86_400 * 3, now: now) == "3 days ago")
        #expect(relativeAge(now - 86_400 - 7200, now: now) == "1 day 2 hours ago")
        #expect(relativeAge(now - 86_400 * 365, now: now) == "1 year ago")
        #expect(relativeAge(now - 86_400 * (365 * 2 + 1), now: now) == "2 years 1 day ago")
    }

    @Test func futureUsesInPrefix() {
        #expect(relativeAge(now + 90, now: now) == "in 1 minute 30 seconds")
        #expect(relativeAge(now + 86_400 * 2, now: now) == "in 2 days")
    }
}

@MainActor
@Suite(.english) struct TooltipTextTests {
    private let now = 2_000_000_000.0

    @Test func fileLines() {
        let file = FileNode(name: "a.bin", isDirectory: false, size: 1000)
        file.created = now - 120
        file.modified = now - 86_400
        let lines = tooltipLines(for: file, now: now)
        #expect(lines.first == "a.bin")
        #expect(lines.count == 6)
        #expect(lines[2] == "")
        #expect(lines[3] == "Created: 2 minutes ago")
        #expect(lines[4] == "Modified: 1 day ago")
        #expect(lines[5] == "Accessed: Unavailable")
    }

    @Test func folderWithUnreadableDescendants() {
        let root = FileNode(name: "/r", isDirectory: true)
        let locked = FileNode(name: "locked", isDirectory: true)
        root.addChild(locked)
        locked.isUnreadable = true
        let rootLines = tooltipLines(for: root, now: now)
        #expect(rootLines.contains("1 unreadable"))
        let lockedLines = tooltipLines(for: locked, now: now)
        #expect(lockedLines.contains("Can\u{2019}t be read without permission"))
        #expect(!lockedLines.contains("1 unreadable"))
        let plain = FileNode(name: "p", isDirectory: true)
        #expect(!tooltipLines(for: plain, now: now).contains { $0.hasSuffix("unreadable") })
    }
}

@MainActor
@Suite struct ActiveBranchTests {
    private func tree() -> (root: FileNode, a: FileNode, b: FileNode, c: FileNode) {
        let root = FileNode(name: "/r", isDirectory: true)
        let a = FileNode(name: "a", isDirectory: true), c = FileNode(name: "c", isDirectory: true)
        let b = FileNode(name: "b", isDirectory: true)
        root.addChild(a); a.addChild(b); root.addChild(c)
        return (root, a, b, c)
    }

    @Test func ancestorsIncludingItself() {
        let t = tree()
        func id(_ n: FileNode) -> ObjectIdentifier { ObjectIdentifier(n) }
        #expect(activeBranchIdentities(root: t.root, path: "/r/a/b") == [id(t.root), id(t.a), id(t.b)])
        #expect(activeBranchIdentities(root: t.root, path: "/r/a/b/") == [id(t.root), id(t.a), id(t.b)])
        #expect(activeBranchIdentities(root: t.root, path: "/r") == [id(t.root)])
    }

    @Test func stopsAtMissingAndIgnoresOutside() {
        let t = tree()
        #expect(activeBranchIdentities(root: t.root, path: "/r/a/zzz/q").count == 2)
        #expect(activeBranchIdentities(root: t.root, path: "/other").isEmpty)
        #expect(activeBranchIdentities(root: t.root, path: "/rx/a").isEmpty)
        #expect(activeBranchIdentities(root: t.root, path: "").isEmpty)
    }
}
