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
            Require(hoverText.Contains("Creation: 1 year ago", StringComparison.Ordinal) &&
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
