# MacSniffer Windows-parity plan

Spec: `docs/superpowers/specs/2026-11-21-windows-parity-design.md` (the binding authority). The Windows reference
code is in `windows/WinSniffer/`. The parity inventory is `AGENTS.md`.

## Global Constraints

- Swift 6 language mode, macOS 14+, no third-party dependencies, and no new compiler warnings.
- `swift build` and `swift test` pass after every task. Every task adds Swift Testing tests (`import Testing`)
  for its testable logic.
- `FileNode` stays main-actor-owned and non-Sendable. Scanner types stay `Sendable`.
- Trashing only happens through `FileActions.confirmAndTrash` → `AppModel.trash(_:)`. Nothing ever deletes
  permanently.
- Idle CPU must stay near zero:
  - no timers or animations run while nothing is happening;
  - FSEvents latency is 1.0 s;
  - change batches are applied on the main actor at most once per event callback.
- Keep the existing safety guards:
  - `isLive`;
  - an absolute path;
  - not the root;
  - no scan running.
- Each task ends with one or more commits on branch `feat/windows-parity`. Commit messages end with
  `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Never push.
- The offscreen renderer (`--snapshot`) must keep working. It is the only way to visually check rendering
  (screen capture is unavailable to agents).

## Task 1: Scanner metadata and Trash exclusion (SnifferCore)

Spec items 1, 2, 5 and the data needed for 8.

**`DiskScanner` changes.**
- Request `ATTR_CMN_CRTIME`, `ATTR_CMN_MODTIME` and `ATTR_CMN_ACCTIME` in the `getattrlistbulk` request.
  Each is a `struct timespec` and appears in attribute-bit order. Check the order against `<sys/attr.h>`; the
  existing parser relies on it.
- Carry the three times, plus the existing `device` and `fileID`, through `ScannedEntry`. Store the times as
  `Double` seconds since 1970. Use 0 to mean unavailable.

**`FileNode` changes.**
- Add `created`, `modified` and `accessed` (`Double`, 0 means unknown).
- Add `device` (`Int32`/`dev_t`) and `fileID` (`UInt64`), with 0 meaning unknown.
- Add `unreadableCount`: the number of unreadable directories in this subtree, counting itself. It propagates
  like `size` and `fileCount` through `addChild`, `addChildren` and `removeFromParent`, and also when
  `isUnreadable` gets set by `ScanTreeBuilder`.
- `ScanTreeBuilder` fills all of these.
- The root's own times and identity come from `lstat` of the root path, done once when the builder starts, or
  wherever the root node is created.

**Trash exclusion.**
- When building the excluded set, the scanner adds:
  - `<home>/.Trash`;
  - `<root>/.Trashes`, if the root is a volume root (`/`, or a mount point);
  - `/.Trashes` and `/System/Volumes/Data/.Trashes` when scanning `/`.
- An explicit `ScanOptions.excludesTrash = true` (the default) controls this, so tests can turn it off.
  `ScanOptions` gains the flag. The home directory can be injected for tests, for example
  `ScanOptions.homeDirectory`.

**Live-addition support for Task 2.**
- `ScanOptions` gains `knownHardLinks: Set<HardLinkKey>`, where `HardLinkKey` is a public Sendable
  struct holding the device and inode. These keys seed the seen-set, so a sub-scan does not count a link the
  main scan already counted.
- `DiskScanner` exposes `seenHardLinks() -> Set<HardLinkKey>` after the stream finishes.
- `ScanTreeBuilder` (or a new small helper) can build a detached subtree from a sub-scan's listings, with the
  sub-scan root as a fresh `FileNode` named by its last path component. That subtree can then be attached
  with `addChild`.

**Tests:**
- times are non-zero, and `modified` matches a file whose mtime was set with `utimes`;
- `device` and `fileID` match `lstat`;
- `unreadableCount` aggregates and decreases on removal;
- the home `.Trash` is excluded when the flag is on and included when it is off (use a temp fake home);
- a hard link known to the scanner is not counted again.

## Task 2: Live filesystem changes (SnifferCore + AppModel)

Spec item 4. This is the hardest task.

**`FolderWatcher` (in SnifferCore, using CoreServices FSEvents).**
- Takes the root path and a set of ignored path prefixes (the scanner's excluded paths and Trash folders).
- Uses the flags `kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer |
  kFSEventStreamCreateFlagWatchRoot`, with `kFSEventStreamCreateFlagUseCFTypes` if convenient.
- Latency is 1.0 s, delivered on a private serial dispatch queue.
- Delivers batches of de-duplicated absolute paths through an `AsyncStream<WatcherEvent>`. `WatcherEvent` is
  either `.changed([String])` or `.overflow`.
- `.overflow` is sent, and the watcher stops, on `MustScanSubDirs`, `UserDropped` or `KernelDropped`, on
  `RootChanged`, or when one callback has more than 8192 paths.
- Stops cleanly on `stop()` and on deinit.

**Pure tree reconciliation.** This lives in SnifferCore, for example `TreeChanges` / `ScanTree`, and is unit
tested without FSEvents.
- `find(path:)` walks the tree from the root by path components.
- `plan(for paths:)` probes the disk with `lstat` and returns operations:
  - `.remove(node)` for a path that is in the tree but missing on disk;
  - `.addFile(parent, entry)` for a regular file or symlink missing from the tree whose parent node exists,
    is a live directory and is not unreadable;
  - `.addFolder(parent, path)` for a directory missing from the tree, under the same condition;
  - `.resize(node, newAllocatedSize, times)` for a file whose allocated size changed.
- When a path's parent is not in the tree either, the nearest existing ancestor gets `.addFolder` for the
  topmost missing component. Paths are processed shortest first, so an added folder covers its descendants.
- Hard links: a file with `st_nlink > 1` whose (dev, ino) is already in the known set is added with size 0.
- Files use `st_blocks * 512` as the allocated size, which matches the scanner's `ATTR_FILE_ALLOCSIZE` closely
  enough.
- Resizing a node needs a `FileNode` API that sets the size and propagates the delta. Add one, for example
  `setSize(_:)`.

**`AppModel` integration.**
- When a scan completes normally (not stopped and not cancelled), start a watcher on the root. Stop it on a
  new scan, a rescan, Stop, or `deinit`.
- For each `.changed` batch:
  - compute the plan;
  - apply removes and resizes immediately on the main actor;
  - for each `.addFolder`, run a `DiskScanner` sub-scan on a background task, seeded with the known hard links.
    Then build the detached subtree, re-check that the parent is still live and still lacks a child of that
    name, and attach it;
  - bump `treeRevision` once per applied batch.
- Generation tokens fence off stale results from a previous scan.
- When nodes disappear:
  - clear `selection`, `hovered` and `contextMenuTarget` if they were removed;
  - if `zoomNode` was removed, zoom to its nearest surviving ancestor (do not push history);
  - history already skips dead nodes; verify that.
- Our own `trash(_:)` already removes the node. The later FSEvents removal for that path must be a no-op.
- On `.overflow`, set `liveUpdatesStopped = true`. `ContentView`'s status bar then shows "Changes are no
  longer followed — Rescan to refresh". Show nothing while the watcher is healthy.

**Tests (pure plan logic and AppModel application, using a fake watcher or by calling the apply method
directly):**
- create a file → added and ancestors grow;
- delete → removed;
- rename → old path removed and new path added;
- create a nested folder tree → one `.addFolder`;
- grow a file → resized;
- delete the zoomed folder → zoom falls back to its parent;
- a path inside an excluded or Trash folder is ignored;
- a known hard link is not double counted.

One real FSEvents smoke test with a short timeout is welcome, but it must not be flaky. If it can't be made
reliable, skip it.

## Task 3: Tooltip delay, ages, unreadable count, folder glow (TreemapView)

Spec items 1, 2 and 3. Rendering lives in `Sources/MacSniffer/TreemapView.swift`.

**Tooltip.**
- It currently shows immediately on hover. It must now appear after 350 ms of pointer stillness and hide on
  any movement, even within the same tile.
- Use a cancellable `Task` started by the hover handler, not a repeating timer.
- If the tree revision changes while the pointer stays on the same path, keep the pending or visible state.
- Add these lines:
  - `"N unreadable"` for folders with `unreadableCount > 0` (for an unreadable folder itself, the existing
    wording stays);
  - a blank line, then `Created: …`, `Modified: …` and `Accessed: …`.
- Ages use a pure, unit-tested function, for example `relativeAge(_ timestamp: Double, now: Double) -> String`.
  Port the Windows `FormatAge` rules:
  - "Unavailable" for 0;
  - "just now" for less than 1 s;
  - `years+days`, `days+hours`, `hours+minutes` or `minutes+seconds`, with each pair dropping a zero remainder,
    otherwise `seconds`;
  - singular and plural forms;
  - "ago" for the past and an "in " prefix for the future.

**Glow.**
- Draw it in the base layer, after fills and before labels, or in a separate equatable layer if that keeps
  redraws cheap.
- **Hover glow.** The hovered directory cell gets a full-tile diagonal gradient. It is a soft light glow
  (Windows: 0xFFF0D4, alpha about 26 → 67 → 31 out of 255) clipped to the pane's rounded shape.
- **Scan glow.** During a scan, folders on the active branch get a warmer, fainter glow (Windows: 0xFFC475,
  alpha 16 → 48 → 22). The active branch is the ancestors of the most recently listed directory path; the model
  can expose an `activeBranch: Set<ObjectIdentifier>` updated on throttle ticks.
- **Overlay order.** Selection and file hover keep their outlines, drawn last. The existing outline overlay
  for hovered folders may stay, but the glow is the main folder-hover cue.
- **Snapshot.** The `--snapshot` renderer gains an optional `--hover <relative path>` flag to render the glow.
  Check the PNG visually (by reading the image) in both appearances.

**Tests:**
- `relativeAge` cases;
- tooltip text composition (make the composition a pure function);
- the active-branch computation.

## Task 4: Keyboard, rescan restore, trash revalidation

Spec items 6, 7 and 8.

**Keyboard.**
- On the focused map:
  - arrow keys step `selection` through the visible cells in paint order. Right and Down go forward; Left and
    Up go back. It wraps around. With no selection, the first step picks the first or last cell;
  - Return zooms into the selected directory (one that is not unreadable).
- Esc stops a running scan.
- Add menu commands: "Rescan" (⌘R) and "Choose Folder…" (⌘O), placed in the File menu, replacing or after
  `.newItem`.
- Key handling must not steal keys from the Filter TextField. Use `.onKeyPress` on the focused map, or gate
  menu commands with `treemapFocused` like ⌘⌫ already is.
- The visible-cell ordering logic is a pure function on `[TreemapCell]` and is unit tested.

**Rescan restore.**
- `rescan()` records the zoomed node's path components relative to the root.
- As listings arrive, and once more at completion, if the user has not navigated since the rescan started,
  zoom to the deepest existing node along that path.
- History starts fresh.
- Test this with a fixture through AppModel.

**Trash revalidation.**
- In `AppModel.trash(_:)`, after the existing guards and before calling the trasher, `lstat` the path.
- Refuse when the device or inode differ from the node's (where the node's are known, non-zero), or when the
  type changed (for example a directory node is now a symlink). Set `lastError` to
  "“name” changed since the scan; rescan first." and do not trash.
- Test this with a fixture where the file is replaced after the scan.

## Task 5: Scan Volume menu, command-line path, drop to scan, docs

Spec items 9 and 10, plus the documentation.

**Scan Volume menu.**
- Shows mounted local browsable volumes. Use `FileManager.mountedVolumeURLs(includingResourceValuesForKeys:
  options: [.skipHiddenVolumes])` and keep those with `volumeIsBrowsable` and `volumeIsLocal`.
- Each item reads "Name — 494 GB" and scans the volume URL. The startup volume maps to `/`.
- Put it in the toolbar, replacing or beside "Scan Disk", as a `Menu`, and in the File menu.
- The empty state's "Scan Disk" button stays.
- The volume listing helper is pure enough to unit test its filtering and naming.

**Command line.** `MacSniffer <path>`: the first non-flag argument that is an existing directory starts a scan
on launch. `--snapshot` handling is unchanged.

**Drop to scan.** Dropping a file URL onto the window: a directory scans itself, a file scans its parent. Use
`.dropDestination(for: URL.self)` or `.onDrop`, and show a subtle highlight while targeted.

**Docs.**
- Update `AGENTS.md` to the new Mac behaviour in every table row and bullet affected by Tasks 1–5: scan
  behaviour, live changes, hover/tooltip, shortcuts, start a scan, file actions/recycle, and the snapshot
  `--hover` flag.
- Update the macOS section of `README.md` with a short usage list like the Windows one.
