# MacSniffer — parity with WinSniffer

Date: 2026-11-21. Status: chosen by the builder; the user asked for "feature parity with Windows, any that make sense".

The source of truth for the Windows behaviour is `AGENTS.md` and `windows/WinSniffer/*.cs` at commit 74ed92c.

## Features to port

1. **Timestamps in the tooltip.** The scanner captures each entry's creation, modification and last-access time.
   After the pointer stays still for 350 ms, the tooltip appears and shows them as relative ages. Examples are
   "3 days 4 hours ago", "just now", "in 2 hours", and "Unavailable" when missing. They sit below the existing
   path, size and count lines. Any pointer movement hides the tooltip at once, even within the same tile.
   A tree revision during a scan keeps the delay running for the same path.
2. **Unreadable count in the tooltip.** Folders show how many unreadable folders they contain, for example
   "12 unreadable". This comes from an aggregate kept on `FileNode`.
3. **Whole-folder glow.** A hovered folder glows across its full tile, including the nested content. The glow is
   a soft diagonal gradient painted over the tile fills and under the labels. During a scan, the folders on the
   active branch get a warmer, fainter glow. The active branch is the ancestor chain of the directory most
   recently listed. Selection and file-hover outlines are drawn last.
4. **Live filesystem changes.** After a scan completes (not a stopped one), an FSEvents stream watches the root
   with file-level events. Each change is matched against the tree:
   - A path that is in the tree but gone from disk is removed.
   - A path that exists on disk but is missing from the tree is added. A file is read with `lstat`. A folder is
     walked on a background task using `DiskScanner`, and only that folder is walked.
   - An existing file whose allocated size changed is updated.
   - Renames arrive as two paths and are handled by the two rules above.

   Ancestor totals update in place. Restoring an item from the Trash ("Put Back") brings its tile back.
   - **Overflow.** A dropped-events flag (`MustScanSubDirs`, `UserDropped`, `KernelDropped`) or more than 8192
     pending paths stops the watcher. The status bar then says changes are no longer followed and a rescan is
     needed.
   - **Disappearing nodes.** Selection, hover and the context target are cleared when their nodes disappear.
     If the zoomed folder disappears, the view falls back to its nearest surviving ancestor.
   - **Excluded paths.** Events under excluded paths are ignored, and so are events inside the Trash folders
     described in 5.
5. **Trash folders excluded from totals.** A scan never descends into the following folders when they fall
   inside the scanned root:
   - `~/.Trash`;
   - `/.Trashes`;
   - `<volume>/.Trashes`.

   Moving to Trash therefore shrinks the map. The live watcher would otherwise re-add trashed items under
   `.Trash`. The existing "Moved to Trash" readout stays.
6. **Keyboard on the map.**
   - Arrow keys cycle the selection through the visible tiles in paint order, wrapping around. Right and Down
     step forward; Left and Up step back.
   - Return zooms into the selected folder.
   - Esc stops a running scan.
   - ⌘R rescans and ⌘O opens Choose Folder; both are menu commands.
   - Typing in the Filter field must keep working.
7. **Rescan keeps your place.** Rescan remembers the zoomed folder's path. While the new scan builds, the view
   zooms to that path, or its nearest existing ancestor, as soon as that node exists, unless the user has
   navigated in the meantime. History starts fresh.
8. **Trash revalidates identity.** Each node records its device and file id. After the user confirms, and
   before trashing, the path is checked with `lstat`. If the device or inode differ, or the item is now a
   symlink while the node is not, the item is refused with an error ("changed since the scan; rescan first").
9. **Scan a volume.** A "Scan Volume" toolbar menu and File menu list the mounted, browsable local volumes,
   including external drives, by name with their capacity. This mirrors the Windows "Scan drive" menu.
10. **Start from outside.**
    - `MacSniffer <path>` on the command line starts scanning that path.
    - Dropping a folder onto the window starts a scan of it.
    - Dropping a file starts a scan of its parent folder.

## Not ported

- **Details dialog with a text preview.** Quick Look already covers it.
- **Single-row Windows toolbar.** The Mac app keeps its native toolbar.
- **Windows' snapshot-copy publishing.** The Mac app has its own throttled revisions.
- **Depth range 1–6.** The Mac app keeps 1–8.
- **Shift+F10 menu key.** It has no Mac equivalent.
- **Hard-link ownership transfer on removal.** It is an accepted size inaccuracy, already documented.
  However, live additions must not double count a hard link the scan already counted.

## Constraints (unchanged)

- Swift 6 language mode, macOS 14+, no third-party dependencies.
- `swift build` and `swift test` must stay green.
- The app never deletes permanently. Trashing only ever happens through `FileActions.confirmAndTrash`.
- Idle CPU must stay near zero:
  - FSEvents latency is about 1 s;
  - change processing is batched;
  - the tooltip timer exists only while the pointer is over the map;
  - the glow adds no per-frame animation.
- Update `AGENTS.md` (the parity inventory) and `README.md` to describe the new Mac behaviour.
