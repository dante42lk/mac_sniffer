# MacSniffer — design

Date: 2026-11-17. Status: approved by the user in conversation.

## Intent

A macOS disk-usage visualiser in the spirit of SpaceSniffer (Windows): scan a
folder or volume, show it as a nested, labelled treemap, and let the user free
space directly from the map. The goal is to make cleaning a full disk easy: the
biggest items must be obvious at a glance and removable in two clicks.

## Goals

- Scan a chosen folder or whole volume quickly, in the background, with the
  treemap filling in live and a progress indicator.
- Nested treemap: rectangles labelled with name and size; folders and files in
  different colours (folders tan/orange, files blue, as in SpaceSniffer);
  nested folders drawn inside their parent with a header strip.
- Navigation: double-click a folder to zoom in; back / forward / up buttons;
  clickable breadcrumb path.
- Cleanup from the context menu: Move to Trash (with confirmation), Reveal in
  Finder, Quick Look, Copy Path. After trashing, the map and sizes update
  without a rescan.
- Hover tooltip with full path, size, item count. Name filter box. Free-space
  readout for the scanned volume.
- Unreadable folders are shown as such (distinct style), never silently dropped.
- Prompt for Full Disk Access when protected folders cannot be read, with a
  button that opens the right System Settings pane.

## Non-goals (first version)

- Duplicate finder, automatic "junk" suggestions, cleaning presets.
- App Store distribution, sandboxing, notarisation.
- Permanent deletion. Deletion only ever moves items to the Trash.

## Anti-goals

- Never delete anything without an explicit confirmation naming the item and
  its size.
- Never report sizes that double-count hard links or follow symlinks.
- The UI must never freeze during a scan of a full home directory.

## Constraints

- macOS 14+, Apple Silicon and Intel. Swift 6 toolchain (Swift 6.4, Xcode 27.2
  installed). No third-party dependencies.
- Not sandboxed (needs to read arbitrary paths).
- Must build and test from the command line (`swift build`, `swift test`) so
  agents can verify their work; an `.app` bundle is produced by a script.

## Approaches considered

1. **Native Swift + SwiftUI shell with a custom-drawn treemap (chosen).** Fast
   scanning via POSIX APIs, small binary, native Trash / Quick Look / Finder
   integration. Costs: treemap drawing and hit-testing written by hand.
2. **Electron or Tauri with a web treemap (d3).** Quicker UI, but scanning
   millions of files and holding the tree in JS is slow and memory-hungry, and
   the app is heavy. Rejected.
3. **Wrap an existing CLI scanner (`du`/`dust`) in a UI.** Less code, but no
   live progress, weaker error reporting, extra dependency. Rejected.

## Architecture (the builder's calls unless noted)

Swift package with two targets:

- `SnifferCore` (library, no UI imports, unit-tested)
  - `FileNode`: reference-type tree node — name, parent (unowned/weak),
    children, `size` (allocated bytes), `isDirectory`, `isUnreadable`,
    `fileCount`. Children kept sorted by size descending once a directory is
    complete.
  - `Scanner`: parallel directory walk using `fts`/`getattrlistbulk` or
    `FileManager` enumeration with resource keys. Uses allocated size
    (`totalFileAllocatedSize`), does not follow symlinks, counts each hard-linked
    inode once, does not cross into other mounted volumes when scanning a
    volume root, skips firmlink duplicates (`/System/Volumes/Data` when
    scanning `/`). Cancellable. Publishes throttled progress (bytes, files,
    current path) and partial tree snapshots safe to read from the main thread.
  - `TreemapLayout`: squarified treemap. Pure function from (node, rect,
    options) to a flat list of `TreemapCell { node, rect, depth, isHeader }`.
    Nesting with header strip and padding; stops descending when a cell is
    below a minimum pixel size; groups tiny leftovers into nothing (they just
    are not drawn).
  - `TreeMutations`: remove a node and propagate size/count deltas to
    ancestors.
- `MacSniffer` (executable, SwiftUI + AppKit where needed)
  - `AppModel` (`@Observable`, main actor): scan state, root, current zoom
    node, navigation history, filter text, selection.
  - `TreemapView`: draws cells with SwiftUI `Canvas` (or an `NSView` if hit
    testing / context menus need it); hover, selection, double-click zoom,
    context menu.
  - Toolbar: choose folder, scan volume, rescan, stop, back / forward / up,
    filter field, progress and free-space readout. Breadcrumb bar under it.
  - `FileActions`: trash via `FileManager.trashItem`, reveal via
    `NSWorkspace.activateFileViewerSelecting`, Quick Look via `QLPreviewPanel`,
    copy path via `NSPasteboard`.
  - Full Disk Access detection (probe a protected path) and prompt.
- `scripts/bundle.sh`: builds release and assembles `MacSniffer.app` with an
  `Info.plist`.

## Left to the builder

Exact colours, fonts, animation, throttling intervals, concurrency primitives,
and whether the treemap view is `Canvas` or `NSView`.
