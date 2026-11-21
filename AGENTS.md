# MacSniffer and WinSniffer

This repository contains native disk-usage viewers. Use this inventory when porting a feature or reviewing parity. Check the implementation for details and update this file when a feature, visual state, shortcut, safety check, or platform difference changes.

## Code map

| Area | macOS | Windows |
| --- | --- | --- |
| Entry point and commands | `Sources/MacSniffer/MacSnifferApp.swift` | `windows/WinSniffer/Program.cs` |
| Scan controls, state, status, and navigation | `ContentView.swift` and `AppModel.swift` | `MainWindow.cs` |
| Filesystem scan and aggregation | `Sources/SnifferCore/DiskScanner.swift`, `ScanTypes.swift`, `ScanTreeBuilder.swift`, `FileNode.swift` | `DiskScanner.cs` contains `ScanNode`, `DiskScanner`, and `NativeFiles` |
| Live filesystem changes | Trash updates the tree locally | `FolderChanges.cs` watches filename and directory changes. `ScanTree.cs` applies the resulting additions and removals. |
| Treemap layout and interaction | `Sources/SnifferCore/TreemapLayout.swift` and `Sources/MacSniffer/TreemapView.swift` | `TreemapView.cs` contains `TreemapLayout` and `TreemapView` |
| File and permission actions | `FileActions.swift` and `FullDiskAccess.swift` | `ShellActions.cs` and the preview dialog in `MainWindow.cs` |
| Checks | `Tests/SnifferCoreTests` and `Tests/MacSnifferTests` | `windows/WinSniffer.Checks` |

## Scan behavior

- Both scan folders or drives in the background, report allocated file bytes and file counts, grow a nested treemap while reading, and keep partial results on Stop. Rescan starts a fresh walk. Tiny tiles and layout-only weights do not change real byte totals.
- Count a hard-linked file's allocated bytes once per scan. macOS keys files by device and inode. Windows keys multi-link files by volume serial and file ID. The path that first encounters a hard link owns its displayed bytes for that scan. A stopped scan and a folder containing hard links can each show sizes that differ from the amount the OS could reclaim.
- macOS uses Darwin `getattrlistbulk` with bounded parallelism, sends parent-before-child directory listings, and updates the UI on a throttled revision. It supports path exclusions, avoids crossing into other volumes, and skips the duplicate `/System/Volumes` traversal when scanning `/` while counting data exposed through firmlinks. Symlink targets are never traversed.
- Windows uses iterative depth-first enumeration, Windows file handles for allocation metadata, and compression information for sparse and compressed files. It skips reparse points, including junctions, mounted folders, symlinks, and cloud placeholders. It marks unreadable entries, including failed metadata reads, and preserves successfully scanned siblings. A pre-cancelled scan leaves the root unread.
- A Windows drive scan excludes the volume's `$Recycle.Bin` directory from treemap totals. The available-space readout still reflects the OS volume capacity. After a scan, a filesystem watcher follows additions, removals, and renames under currently indexed folders. It reads a restored file or walks only its restored folder on a worker thread. A watcher failure is reported in the status bar. Routine writes to existing files still require a rescan for fresh sizes.
- Windows publishes copies of the available tree about every 250 ms. The UI takes the newest copy for the requested folder without sharing the worker's mutable nodes. Copies preserve breadcrumbs and nesting through six levels below that folder and favor the active branch when applying node limits. History and selection use paths to survive snapshot replacement. A folder can show its children as soon as they have been discovered and fit in the chosen depth and rectangle.
- Wide in-progress folders rank only enough entries for the snapshot, using memory proportional to the tile limit. Live updates index child names on first lookup in wide folders, preserve exact case, and sort changed sibling lists once per update batch.
- macOS reports unreadable folder counts, checks Full Disk Access when the window becomes active, offers a dismissible System Settings link, and offers a rescan if access was granted after unreadable folders were encountered. Windows reports unavailable entries and has no equivalent permission prompt.
- macOS refreshes available and total volume capacity and reports bytes moved to Trash. Windows refreshes available space asynchronously in the lower-right status bar and shows an unavailable state when the OS cannot report it. Recycle Bin and Trash contents can continue occupying space until emptied.

## UI and interaction

| Feature | macOS | Windows |
| --- | --- | --- |
| Start a scan | Choose Folder, Scan Disk `/`, Home | Open folder, Scan drive menu, or start `WinSniffer.exe <path>` |
| Toolbar layout | Native toolbar above a separate breadcrumb bar | Scan controls, navigation, name field, depth, and breadcrumbs share one row when room allows. Controls wrap at narrow widths and long breadcrumb paths scroll horizontally. |
| During a scan | Cancel and replace the running scan, or Stop. Navigation remains available while batches arrive. | Navigate, select, open, preview, reveal, and copy paths from live tiles. Recycle, Open folder, Scan drive, and Rescan are enabled when the scan ends. The progress bar estimates completion from discovered folders and reserves 100% for the finished scan. |
| Zoom and open | Double-click folder, or double-click a file to zoom into its parent | Double-click or select and press Enter. Folders open in the treemap and files open with their associated Windows app. |
| Language | English UI | English, Russian, and Windows language detection with English fallback. The toolbar choice persists locally. |
| History and path | Back, Forward, Up, and clickable scrolling breadcrumbs. Fresh scans start at the root. History skips deleted nodes. | Back, Forward, Up, and clickable scrolling breadcrumbs. Rescan restores the prior folder or nearest surviving ancestor using exact names and starts a new history. |
| Selection | Click or right-click the target. Commands that act on the tree check that the target is still live. | Click or right-click a visible tile. Arrow keys cycle through visible tiles. Snapshot replacement clears selection and rechecks the pointer against the new geometry. |
| Depth | 1–8, default 2, with More Detail and Less Detail controls | 1–6, default 2, with a numeric control |
| Name field | Case-insensitive filter dims nonmatching leaves while preserving layout and expanded frames. | Case-insensitive highlighting dims nonmatching leaves while preserving layout and expanded frames. |
| Hover and tooltip | Deepest hit wins. Light hover outline, accent selection outline, and a material tooltip with full path, size, count, and permissions. Tooltip placement adjusts at edges. The context target survives the hover end triggered by opening a menu. | Deepest hit wins. Hovered folders and folders being scanned glow across their full tile, including nested content. File hover and selection have outlines. After 350 ms of stillness, the tooltip shows path, allocated size, counts, skipped or unreadable entries, and relative creation, modification, and last-access ages from scan metadata. Movement hides it immediately, even within the same tile. Scan refreshes preserve the delay for the same path. |
| Shortcuts | Cmd+[ and Cmd+] for history, Cmd+Up for parent, Cmd+− and Cmd+= for depth, Cmd+Y or Space on the focused map for Quick Look, Cmd+Delete on the focused map for Trash | Ctrl+O for folder picker, F5 for rescan, Esc to stop a scan, Shift+F10 or Menu for tile actions, arrows and Enter on the map |

### Treemap rendering

- Layout is squarified and proportional to allocated bytes. Children sit inside an expanded folder under a header and inside its padding. Depth and minimum dimensions determine whether a folder expands or becomes a solid tile. Paint parents before children. On Windows the full-tile glow goes over tile fills and below labels. Draw selection outlines last. Hit-test in reverse paint order. macOS includes a root frame. Windows shows the root in the breadcrumbs and begins the map with its children.
- macOS has native light and dark frosted backdrops, subtle grain, rounded panes, narrow rims and a lit top edge. Solid folders use a three-stop warm sand gradient with dark labels. Files use a three-stop cool slate gradient with light labels. Expanded frames use a translucent warm tint. Unreadable leaves are hatched. Unreadable zero-byte folders share a small weight per parent. Other zero-byte items can be omitted.
- Windows uses a dark surface, warm sand folder tiles, cool slate file tiles, warmer dark expanded frames, rounded corners, and a lit inner edge. Folder rims are heavier than file rims. Skipped and unreadable tiles are hatched. Empty and unavailable entries can get a small layout-only area. A global draw cap and per-parent limit bound large layouts. Tiles too small to support gradients are solid.
- Pointer and selection changes repaint the previous and current tiles. Layout, filter, and scan changes still repaint the map as needed.
- Labels keep the item name ahead of the size. macOS measures text, shortens it, and can middle-ellipsize names. Windows tries progressively smaller fonts, ellipsizes the name when needed, and drops the size when the available line or narrow header cannot fit it. Parent headers and nested content must remain readable during a scan, on resize, and at supported DPI settings.

### File actions and safety

| Action | macOS | Windows |
| --- | --- | --- |
| Reveal | Finder selects the item through `NSWorkspace`. | File Explorer selects the Shell item through its PIDL. |
| Preview | Native Quick Look toggles for the current live selection. | Details dialog with a bounded text preview for regular files. Folder, skipped and unreadable items can still show details. |
| Copy | Absolute path through `NSPasteboard` | Absolute path through the Windows clipboard |
| Recycle | Confirm with name, path, and size. Warn that a stopped scan can undercount. Use OS Trash and update the tree and aggregates in place. Remove a missing item as stale and show an error. | Confirm with path and allocated size. Use the dedicated Shell Recycle Bin transfer on supported fixed local drives. Check item type, reject reparse points in its path, and revalidate identity after confirmation. Remove the tile and adjust ancestor totals in place. Restore in Explorer to bring the item back automatically. Live removal clears stale selection and history, and falls back to a surviving parent if the current folder disappears. |

- Keep cleanup explicit, reversible, and routed through the platform Trash or Recycle Bin. Keep the scan root and in-flight results out of destructive actions. Refresh or resolve stale targets before acting. Do not add permanent deletion or automatic cleanup as a substitute for the platform action.
- Windows popup menus are owned by the window. WinForms still needs their handles and items after invoking `Closed`. Keep menus alive through close and item dispatch, and dispose them with the form. Verify both dismissal and selection when changing them.

## Build, checks, and releases

- macOS uses Swift 6 and macOS 14 or later. Run `swift build`, `swift test`, and `./scripts/bundle.sh` on macOS. The script builds and ad-hoc signs `build/MacSniffer.app`.
- The macOS executable also supports `--snapshot <scanPath> <outPNG>`, with optional `--zoom <relative path>`, `--filter <text>`, `--size WxH`, `--depth N`, and `--appearance dark|light`. It renders a 2× PNG using the live renderer. Default size is 1400×900 and default appearance is dark. Windows has no snapshot command.
- Windows uses .NET 10 and WinForms. Run `dotnet build windows/WinSniffer -c Release` and `dotnet run --project windows/WinSniffer.Checks -c Release`. Add `-- --recycle` to exercise the local Recycle Bin with a disposable fixture.
- For UI changes, exercise the normal entry points with a nested fixture. Check live discovery, Stop and Rescan, small tiles, deep zoom, name highlighting, hover and update states, menu dismissal and selection, and pointer behavior during resize. Verify action targets using fixtures you own.
- `windows/package.ps1` builds portable unsigned, self-contained Windows x64 and ARM64 ZIPs and a SHA-256 manifest. To release, update the project version and `windows/RELEASE_NOTES.md`, push the source commit, then push an annotated `windows-v<version>` tag. The Windows Actions workflow runs the checks and publishes the tagged build. Keep published release tags immutable.
