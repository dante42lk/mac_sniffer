**Release candidate.** This build compiles and passes the automated checks on Windows, but nobody has tried its interface by hand yet. Use [WinSniffer 1.1.1](https://github.com/dante42lk/mac_sniffer/releases/tag/windows-v1.1.1) if you want the last full release.

New in WinSniffer 1.2.0:

- Updates menu. Check GitHub for a new version, install it, and switch between full releases and release candidates. Version 1.2.0-rc.1 and older have to be replaced by hand once.
- Light appearance. The Appearance menu offers Use Windows setting, Light, and Dark, and switches without a restart.
- Tiles follow the macOS version: matching glass frames, rims, spacing, and grain, with hatching on unreadable and skipped items.
- Drop a folder on the window to scan it.
- The Scan drive menu lists your home folder, drive names, and sizes.
- Shortcuts: Alt+Left and Alt+Right for history, Alt+Up for the parent folder, Ctrl+− and Ctrl+= for depth. On the selected tile, Space previews, Ctrl+C copies the path, and Delete moves it to the Recycle Bin after confirmation.
- Depth goes up to 8 levels.
- The status bar shows free and total space and how much you moved to the Recycle Bin. The title bar names the scanned folder.
- Opening a program, script, installer, or shortcut asks first.

Fixed:

- File sizes update on the map when files change.
- Renaming an item by letter case only no longer shows it twice.
- Deleting many files at once updates the map much faster.
- Slow or disconnected drives no longer freeze the Scan drive menu.

Download the x64 or ARM64 ZIP, extract it, and run `WinSniffer.exe` on Windows 11. The portable build bundles .NET and is unsigned. SHA-256 checksums are included.
