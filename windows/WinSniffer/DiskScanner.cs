using System.IO.Enumeration;
using System.Diagnostics;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace WinSniffer;

internal readonly record struct FileTimes(DateTime Created, DateTime Modified, DateTime Accessed);

internal sealed class ScanNode(string name, ScanNode? parent, bool isDirectory, string? rootPath = null)
{
    public string Name { get; } = name;
    public ScanNode? Parent { get; } = parent;
    public string FullPath => rootPath ?? Path.Combine(Parent!.FullPath, Name);
    public bool IsDirectory { get; } = isDirectory;
    public bool Skipped { get; set; }
    public bool Unreadable { get; set; }
    public bool IsUpdating { get; init; }
    public FileTimes Times { get; init; }
    public long Bytes { get; set; }
    public long Files { get; set; }
    public long Issues { get; set; }
    public List<ScanNode> Children { get; } = [];

    public static string FormatSize(long bytes)
    {
        string[] units = ["B", "KiB", "MiB", "GiB", "TiB", "PiB", "EiB"];
        double value = bytes;
        int unit = 0;
        while (value >= 1024 && unit < units.Length - 1)
        {
            value /= 1024;
            unit++;
        }
        return unit == 0 ? $"{bytes:N0} B" : $"{value:0.#} {units[unit]}";
    }
}

internal record ScanProgress(ScanNode Overview, string CurrentPath);
internal record ScanResult(ScanNode Root, bool Stopped);

internal static class DiskScanner
{
    private record Entry(string Name, FileAttributes Attributes, FileTimes Times);

    private sealed record DirectoryFrame(ScanNode Node, string Path, IEnumerator<Entry> Entries) : IDisposable
    {
        public void Dispose() => Entries.Dispose();
    }

    private static readonly EnumerationOptions Options = new()
    {
        AttributesToSkip = 0,
        IgnoreInaccessible = false,
        BufferSize = 64 * 1024
    };

    public static ScanResult Scan(string path, CancellationToken cancellation, Action<ScanProgress>? report = null)
    {
        path = Path.TrimEndingDirectorySeparator(Path.GetFullPath(path));
        var root = new ScanNode(Path.GetFileName(path) is { Length: > 0 } name ? name : path, null, true, path);
        if (cancellation.IsCancellationRequested)
            return new ScanResult(root, Stopped: true);

        var seen = new HashSet<NativeFiles.FileIdentity>();
        var frames = new Stack<DirectoryFrame>();
        var clock = Stopwatch.StartNew();
        Open(root, path);

        try
        {
            while (frames.TryPeek(out var current) && !cancellation.IsCancellationRequested)
            {
                Entry? entry = null;
                try
                {
                    if (current.Entries.MoveNext())
                        entry = current.Entries.Current;
                }
                catch (Exception error) when (error is IOException or UnauthorizedAccessException)
                {
                    MarkUnreadable(current.Node);
                }

                if (entry is null)
                {
                    frames.Pop().Dispose();
                    Sort(current.Node);
                    continue;
                }

                var node = new ScanNode(entry.Name, current.Node, entry.Attributes.HasFlag(FileAttributes.Directory))
                    { Times = entry.Times };
                current.Node.Children.Add(node);
                string entryPath = Path.Combine(current.Path, node.Name);
                if (entry.Attributes.HasFlag(FileAttributes.ReparsePoint))
                    node.Skipped = true;
                else if (node.IsDirectory)
                    Open(node, entryPath);
                else
                {
                    long bytes = 0;
                    if (!NativeFiles.TryReadSize(entryPath, entry.Attributes, out bytes, out var identity))
                        MarkUnreadable(node);
                    else if (identity is { } key && !seen.Add(key))
                        bytes = 0;

                    for (ScanNode? item = node; item is not null; item = item.Parent)
                    {
                        item.Bytes += bytes;
                        item.Files++;
                    }
                }

                if (report is not null && clock.ElapsedMilliseconds >= 250)
                {
                    report(CreateProgress(root, current.Node, current.Path));
                    clock.Restart();
                }
            }
        }
        finally
        {
            while (frames.TryPop(out var frame))
            {
                frame.Dispose();
                Sort(frame.Node);
            }
        }

        return new ScanResult(root, cancellation.IsCancellationRequested);

        void Open(ScanNode node, string directory)
        {
            try
            {
                var attributes = File.GetAttributes(directory);
                if (attributes.HasFlag(FileAttributes.ReparsePoint))
                {
                    node.Skipped = true;
                    return;
                }
                frames.Push(new DirectoryFrame(node, directory, new FileSystemEnumerable<Entry>(directory,
                    (ref FileSystemEntry entry) => new Entry(entry.FileName.ToString(), entry.Attributes,
                        new FileTimes(entry.CreationTimeUtc.UtcDateTime, entry.LastWriteTimeUtc.UtcDateTime,
                            entry.LastAccessTimeUtc.UtcDateTime)), Options)
                    .GetEnumerator()));
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException)
            {
                MarkUnreadable(node);
            }
        }
    }

    private static void Sort(ScanNode node) =>
        node.Children.Sort((left, right) => right.Bytes.CompareTo(left.Bytes));

    private static void MarkUnreadable(ScanNode node)
    {
        if (node.Unreadable)
            return;
        node.Unreadable = true;
        for (ScanNode? item = node; item is not null; item = item.Parent)
            item.Issues++;
    }

    internal static ScanProgress CreateProgress(ScanNode root, ScanNode activeFolder, string currentPath)
    {
        const int maxDepth = 6;
        const int maxNodes = 2400;
        var activeBranch = new Dictionary<ScanNode, ScanNode?>();
        for (ScanNode? folder = activeFolder, child = null; folder is not null; child = folder, folder = folder.Parent)
            activeBranch.Add(folder, child);

        var overview = Copy(root, null);
        var pending = new LinkedList<(ScanNode Source, ScanNode Copy, int Level)>();
        pending.AddFirst((root, overview, 0));
        int remaining = maxNodes - 1;
        while (pending.First is { } first && remaining > 0)
        {
            pending.RemoveFirst();
            var (source, copy, level) = first.Value;
            if (level >= maxDepth || source.Children.Count == 0)
                continue;

            int limit = Math.Min(remaining, level == 0 ? 180 : 36);
            bool updating = activeBranch.TryGetValue(source, out var activeChild);
            // Completed directories are already sorted. Only the open branch needs a fresh ranking.
            var children = updating
                ? source.Children.Where(node => node != activeChild).OrderByDescending(node => node.Bytes)
                    .Take(activeChild is null ? limit : limit - 1).ToList()
                : source.Children.Take(limit).ToList();
            if (activeChild is not null)
            {
                int index = children.FindIndex(node => node.Bytes < activeChild.Bytes);
                children.Insert(index < 0 ? children.Count : index, activeChild);
            }
            foreach (var child in children)
            {
                var viewNode = Copy(child, copy);
                copy.Children.Add(viewNode);
                if (child == activeChild)
                    pending.AddFirst((child, viewNode, level + 1));
                else if (child.IsDirectory)
                    pending.AddLast((child, viewNode, level + 1));
            }
            remaining -= children.Count;
        }
        return new ScanProgress(overview, currentPath);

        ScanNode Copy(ScanNode source, ScanNode? parent) =>
            new(source.Name, parent, source.IsDirectory, parent is null ? source.FullPath : null)
            {
                Bytes = source.Bytes, Files = source.Files, Issues = source.Issues,
                Unreadable = source.Unreadable, Skipped = source.Skipped,
                Times = source.Times,
                IsUpdating = parent is not null && activeBranch.ContainsKey(source)
            };
    }
}

internal static class NativeFiles
{
    [StructLayout(LayoutKind.Sequential)]
    private struct StandardInfo
    {
        public long AllocationSize;
        public long EndOfFile;
        public uint Links;
        public byte DeletePending;
        public byte Directory;
    }

    [StructLayout(LayoutKind.Sequential)]
    internal readonly record struct FileIdentity(ulong VolumeSerial, ulong IdLow, ulong IdHigh);

    [StructLayout(LayoutKind.Sequential)]
    private struct CompressionInfo
    {
        public long CompressedFileSize;
        public ushort CompressionFormat;
        public byte CompressionUnitShift;
        public byte ChunkShift;
        public byte ClusterShift;
        public byte Reserved1;
        public byte Reserved2;
        public byte Reserved3;
    }

    public static bool TryReadSize(string path, FileAttributes attributes, out long bytes, out FileIdentity? identity)
    {
        bytes = 0;
        identity = null;
        using var handle = OpenMetadata(path);
        if (handle.IsInvalid ||
            !ReadStandardInfo(handle, 1, out var info, (uint)Marshal.SizeOf<StandardInfo>()) ||
            info.Directory != 0 || info.DeletePending != 0)
            return false;

        if (info.Links > 1)
        {
            if (!TryGetIdentity(handle, out var id))
                return false;
            identity = id;
        }
        if ((attributes & (FileAttributes.SparseFile | FileAttributes.Compressed)) != 0)
        {
            if (!ReadCompressionInfo(handle, 8, out var compression, (uint)Marshal.SizeOf<CompressionInfo>()))
                return false;
            bytes = Math.Max(0, compression.CompressedFileSize);
        }
        else
            bytes = Math.Max(0, info.AllocationSize);
        return true;
    }

    public static SafeFileHandle OpenMetadata(string path)
    {
        // Backup semantics permits directory handles. Open the reparse point itself without following it.
        if (!path.StartsWith(@"\\?\", StringComparison.Ordinal))
            path = path.StartsWith(@"\\", StringComparison.Ordinal) ? @"\\?\UNC\" + path[2..] : @"\\?\" + path;
        return CreateFile(path, 0x80, FileShare.ReadWrite | FileShare.Delete, 0, 3, 0x02200000, 0);
    }

    public static bool TryGetIdentity(SafeFileHandle handle, out FileIdentity identity) =>
        ReadIdentity(handle, 18, out identity, (uint)Marshal.SizeOf<FileIdentity>());

    [DllImport("kernel32.dll", EntryPoint = "CreateFileW", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern SafeFileHandle CreateFile(string path, uint access, FileShare share,
        nint security, uint disposition, uint flags, nint template);

    [DllImport("kernel32.dll", EntryPoint = "GetFileInformationByHandleEx")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool ReadStandardInfo(SafeFileHandle file, int infoClass, out StandardInfo info, uint size);

    [DllImport("kernel32.dll", EntryPoint = "GetFileInformationByHandleEx")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool ReadCompressionInfo(SafeFileHandle file, int infoClass, out CompressionInfo info, uint size);

    [DllImport("kernel32.dll", EntryPoint = "GetFileInformationByHandleEx")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool ReadIdentity(SafeFileHandle file, int infoClass, out FileIdentity info, uint size);
}
