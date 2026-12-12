# MacSniffer and WinSniffer

Explore disk usage as a treemap. Scan a folder or drive, then zoom into the largest items.

## Windows

Download the portable ZIP for your Windows 11 PC from the [WinSniffer release](https://github.com/dante42lk/mac_sniffer/releases/latest). Choose x64 for Intel or AMD, or ARM64 for Windows on Arm. Extract the ZIP and run `WinSniffer.exe`. The executable bundles the .NET desktop runtime and is unsigned.

From version 1.2.0-rc.2, the **Updates** menu checks GitHub when you ask, installs a newer version, and switches between the latest release and release candidates.

- Pick **Open folder** or **Scan drive**. The overview and counters update during the scan. **Stop** keeps the results collected so far.
- The status bar shows an estimated percentage based on folders discovered so far. Use the **Language** menu for English, Russian, or Windows language detection.
- Double-click a folder to zoom. Use **Back**, **Forward**, **Up**, or the breadcrumb buttons to navigate. The name field highlights matching tiles, and **Depth** controls how many folder levels show at once.
- Double-click a file to open it in its associated Windows app. Navigation, opening, and previewing work during a scan. Recycling becomes available after the scan finishes or stops.
- Right-click a tile to show it in Explorer, copy its path, view its details or a text preview, or move it to the Recycle Bin. Recycling requires confirmation and removes the tile in place. Restoring from the Recycle Bin brings the tile back automatically under watched folders. The Recycle Bin action is available on supported local fixed drives.
- Sizes use allocated file bytes. Hard-linked content contributes its size once per scan. Links, junctions, mount points, and other reparse points are skipped. Unreadable entries are counted and marked on the map when they fit. Very small tiles can be omitted at the current zoom level.

Build and run the smoke checks from PowerShell with the .NET 10 SDK.

```powershell
dotnet build windows/WinSniffer -c Release
dotnet run --project windows/WinSniffer.Checks -c Release
./windows/package.ps1
```

The packaging script writes both Windows ZIPs and their SHA-256 checksums to `dist/windows-release`. To cut a release, update the project version and `windows/RELEASE_NOTES.md`, then push an annotated `windows-v<version>` tag. GitHub Actions checks and packages the tagged commit before publishing the release.

## macOS

Download `MacSniffer-<version>.zip` from the [releases page](https://github.com/dante42lk/mac_sniffer/releases), extract it, and move MacSniffer to Applications. It needs macOS 14 or later. The app is not notarized, so macOS blocks the first launch until you choose **Open Anyway** in System Settings > Privacy & Security. **MacSniffer > Updates** checks GitHub when you ask, installs a newer version, and switches between the latest release and release candidates.

The Swift app is under `Sources/MacSniffer`.

- Pick **Choose Folder**, **Scan Disk**, or **Home**. The **Scan Disk** menu and **File > Scan Volume** list mounted volumes. Or run `MacSniffer <path>`, or drop a folder onto the window. **Stop** (Esc) keeps the results collected so far.
- Double-click a folder to zoom, or select it with the arrow keys and press Return. Use **Back**, **Forward**, **Up**, or the breadcrumbs to navigate. The filter field dims nonmatching tiles, and **More Detail** and **Less Detail** change how many folder levels show.
- Rest the pointer on a tile for its path, size, counts, and ages. Right-click for Finder, Quick Look (Space), copying the path, or moving to the Trash after confirmation.
- After a scan, file changes under the scanned folders are followed live. **Rescan** (Cmd+R) returns to the folder you were viewing.

Use `swift test` to run its tests and `./scripts/bundle.sh` on macOS to build the app bundle. To cut a release, update `macos/VERSION` and `macos/RELEASE_NOTES.md`, then push an annotated `mac-v<version>` tag.
