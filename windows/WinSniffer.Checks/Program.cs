using System.Diagnostics;
using System.Drawing;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
using WinSniffer;

internal static class Program
{
    [STAThread]
    private static void Main(string[] args)
    {
        UiText.SetLanguage("en");
        string fixture = Directory.CreateTempSubdirectory("WinSniffer-").FullName;
        string junction = Path.Combine(fixture, "junction");
        try
        {
            string nested = Directory.CreateDirectory(Path.Combine(fixture, "nested")).FullName;
            string file = Path.Combine(nested, "payload");
            File.WriteAllBytes(file, new byte[70_000]);
            var now = new DateTime(2026, 1, 1, 0, 0, 0, DateTimeKind.Utc);
            File.SetCreationTimeUtc(file, now.AddDays(-365));
            File.SetLastWriteTimeUtc(file, now.AddDays(-2));
            File.SetLastAccessTimeUtc(file, now.AddDays(-1).AddHours(-14));
            string link = Path.Combine(fixture, "hard-link");
            Require(CreateHardLink(link, file, 0), "Create fixture hard link");
            File.WriteAllText(Path.Combine(fixture, "empty"), "");
            string sparse = Path.Combine(fixture, "sparse");
            using (var stream = File.Create(sparse))
            {
                Require(DeviceIoControl(stream.SafeFileHandle, 0x900c4, 0, 0, 0, 0, out _, 0),
                    "Create fixture sparse file");
                stream.SetLength(16 * 1024 * 1024);
            }
            using var process = Process.Start(new ProcessStartInfo("cmd.exe", $"/d /c mklink /J \"{junction}\" \"{nested}\"")
                { UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true })!;
            process.WaitForExit();
            Require(process.ExitCode == 0, "Create fixture junction");

            var result = DiskScanner.Scan(fixture, CancellationToken.None);
            var root = result.Root;
            Require(!result.Stopped && root.Issues == 0, "Complete readable scan");
            var folder = root.Children.Single(node => node.Name == "nested");
            var overview = DiskScanner.CreateProgress(root, folder, nested).Overview;
            var preview = overview.Children.Single(node => node.Name == "nested").Children.Single();
            var hoverText = TreemapView.DescribeHover(preview, now);
            Require(hoverText.Contains("Created: 1 year ago", StringComparison.Ordinal) &&
                hoverText.Contains("Modified: 2 days ago", StringComparison.Ordinal) &&
                hoverText.Contains("Accessed: 1 day 14 hours ago", StringComparison.Ordinal),
                "Display all three filesystem timestamps in the live hover tooltip");
            Require(NativeFiles.TryReadSize(file, File.GetAttributes(file), out long allocated, out _) && allocated >= 70_000,
                "Read allocated bytes");
            Require(root.Files == 4 && root.Bytes == allocated, "Count hard links once and exclude sparse holes and junctions");
            Require(root.Children.Single(node => node.Name == "junction") is { Skipped: true, Files: 0 },
                "Junction is marked skipped");
            Require(DiskScanner.Scan(junction, CancellationToken.None).Root.Skipped, "Skip a junction selected as root");
            var missing = DiskScanner.Scan(Path.Combine(fixture, "missing"), CancellationToken.None).Root;
            Require(missing.Unreadable,
                "Mark an unavailable root");
            Require(TreemapView.DescribeHover(missing, now).Contains("Accessed: Unavailable", StringComparison.Ordinal),
                "Missing timestamps show as unavailable");
            Require(DiskScanner.Scan(fixture, new CancellationToken(true)).Stopped, "Cancellation returns partial result");
            var cancelled = DiskScanner.Scan(Path.Combine(fixture, "missing"), new CancellationToken(true));
            Require(cancelled.Stopped && cancelled.Root.Issues == 0, "Pre-cancelled scan does not access the root");

            var bounds = new Rectangle(20, 30, 700, 440);
            var cells = TreemapLayout.Build(root, bounds, 3);
            Require(cells.Count >= 3 && cells.All(cell => bounds.Contains(cell.Bounds)), "Treemap bounds");
            Require(cells.Any(cell => cell.Node.Skipped), "Skipped tile can be found on the map");
            Require(cells.Where(cell => cell.Depth == 0).SelectMany((left, index) =>
                cells.Where(cell => cell.Depth == 0).Skip(index + 1).Select(right => (left, right)))
                .All(pair => !pair.left.Bounds.IntersectsWith(pair.right.Bounds)), "Sibling tiles do not overlap");
            CheckLiveTreemap(fixture, bounds);
            CheckIncrementalChanges(fixture);
            CheckWideFolder(fixture);
            CheckLocalizedText(fixture);
            CheckUpdates();
            Require(Theme.Resolve("system", systemUsesLight: true) == Theme.Light &&
                Theme.Resolve("system", systemUsesLight: false) == Theme.Dark &&
                Theme.Resolve("dark", systemUsesLight: true) == Theme.Dark &&
                Theme.Resolve("light", systemUsesLight: false) == Theme.Light &&
                Theme.Resolve("unknown", systemUsesLight: true) == Theme.Light,
                "Appearance follows the choice, or the Windows app mode");
            foreach (var palette in new[] { Theme.Dark, Theme.Light })
            {
                Require(Contrast(palette.Text, palette.Chrome) >= 7 && Contrast(palette.Muted, palette.Chrome) >= 4.5 &&
                    Contrast(palette.Muted, Theme.Blend(palette.UnavailableBottom, palette.BackdropBottom,
                        palette.UnavailableBottom.A / 255.0)) >= 4.5 &&
                    Contrast(palette.Text, palette.Field) >= 7,
                    $"Readable text in the {(palette.IsDark ? "dark" : "light")} appearance");
            }
            Require(ShellActions.RunsAsProgram(@"C:\x\Setup.EXE") && ShellActions.RunsAsProgram(@"C:\x\run.ps1") &&
                ShellActions.RunsAsProgram(@"C:\x\link.lnk") && ShellActions.RunsAsProgram(@"C:\x\tool.exe. ") &&
                !ShellActions.RunsAsProgram(@"C:\x\notes.txt") && !ShellActions.RunsAsProgram(@"C:\x\README"),
                "Programs, scripts, and shortcuts ask before they run");

            if (args.Contains("--recycle"))
            {
                string recycle = Path.Combine(fixture, "Recycle-check-" + Guid.NewGuid() + ".txt");
                File.WriteAllText(recycle, "Disposable test file");
                _ = ShellActions.RecycleIdentity(recycle, false);
                ShellActions.Recycle(recycle);
                Require(!File.Exists(recycle), "Recycle moved the disposable file");
            }
            Console.WriteLine("Windows smoke checks passed.");
        }
        finally
        {
            if (Directory.Exists(junction))
                Directory.Delete(junction);
            Directory.Delete(fixture, recursive: true);
        }
    }

    private static void CheckIncrementalChanges(string fixture)
    {
        string watched = Directory.CreateDirectory(Path.Combine(fixture, "live")).FullName;
        string folder = Directory.CreateDirectory(Path.Combine(watched, "a-folder")).FullName;
        string parked = Path.Combine(fixture, "parked-folder");
        string linked = Path.Combine(folder, "linked.dat");
        string separate = Path.Combine(folder, "separate.dat");
        string surviving = Path.Combine(watched, "z-link.dat");
        File.WriteAllBytes(linked, new byte[64 * 1024]);
        File.WriteAllBytes(separate, new byte[32 * 1024]);
        Require(CreateHardLink(surviving, linked, 0), "Create incremental update hard link");

        var tree = new ScanTree(DiskScanner.Scan(watched, CancellationToken.None));
        var original = tree.Find(folder)!;
        var originalLink = tree.Find(linked)!;
        var survivingLink = tree.Find(surviving)!;
        long total = tree.Root.Bytes;
        long linkedBytes = originalLink.Link!.AllocatedBytes;
        long separateBytes = tree.Find(separate)!.Bytes;

        using var changes = new FolderChanges(watched);
        Directory.Move(folder, parked);
        WaitForPath(changes, folder);
        Require(DiskScanner.ReadItem(folder, watched, changes.Token) is null, "Missing path produces a removal");
        Require(tree.Remove(original) && !tree.Contains(originalLink) && tree.Find(folder) is null,
            "Remove folder and mark its descendants stale");
        Require(tree.Root.Bytes == total - separateBytes && tree.Root.Files == 1 && survivingLink.Bytes == linkedBytes,
            "Update ancestor totals and preserve allocation for surviving hard link");

        Directory.Move(parked, folder);
        WaitForPath(changes, folder);
        var restored = DiskScanner.ReadItem(folder, watched, changes.Token)!;
        Require(tree.Add(tree.Root, restored) && tree.Contains(tree.Find(separate)!) &&
            tree.Root.Bytes == total && tree.Root.Files == 3 && tree.Find(linked)!.Bytes == 0,
            "Restore nested files without double-counting an existing hard link");
        Require(!tree.Add(tree.Root, restored), "Duplicate restore does not alter totals");

        string parkedFile = Path.Combine(fixture, "parked-file");
        File.Move(separate, parkedFile);
        WaitForPath(changes, separate);
        Require(tree.Remove(tree.Find(separate)!) && tree.Root.Files == 2, "Remove a single file incrementally");
        File.Move(parkedFile, separate);
        WaitForPath(changes, separate);
        var item = DiskScanner.ReadItem(separate, watched, changes.Token)!;
        Require(tree.Add(tree.Find(folder)!, item) && tree.Root.Bytes == total && tree.Root.Files == 3,
            "Restore a single file and update every ancestor");
        Require(tree.Remove(survivingLink) && tree.Root.Bytes == total && tree.Find(linked)!.Bytes == linkedBytes,
            "Transfer the allocation when the charged link is removed");

        // A write updates the file in place, keeping its node, so selection and history survive.
        long before = tree.Root.Bytes;
        var written = tree.Find(separate)!;
        long writtenBytes = written.Bytes;
        File.WriteAllBytes(separate, new byte[256 * 1024]);
        var grown = DiskScanner.ReadItem(separate, watched, changes.Token)!;
        Require(tree.Update(written, grown.Root) == true && tree.Find(separate) == written &&
            written.Bytes > writtenBytes && tree.Root.Bytes == before + written.Bytes - writtenBytes,
            "Update a written file in place");

        // The old spelling still opens the file after a case-only rename; it must read as removed.
        string renamed = Path.Combine(folder, "SEPARATE.dat");
        File.Move(separate, renamed);
        Require(DiskScanner.ReadItem(separate, watched, changes.Token) is null &&
            DiskScanner.ReadItem(renamed, watched, changes.Token)?.Root.Name == "SEPARATE.dat",
            "A case-only rename reads only the new spelling");
    }

    private static void WaitForPath(FolderChanges changes, string path)
    {
        var timeout = Stopwatch.StartNew();
        while (timeout.Elapsed < TimeSpan.FromSeconds(8) && !changes.Failed)
        {
            if (changes.TakePaths(32).Contains(path, StringComparer.Ordinal))
                return;
            Thread.Sleep(25);
        }
        throw new InvalidOperationException($"No filesystem notification for {path}.");
    }

    private static void CheckLiveTreemap(string path, Rectangle bounds)
    {
        var root = new ScanNode("root", null, true, path) { Bytes = 1_000 };
        var projects = new ScanNode("Projects", root, true) { Bytes = 750 };
        var assets = new ScanNode("Assets", projects, true) { Bytes = 750 };
        var frame = new ScanNode("frame.png", assets, false) { Bytes = 750 };
        var notes = new ScanNode("notes.txt", root, false) { Bytes = 250 };
        root.Children.AddRange([notes, projects]);
        projects.Children.Add(assets);
        assets.Children.Add(frame);

        var progress = DiskScanner.CreateProgress(root, assets, assets.FullPath);
        var cells = TreemapLayout.Build(progress.Overview, bounds, 3);
        Require(cells.Single(cell => cell.Node.Name == "Projects") is { Expanded: true, Node.IsUpdating: true },
            "Show and highlight an updating parent folder");
        Require(cells.Single(cell => cell.Node.Name == "Assets") is { Expanded: true, Node.IsUpdating: true },
            "Show and highlight an updating nested folder");
        Require(cells.Any(cell => cell.Node.Name == "frame.png" && cell.Depth == 2) &&
            cells.All(cell => cell.Node.IsDirectory || !cell.Node.IsUpdating), "Show nested files in live progress");
        frame.Bytes = 950;
        Require(cells.Single(cell => cell.Node.Name == "frame.png").Node.Bytes == 750,
            "Progress uses copies of the worker's mutable nodes");
        var focused = DiskScanner.CreateProgress(root, assets, assets.FullPath, assets, completed: 2, discovered: 5);
        Require(focused.Overview.FullPath == assets.FullPath && focused.Overview.Parent?.FullPath == projects.FullPath &&
            focused.Overview.Children.Single().Name == "frame.png", "Focused scan retains breadcrumbs and local children");
        Require(focused.EstimatedPercent == 40 && (focused with { CompletedFolders = 5 }).EstimatedPercent == 99,
            "Live estimate leaves 100 percent for completed scans");

        // Opening a finished folder off the active branch mid-scan shows that folder and its contents.
        var done = new ScanNode("Done", root, true) { Bytes = 40 };
        var report = new ScanNode("report.txt", done, false) { Bytes = 40 };
        done.Children.Add(report);
        root.Children.Add(done);
        var requested = DiskScanner.FindDirectory(root, done.FullPath);
        var opened = DiskScanner.CreateProgress(root, assets, assets.FullPath, requested).Overview;
        Require(requested == done && opened.FullPath == done.FullPath && opened.Parent?.FullPath == root.FullPath &&
            opened.Children.Single().Name == "report.txt" && !opened.IsUpdating,
            "A folder opened during a scan shows its own contents");
    }

    private static void CheckWideFolder(string path)
    {
        var root = new ScanNode("wide", null, true, path);
        for (int index = 0; index < 1000; index++)
            root.Children.Add(new ScanNode($"file-{index}", root, false) { Bytes = index % 30 });
        var active = new ScanNode("active", root, true);
        root.Children.Add(active);
        var expected = root.Children.Where(node => node != active).OrderByDescending(node => node.Bytes)
            .Take(179).Select(node => node.Name).Append(active.Name);
        var progress = DiskScanner.CreateProgress(root, active, active.FullPath);
        Require(progress.Overview.Children.Select(node => node.Name).SequenceEqual(expected),
            "Bounded snapshot ranking keeps the same order, ties, and active branch");

        DiskScanner.Sort(root);
        var tree = new ScanTree(new ScanResult(root, false, []));
        var last = tree.FindChild(root, "file-999");
        Require(last is not null && tree.Remove(last) && tree.FindChild(root, last.Name) is null,
            "The wide-folder index reflects removals");
        var replacement = new ScanNode("file-999", null, false, Path.Combine(path, "file-999")) { Bytes = 400 };
        Require(tree.Add(root, new ScanResult(replacement, false, [])) && tree.FindChild(root, "file-999") == replacement,
            "The wide-folder index reflects additions before sorting");
        tree.SortChanges();
        Require(root.Children[0] == replacement, "Batch sorting keeps the largest entries first");
        Require(root.Children.Count == 1001 && !root.Children.Contains(last!) && last!.Detached,
            "Removed children leave the folder list when the batch is applied");

        // Removing most of a wide folder in one batch stays linear.
        var wide = new ScanNode("many", null, true, Path.Combine(path, "many"));
        for (int index = 0; index < 60_000; index++)
            wide.Children.Add(new ScanNode($"f{index}", wide, false) { Bytes = 1, Files = 1 });
        wide.Bytes = wide.Files = 60_000;
        var manyTree = new ScanTree(new ScanResult(wide, false, []));
        var clock = Stopwatch.StartNew();
        foreach (var child in wide.Children.Take(50_000).ToList())
            manyTree.Remove(child);
        manyTree.SortChanges();
        Require(wide.Children.Count == 10_000 && wide.Files == 10_000 && clock.ElapsedMilliseconds < 2000,
            "Bulk removal from a wide folder is fast");
    }

    private static void CheckUpdates()
    {
        static AppVersion Version(string text) => AppVersion.Parse(text) ?? throw new InvalidOperationException(text);
        Require(Version("1.2.0-rc.2").CompareTo(Version("1.2.0-rc.10")) < 0 && Version("1.2.0-rc.10").CompareTo(Version("1.2.0")) < 0 &&
            Version("1.10.0").CompareTo(Version("1.9.9")) > 0 && Version("1.2.0+abc").ToString() == "1.2.0" &&
            AppVersion.Parse("1.2") is null && AppVersion.Parse("1.2.0-beta") is null, "Order release and candidate versions");

        static string Release(string tag, bool preview, bool draft = false, string host = "https://github.com/dante42lk/mac_sniffer") =>
            $$"""{"tag_name":"{{tag}}","prerelease":{{(preview ? "true" : "false")}},"draft":{{(draft ? "true" : "false")}},"assets":[""" +
            string.Join(',', new[] { $"WinSniffer-{tag["windows-v".Length..]}-win-x64.zip", "SHA256SUMS.txt" }.Select(name =>
                $$"""{"name":"{{name}}","browser_download_url":"{{host}}/releases/download/{{tag}}/{{name}}"}""")) + "]}";
        string listing = "[" + string.Join(',', Release("windows-v1.1.1", false), Release("windows-v1.2.0-rc.2", true),
            Release("windows-v1.3.0", false, draft: true), Release("windows-v9.0.0", false, host: "https://example.com"),
            """{"tag_name":"mac-v8.0.0","prerelease":false,"draft":false,"assets":[]}""") + "]";
        Require(Updater.Choose(listing, candidates: false, "win-x64")?.Version == Version("1.1.1"), "Latest channel skips candidates, drafts, and foreign files");
        Require(Updater.Choose(listing, candidates: true, "win-x64")?.Version == Version("1.2.0-rc.2"), "Candidate channel picks the candidate");
        Require(Updater.Choose("[" + Release("windows-v1.2.0-rc.2", true) + "," + Release("windows-v1.2.0", false) + "]", true, "win-x64")?.Version ==
            Version("1.2.0"), "Candidate channel moves on to the full release");
        Require(Updater.Choose(listing, true, "win-arm64") is null, "A release without this architecture is not offered");

        string folder = Directory.CreateTempSubdirectory("WinSniffer-update-check-").FullName;
        try
        {
            string executable = Path.Combine(folder, "Renamed.exe"), archive = Path.Combine(folder, "update.zip");
            File.WriteAllText(executable, "old");
            using (var zip = System.IO.Compression.ZipFile.Open(archive, System.IO.Compression.ZipArchiveMode.Create))
            using (var writer = new StreamWriter(zip.CreateEntry("WinSniffer.exe").Open()))
                writer.Write("new");
            string hash = Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(File.ReadAllBytes(archive))).ToLowerInvariant();
            Updater.Verify(archive, "a.zip", $"{hash}  a.zip\r\n");
            bool refused = false;
            try { Updater.Verify(archive, "a.zip", $"{new string('0', 64)}  a.zip\n{hash}  b.zip\n"); }
            catch (InvalidDataException) { refused = true; }
            Require(refused, "Refuse a download whose checksum does not match");
            Updater.Replace(archive, executable);
            Require(File.ReadAllText(executable) == "new" && File.ReadAllText(executable + ".old") == "old" &&
                !File.Exists(executable + ".new"), "Swap the new version in");
            Updater.CleanUpAsync(executable).GetAwaiter().GetResult();
            Require(!File.Exists(executable + ".old") && File.Exists(executable), "Remove the previous version after an update");

            File.Delete(archive);
            using (var zip = System.IO.Compression.ZipFile.Open(archive, System.IO.Compression.ZipArchiveMode.Create))
                zip.CreateEntry("other.txt");
            refused = false;
            try { Updater.Replace(archive, executable); }
            catch (InvalidDataException) { refused = true; }
            Require(refused && File.ReadAllText(executable) == "new", "A bad archive leaves the app in place");
        }
        finally
        {
            Directory.Delete(folder, recursive: true);
        }
    }

    // WCAG contrast ratio between two opaque colours.
    private static double Contrast(Color first, Color second)
    {
        static double Luminance(Color color)
        {
            static double Channel(int value)
            {
                double c = value / 255.0;
                return c <= 0.03928 ? c / 12.92 : Math.Pow((c + 0.055) / 1.055, 2.4);
            }
            return 0.2126 * Channel(color.R) + 0.7152 * Channel(color.G) + 0.0722 * Channel(color.B);
        }
        double a = Luminance(first), b = Luminance(second);
        return (Math.Max(a, b) + 0.05) / (Math.Min(a, b) + 0.05);
    }

    private static void CheckLocalizedText(string path)
    {
        try
        {
            UiText.SetLanguage("ru");
            var node = new ScanNode("sample", null, true, path) { Files = 22 };
            Require(UiText.T("Open folder") == "Открыть папку" && UiText.T("Unhandled text") == "Unhandled text",
                "Russian translations fall back for untranslated text");
            Require(TreemapView.Describe(node).Contains("22 файла", StringComparison.Ordinal) &&
                UiText.Unit(11, "file") == "11 файлов", "Russian count forms in tooltip text");
            Require(ScanNode.FormatSize(1536) == "1,5 KiB", "Localized decimal separator");
        }
        finally
        {
            UiText.SetLanguage("en");
        }
    }

    private static void Require(bool condition, string check)
    {
        if (!condition)
            throw new InvalidOperationException(check);
    }

    [DllImport("kernel32.dll", EntryPoint = "CreateHardLinkW", ExactSpelling = true, CharSet = CharSet.Unicode)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CreateHardLink(string newName, string existingName, nint reserved);

    [DllImport("kernel32.dll", ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool DeviceIoControl(SafeFileHandle file, uint control, nint input, uint inputLength,
        nint output, uint outputLength, out uint returned, nint overlapped);
}
