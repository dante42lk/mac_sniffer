# MacSniffer Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A native macOS app that scans a folder or volume, shows it as a nested labelled treemap (SpaceSniffer style) and lets the user move items to the Trash from the map.

**Architecture:** One Swift package. `SnifferCore` (pure library, unit-tested) holds the file tree, the parallel scanner, the squarified treemap layout and navigation history. `MacSniffer` (SwiftUI executable) owns the tree on the main actor, applies scanner batches to it, draws the layout and performs file actions. The scanner never touches `FileNode`; it emits `Sendable` directory listings that the main actor folds into the tree, so there is no shared mutable state.

**Tech Stack:** Swift 6 (language mode 6), SwiftUI + AppKit, Swift Testing (`import Testing`), SwiftPM. No third-party dependencies.

**Spec:** `docs/superpowers/specs/2026-11-17-mac-sniffer-design.md`

## Global Constraints

- macOS 14+ (`platforms: [.macOS(.v14)]`), Apple Silicon and Intel.
- No third-party dependencies.
- `swift build` and `swift test` must pass with no warnings-as-errors exceptions and no `@preconcurrency`/`nonisolated(unsafe)` escapes except where a task names one.
- Not sandboxed.
- Deletion only ever moves items to the Trash, always after a confirmation naming the item and its size.
- Sizes are allocated bytes on disk; symlinks are never followed; each hard-linked inode is counted once.
- The main thread never does file-system enumeration.
- Sizes are formatted everywhere with `ByteCountFormatter` style `.file`.
- Commit after every task with a conventional-commit message.

## Review Focus

1. A directory that cannot be opened (EACCES/EPERM) → appears in the tree with `isUnreadable == true`, size 0, scan continues. (Task 2 test)
2. A file or directory that disappears mid-scan (ENOENT) → silently skipped, no crash, no hang. (Task 2 test)
3. Zero-size files, empty directories, and a zero-size root in layout → no NaN/infinite/negative rects, no division by zero; zero-size items produce no cells. (Task 3 test)
4. A symlink cycle (`a/loop -> a`) → scan terminates; the link is a leaf file. (Task 2 test)
5. Trashing fails (locked file, permission) → error alert shown, tree and sizes unchanged. (Task 6 test on `AppModel.trash` with an injected failing trasher)

---

## File Structure

```
Package.swift
Sources/SnifferCore/FileNode.swift            tree node + removal
Sources/SnifferCore/ScanTypes.swift           DirectoryListing, ScannedEntry, ScanProgress, ScanOptions
Sources/SnifferCore/ScanTreeBuilder.swift     folds listings into the tree
Sources/SnifferCore/DiskScanner.swift         parallel walk -> AsyncStream of listing batches
Sources/SnifferCore/TreemapLayout.swift       squarified nested layout + hit test
Sources/SnifferCore/NavigationHistory.swift   back/forward stack
Sources/MacSniffer/MacSnifferApp.swift        @main, window, commands
Sources/MacSniffer/AppModel.swift             observable state, scan wiring, navigation, trash
Sources/MacSniffer/ContentView.swift          toolbar, breadcrumb, status bar, empty state
Sources/MacSniffer/TreemapView.swift          Canvas drawing, hover, selection, zoom, context menu
Sources/MacSniffer/FileActions.swift          trash, reveal, Quick Look, copy path
Sources/MacSniffer/FullDiskAccess.swift       detection + prompt
Tests/SnifferCoreTests/*.swift
Tests/MacSnifferTests/AppModelTests.swift
scripts/bundle.sh                             release build -> build/MacSniffer.app
```

---

### Task 1: Package, tree model, tree builder, navigation history

**Files:** Create `Package.swift`, `.gitignore` (`.build/`, `build/`, `.swiftpm/`, `.DS_Store`), `Sources/SnifferCore/{FileNode,ScanTypes,ScanTreeBuilder,NavigationHistory}.swift`, `Sources/MacSniffer/MacSnifferApp.swift` (placeholder window showing "MacSniffer"), `Tests/SnifferCoreTests/{FileNodeTests,ScanTreeBuilderTests,NavigationHistoryTests}.swift`, `Tests/MacSnifferTests/AppModelTests.swift` (one trivial passing test so the target exists).

Package: products/targets `SnifferCore` (library), `MacSniffer` (executableTarget, depends on SnifferCore), `SnifferCoreTests`, `MacSnifferTests` (depends on MacSniffer). `swiftLanguageModes: [.v6]`.

**Interfaces — Produces:**

```swift
// FileNode.swift — main-actor-owned by convention; NOT Sendable.
public final class FileNode {
    public let name: String            // root: the full absolute path; others: last path component
    public let isDirectory: Bool
    public private(set) weak var parent: FileNode?
    public private(set) var children: [FileNode]   // insertion order, unsorted
    public private(set) var size: Int64            // allocated bytes incl. descendants
    public private(set) var fileCount: Int         // non-directory descendants (a file counts itself as 1)
    public internal(set) var isUnreadable: Bool
    public init(name: String, isDirectory: Bool, size: Int64 = 0)
    public var path: String { get }                // joins ancestors' names with "/"; no "//" when root is "/"
    public var url: URL { get }
    public func addChild(_ child: FileNode)        // sets parent, propagates child's size & fileCount to all ancestors
    public func removeFromParent()                 // detaches, subtracts size & fileCount from all former ancestors
    public func isDescendant(of other: FileNode) -> Bool   // true for self
}

// ScanTypes.swift
public struct ScannedEntry: Sendable, Equatable {
    public var name: String
    public var size: Int64              // 0 for directories
    public var directoryID: Int?        // non-nil iff directory; the id its own listing will carry
    public init(name: String, size: Int64, directoryID: Int?)
}
public struct DirectoryListing: Sendable, Equatable {
    public var id: Int                  // root directory is 0
    public var path: String
    public var entries: [ScannedEntry]
    public var unreadable: Bool
    public init(id: Int, path: String, entries: [ScannedEntry], unreadable: Bool)
}
public struct ScanProgress: Sendable, Equatable {
    public var bytes: Int64 = 0; public var files: Int = 0; public var directories: Int = 0
    public var currentPath: String = ""
}
public struct ScanOptions: Sendable {
    public var excludedPaths: Set<String> = []     // absolute paths never descended into or listed
    public var maxConcurrency: Int = 8
    public init()
}

// ScanTreeBuilder.swift
public final class ScanTreeBuilder {
    public let root: FileNode                       // directory node named rootPath
    public private(set) var progress: ScanProgress
    public init(rootPath: String)
    public func apply(_ listing: DirectoryListing)  // unknown id -> ignored
    public func apply(_ batch: [DirectoryListing])
}

// NavigationHistory.swift
public struct NavigationHistory<Element> {
    public init()
    public private(set) var current: Element?
    public var canGoBack: Bool { get }; public var canGoForward: Bool { get }
    public mutating func visit(_ element: Element)        // truncates forward stack
    public mutating func goBack() -> Element?
    public mutating func goForward() -> Element?
    public mutating func reset()
}
```

`ScanTreeBuilder` keeps `[Int: FileNode]` of directories awaiting their listing, removes an id once applied, and updates `progress` (bytes += file sizes, files += file entries, directories += 1, currentPath = listing.path).

- [ ] **Step 1:** Write failing tests:
  - `addChildPropagatesSizeAndCount`: root ← dir `a` ← file `x` (100) and file `y` (50) added after `a` is attached → `root.size == 150`, `root.fileCount == 2`, `a.size == 150`.
  - `removeFromParentSubtracts`: from the tree above remove `a/x` → `root.size == 50`, `root.fileCount == 1`, `x.parent == nil`, `a.children.count == 1`.
  - `pathJoinsAncestors`: root named `/tmp/r`, child `a`, grandchild `b.txt` → `"/tmp/r/a/b.txt"`; root named `/`, child `Users` → `"/Users"`.
  - `builderAppliesOutOfOrderSafeListings`: apply listing 0 (`/r`: file `f` 10, dir `d` id 1), then listing 1 (`/r/d`: file `g` 5, unreadable false) → root.size 15, fileCount 2, `d.size == 5`; progress `bytes 15, files 2, directories 2`.
  - `builderMarksUnreadable`: listing 1 with `unreadable: true`, no entries → `d.isUnreadable == true`, `d.size == 0`.
  - `builderIgnoresUnknownID`: apply listing id 99 → no crash, root unchanged.
  - `historyBackForward`: visit 1,2,3; goBack → 2; goBack → 1; `canGoBack == false`; goForward → 2; visit 9 → `canGoForward == false`, current 9.
- [ ] **Step 2:** `swift test` → fails to compile.
- [ ] **Step 3:** Implement the four files and the placeholder app.
- [ ] **Step 4:** `swift build && swift test` → all pass.
- [ ] **Step 5:** Commit `feat: package scaffold, file tree model and tree builder`.

---

### Task 2: DiskScanner

**Files:** Create `Sources/SnifferCore/DiskScanner.swift`, `Tests/SnifferCoreTests/DiskScannerTests.swift`.

**Interfaces — Consumes:** `ScannedEntry`, `DirectoryListing`, `ScanOptions`, `ScanTreeBuilder` (tests only).

**Produces:**

```swift
public final class DiskScanner: Sendable {
    public init(root: URL, options: ScanOptions = ScanOptions())
    /// Batches of listings; the root's listing (id 0) is in the first batch. A parent's listing is
    /// always delivered before any of its children's. Finishes when the walk completes or after cancel().
    /// May be called once.
    public func listings() -> AsyncStream<[DirectoryListing]>
    public func cancel()
}
```

Behaviour the tests do not fully pin:
- Sizes: allocated size (`st_blocks * 512` from `lstat`/`fts`, or `ATTR_FILE_ALLOCSIZE` via `getattrlistbulk` — implementer's choice; pick the faster one you can make correct).
- Never follow symlinks; a symlink is a file entry with its own allocated size.
- Hard links: a regular file with `st_nlink > 1` contributes its size the first time its `(st_dev, st_ino)` is seen in this scan, and 0 afterwards (lock-protected set).
- Mount points: a directory whose `st_dev` is not in the allowed-device set is omitted entirely. Allowed set = device of the root; and when the root path is exactly `/`, additionally the device of `/System/Volumes/Data` (firmlinked user data), with `/System/Volumes` added to the excluded paths so data is not counted twice.
- `options.excludedPaths` entries are omitted entirely.
- Errors opening a directory with EACCES/EPERM → listing with `unreadable: true`, no entries. ENOENT/ENOTDIR (vanished) → listing with no entries, `unreadable: false`. Per-entry stat failures → entry skipped.
- Work is done off the main thread with at most `options.maxConcurrency` directories in flight; batches are flushed roughly every 50 ms or 256 listings, whichever first.
- `cancel()` stops scheduling new directories promptly and finishes the stream.

Test helper: create a temp tree under `FileManager.default.temporaryDirectory/UUID`, write files with `Data(count:)`, and collect a scan by folding all batches into a `ScanTreeBuilder`. Compare sizes against `lstat().st_blocks * 512` of the created files, not against byte counts.

- [ ] **Step 1:** Write failing tests:
  - `scansNestedTree`: `r/a.bin` (10 000 B), `r/sub/b.bin` (50 000 B), `r/sub/deep/c.bin` (1 B), `r/empty/` → root.fileCount 3; root.size == sum of the three files' allocated sizes; `empty` exists with size 0; node paths match.
  - `parentListingPrecedesChildren`: for the stream of the tree above, every listing id other than 0 was announced as a `directoryID` in an earlier-or-same-batch earlier listing.
  - `doesNotFollowSymlinks`: `r/real/big.bin` (100 000 B) and `r/link -> r/real` → `link` is a non-directory entry; root.fileCount == 2; root.size < 2 × allocated(big.bin).
  - `symlinkCycleTerminates` (Review Focus 4): `r/a/loop -> r/a` → scan finishes; `loop` is a leaf.
  - `countsHardLinksOnce`: `r/one.bin` (40 000 B) hard-linked as `r/two.bin` → root.size == allocated(one.bin); fileCount 2.
  - `unreadableDirectoryIsMarked` (Review Focus 1): `r/locked/` with a file inside, then `chmod 000` → node `locked` has `isUnreadable == true`, size 0; sibling files still counted. Restore permissions in cleanup. Skip the test when running as root.
  - `vanishedDirectoryIsSkipped` (Review Focus 2): scan a root URL that does not exist → stream finishes; root has no children, `isUnreadable == false`.
  - `excludedPathsAreOmitted`: exclude `r/sub` → no `sub` node.
  - `cancelFinishesStream`: 200 directories × 20 files; call `cancel()` after the first batch → the `for await` loop ends within 2 s.
- [ ] **Step 2:** `swift test --filter DiskScannerTests` → fails to compile.
- [ ] **Step 3:** Implement `DiskScanner`.
- [ ] **Step 4:** `swift test` → all pass. Also run a manual sanity check and put the numbers in your report: a throwaway `swift run`-able snippet or test that scans `~/Library` (or the whole home folder), printing elapsed time, file count and total, compared with `du -sk` on the same path (expect within ~2 %).
- [ ] **Step 5:** Commit `feat: parallel disk scanner`.

---

### Task 3: TreemapLayout

**Files:** Create `Sources/SnifferCore/TreemapLayout.swift`, `Tests/SnifferCoreTests/TreemapLayoutTests.swift`.

**Interfaces — Consumes:** `FileNode`.

**Produces:**

```swift
public struct TreemapOptions: Sendable {
    public var headerHeight: CGFloat = 16     // title strip of a directory that shows children
    public var padding: CGFloat = 2           // inset between a directory's border and its children
    public var minChildSide: CGFloat = 3      // children whose rect would have a side below this are not emitted
    public var minSideForChildren: CGFloat = 28 // a directory smaller than this (either side) is drawn as a leaf
    public init()
}
public struct TreemapCell {
    public let node: FileNode
    public let rect: CGRect
    public let depth: Int            // root == 0
    public let showsChildren: Bool   // true: directory drawn as a frame with header; false: solid leaf
}
public enum TreemapLayout {
    /// Paint order: every cell appears after its parent's cell. The root's own cell is first and fills `rect`.
    public static func layout(root: FileNode, in rect: CGRect, options: TreemapOptions = TreemapOptions()) -> [TreemapCell]
    /// Deepest cell containing the point (last match in paint order), or nil.
    public static func hitTest(_ cells: [TreemapCell], at point: CGPoint) -> TreemapCell?
}
```

Algorithm: squarified treemap (Bruls, Huizing, van Wijk) over each directory's children sorted by size descending (sort inside layout; the tree is unsorted). Content rect of a directory = its rect minus header strip on top and `padding` on all sides. Child areas are proportional to `child.size / sum(children sizes)` of the content rect. Zero-size children get no cell. Iterative or recursive is your choice, but a 60-level-deep tree must not overflow the stack and a root with 100 000 children must lay out in well under 100 ms in release.

- [ ] **Step 1:** Write failing tests (use helper that builds trees from a nested literal):
  - `rootFillsRect`: first cell is root with `rect == CGRect(0,0,800,600)`, depth 0.
  - `childrenStayInsideParentContent`: for every cell with a parent cell, `parentContentRect.insetBy(-0.01).contains(cell.rect)`.
  - `siblingsDoNotOverlap`: pairwise intersection area of sibling cells < 0.01.
  - `areasAreProportional`: root with files 600/300/100, options `headerHeight 0, padding 0, minChildSide 0` in 1000×100 → areas 60 000 / 30 000 / 10 000 (±1).
  - `aspectRatiosAreReasonable`: 20 equal files in 800×600 with no header/padding → every cell's `max(w/h, h/w) < 3`.
  - `smallDirectoryIsLeaf`: a directory whose rect is under `minSideForChildren` has `showsChildren == false` and none of its descendants appear.
  - `parentBeforeChildren`: index of each cell > index of its parent's cell.
  - `degenerateInputs` (Review Focus 3): (a) root with size 0 and three zero-size files → exactly one cell (root); (b) directory containing one empty directory and one 10-byte file → no NaN/infinite/negative-size rect anywhere, empty dir has no cell; (c) `rect` of zero size → no crash, all rects finite.
  - `hitTestReturnsDeepest`: point inside a nested file → that file's cell; point in a directory's header strip → the directory's cell; point outside → nil.
  - `deepTreeDoesNotCrash`: 60 nested single-child directories with a file at the bottom, 2000×2000.
- [ ] **Step 2:** `swift test --filter TreemapLayoutTests` → fails to compile.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** `swift test` → all pass.
- [ ] **Step 5:** Commit `feat: squarified treemap layout`.

---

### Task 4: App shell — model, scanning, toolbar, navigation, bundling

**Files:** Create `Sources/MacSniffer/{AppModel,ContentView}.swift`, `scripts/bundle.sh`; modify `Sources/MacSniffer/MacSnifferApp.swift`, `Tests/MacSnifferTests/AppModelTests.swift`.

**Interfaces — Consumes:** `DiskScanner`, `ScanTreeBuilder`, `FileNode`, `NavigationHistory`, `ScanProgress`.

**Produces:**

```swift
enum ScanState: Equatable { case idle, scanning, finished, cancelled }

@MainActor @Observable final class AppModel {
    private(set) var root: FileNode?
    private(set) var zoomNode: FileNode?          // directory currently filling the map; root after a scan starts
    private(set) var scanState: ScanState
    private(set) var progress: ScanProgress
    private(set) var treeRevision: Int            // bumped whenever the tree or its sizes change; views observe this
    private(set) var volumeFreeBytes: Int64?      // volumeAvailableCapacityForImportantUsage of the scanned root
    private(set) var volumeTotalBytes: Int64?
    var filterText: String
    var selection: FileNode?
    var hovered: FileNode?
    var canGoBack: Bool { get }; var canGoForward: Bool { get }; var canGoUp: Bool { get }

    func startScan(_ url: URL)        // cancels any running scan first
    func stopScan()
    func rescan()                     // same root URL
    func zoom(to node: FileNode)      // directories only; records history
    func goBack(); func goForward(); func goUp()
    var breadcrumb: [FileNode] { get } // root ... zoomNode
}
```

Scan wiring: `startScan` creates a `ScanTreeBuilder` and a `DiskScanner`, sets `root`/`zoomNode` immediately, and consumes `listings()` in a main-actor `Task`: apply each batch to the builder, copy `builder.progress`, bump `treeRevision` at most ~5×/s during scanning and once at the end. Cancellation → `.cancelled`, tree kept.

UI (`ContentView`):
- Window min 900×600, title "MacSniffer — <root path>".
- Toolbar: Choose Folder… (`NSOpenPanel`, directories only), Scan Disk (scans `/`), Home (scans home directory), Rescan, Stop (only while scanning), Back, Forward, Up, filter `TextField` ("Filter by name").
- Breadcrumb row under the toolbar: one button per `breadcrumb` element; clicking zooms to it.
- Centre: `TreemapPlaceholderView(model:)` — a named placeholder `View` in `ContentView.swift` that lists the zoom node's children sorted by size (name + formatted size); Task 5 replaces it with `TreemapView(model:)`.
- Status bar: while scanning a `ProgressView` (indeterminate) + "N files, X scanned — <currentPath, middle-truncated>"; when finished "X in N files"; right-aligned "Free: A of B".
- Empty state before the first scan: three large buttons (Scan Disk, Home, Choose Folder…).
- When launched unbundled (`swift run`), call `NSApp.setActivationPolicy(.regular)` and activate so the window comes to front.

`scripts/bundle.sh`: `swift build -c release`, assemble `build/MacSniffer.app/Contents/{MacOS/MacSniffer,Info.plist}` with `CFBundleIdentifier dev.macsniffer.app`, `CFBundleName MacSniffer`, `CFBundlePackageType APPL`, `LSMinimumSystemVersion 14.0`, `NSHighResolutionCapable true`, `CFBundleShortVersionString 0.1.0`; then `codesign --force --sign - build/MacSniffer.app`. Prints the app path.

- [ ] **Step 1:** Write failing `AppModelTests` (all `@MainActor`, each scans a small temp tree and awaits `scanState == .finished` by polling with a 5 s timeout):
  - `scanPopulatesTree`: root.fileCount and size match the temp tree; `zoomNode === root`; `scanState == .finished`.
  - `zoomAndHistory`: zoom to subdirectory `sub` → `zoomNode === sub`, `canGoBack`, `breadcrumb.map(\.name).last == "sub"`; `goBack()` → root; `goForward()` → sub; `goUp()` → root.
  - `zoomIgnoresFiles`: `zoom(to: fileNode)` leaves `zoomNode` unchanged.
  - `rescanReplacesTree`: add a file on disk, `rescan()` → new root object, fileCount + 1, zoom reset to root.
  - `stopScanCancels`: start a scan of a 200-dir tree, `stopScan()` immediately → state becomes `.cancelled` or `.finished` within 2 s, never stuck in `.scanning`.
- [ ] **Step 2:** `swift test --filter AppModelTests` → fails to compile.
- [ ] **Step 3:** Implement model, views, bundle script.
- [ ] **Step 4:** `swift build && swift test` pass; `scripts/bundle.sh` produces `build/MacSniffer.app`; `open build/MacSniffer.app`, scan the home folder, confirm with a screenshot (`screencapture`) that the list fills and the status bar updates. Report what you saw.
- [ ] **Step 5:** Commit `feat: app shell with scanning, navigation and bundling`.

---

### Task 5: TreemapView

**Files:** Create `Sources/MacSniffer/TreemapView.swift`; modify `Sources/MacSniffer/ContentView.swift` (swap the placeholder for `TreemapView(model:)`, delete the placeholder).

**Interfaces — Consumes:** `AppModel` (Task 4), `TreemapLayout.layout/hitTest`, `TreemapCell`, `TreemapOptions`.

**Produces:** `struct TreemapView: View { init(model: AppModel) }` and, for Task 6, a context-menu hook: `TreemapView` calls `model.contextMenuTarget = node` on right-click and attaches `.contextMenu { NodeContextMenu(model: model) }` where `NodeContextMenu` is a stub `View` defined at the bottom of `TreemapView.swift` containing only a disabled "Copy Path" item. Add `var contextMenuTarget: FileNode?` to `AppModel`.

Behaviour:
- Layout is recomputed for `model.zoomNode` when the view size, `zoomNode` or `treeRevision` changes — not on hover. Cache the `[TreemapCell]` in view state.
- Drawing with SwiftUI `Canvas`: directories that show children — tan fill `#E8B77A` frame with a darker header strip `#D99A4E` carrying "name — size" in 11 pt; leaf directories — solid tan; files — blue `#5B9BD5`; unreadable directories — grey `#9A9A9A` with diagonal hatch; 0.5 pt dark border on every cell. Leaf labels: name on the first line, formatted size on the second, centred, 10–11 pt, truncated; no label when the cell is under 36×22 pt.
- Depth is conveyed by nesting only (no per-depth tint).
- Filter: when `filterText` is non-empty, leaf cells whose node name does not contain it (case-insensitive) are drawn at 25 % opacity; the status bar text is unaffected.
- Hover: sets `model.hovered`; hovered cell gets a white 2 pt outline; a floating tooltip near the cursor shows full path, size, and for directories the file count.
- Click selects (`model.selection`, 2 pt accent-colour outline). Double-click on a directory (or on a file → its parent directory if that differs from the zoom node) calls `model.zoom(to:)`. Hit testing uses `TreemapLayout.hitTest`.
- Mouse buttons 4/5 or swipe are not required; ⌘[ ⌘] ⌘↑ menu commands for Back/Forward/Up are (add to `MacSnifferApp` commands).
- Must stay responsive with ~5 000 visible cells: no per-cell SwiftUI views.

- [ ] **Step 1:** Implement the view and swap it in. (Drawing has no unit tests; correctness of geometry is covered by Task 3.)
- [ ] **Step 2:** `swift build && swift test` pass.
- [ ] **Step 3:** `scripts/bundle.sh && open build/MacSniffer.app`, scan the home folder, take screenshots with `screencapture` of: the finished map, a zoomed-in folder, a filter applied. Look at them (Read the PNGs) and fix what is wrong — overlapping text, unreadable labels, missing headers. Report what you saw and attach the screenshot paths.
- [ ] **Step 4:** Commit `feat: treemap view with hover, selection and zoom`.

---

### Task 6: Cleanup actions and Full Disk Access prompt

**Files:** Create `Sources/MacSniffer/{FileActions,FullDiskAccess}.swift`; modify `AppModel.swift`, `TreemapView.swift` (replace the `NodeContextMenu` stub), `ContentView.swift` (banner), `Tests/MacSnifferTests/AppModelTests.swift`.

**Interfaces — Consumes:** `AppModel`, `FileNode.removeFromParent()`, `model.contextMenuTarget`.

**Produces:**

```swift
protocol Trasher: Sendable { func trash(_ url: URL) throws }
struct SystemTrasher: Trasher        // FileManager.default.trashItem(at:resultingItemURL:)

extension AppModel {
    var trasher: any Trasher { get set }          // stored property in the class; default SystemTrasher()
    var lastError: String? { get set }            // shown in an alert by ContentView
    /// Trashes the node's path. On success removes the node from the tree, fixes selection/hover/zoom
    /// (if the zoom node was inside the removed subtree, zoom to the removed node's parent), bumps treeRevision,
    /// and adds the node's size to volumeFreeBytes. On failure sets lastError and changes nothing else.
    func trash(_ node: FileNode)
}
enum FileActions {
    @MainActor static func reveal(_ node: FileNode)      // NSWorkspace.shared.activateFileViewerSelecting
    @MainActor static func quickLook(_ node: FileNode)   // QLPreviewPanel
    @MainActor static func copyPath(_ node: FileNode)    // NSPasteboard.general
}
enum FullDiskAccess {
    static func isGranted() -> Bool        // can list ~/Library/Safari or read ~/Library/Application Support/com.apple.TCC/TCC.db
    @MainActor static func openSettings()  // x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles
}
```

Behaviour:
- Context menu on a cell (never on the scan root itself for Trash): "Move to Trash…", "Reveal in Finder", "Quick Look", "Copy Path", and for directories "Zoom In".
- "Move to Trash…" shows a confirmation alert: title `Move “<name>” to the Trash?`, message `<formatted size> in <path>. You can restore it from the Trash.`, buttons "Move to Trash" (destructive) and "Cancel" (default). ⌘⌫ does the same for the selection; Space does Quick Look for the selection.
- Failure → alert with `lastError`.
- Banner above the map when `!FullDiskAccess.isGranted()` and the scan root is outside the user's home or the finished scan contains unreadable directories: "Some folders can't be read without Full Disk Access." with "Open System Settings" and a dismiss button. Re-check on app activation.

- [ ] **Step 1:** Write failing tests in `AppModelTests`:
  - `trashRemovesNodeAndUpdatesSizes`: scan temp tree, inject a `Trasher` that records the URL and deletes nothing; `trash(sub/b.bin)` → recorded URL is the file's URL; `root.size` decreased by the node's size; `root.fileCount` decreased by 1; `treeRevision` increased; `selection == nil` if it was that node.
  - `trashFailureChangesNothing` (Review Focus 5): injected trasher throws → `lastError != nil`; root.size, fileCount and children unchanged.
  - `trashingZoomedAncestorResetsZoom`: zoom to `sub/deep`, trash `sub` → `zoomNode === root`.
  - `trashRootIsRefused`: `trash(root)` → trasher not called.
  - `systemTrasherMovesFile`: create a temp file, `SystemTrasher().trash(url)` → file no longer exists at the original path (remove it from the Trash in cleanup using the resulting URL if you capture it; otherwise leave it).
- [ ] **Step 2:** `swift test --filter AppModelTests` → fails to compile.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** `swift build && swift test` pass. Bundle, open, create `~/macsniffer-trash-test/junk.bin` (20 MB), scan the home folder, trash that folder through the context menu, verify it is in `~/.Trash` and the map updated; screenshot the confirmation alert and the context menu. Report what you saw.
- [ ] **Step 5:** Commit `feat: trash, reveal, quick look and full disk access prompt`.

---

## Execution notes

- Order: Task 1 → Tasks 2 and 3 in parallel (disjoint files) → 4 → 5 → 6.
- Models: Tasks 2 and 3 on Opus 5.5; Tasks 1, 4, 5, 6 on Sonnet 5.5 at medium effort.
