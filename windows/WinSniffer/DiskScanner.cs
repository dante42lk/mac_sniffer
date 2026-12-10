using System.IO.Enumeration;
using System.Diagnostics;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace WinSniffer;

internal readonly record struct FileTimes(DateTime Created, DateTime Modified, DateTime Accessed);
internal sealed record HardLink(NativeFiles.FileIdentity Identity, long AllocatedBytes);

internal sealed class ScanNode(string name, ScanNode? parent, bool isDirectory, string? rootPath = null)
{
    private static readonly string[] SizeUnits = ["B", "KiB", "MiB", "GiB", "TiB", "PiB", "EiB"];
    private List<ScanNode>? children;
    public string Name { get; } = name;
    public ScanNode? Parent { get; set; } = parent;
    public string FullPath => rootPath ?? Path.Combine(Parent!.FullPath, Name);
    public bool IsDirectory { get; } = isDirectory;
    public bool Skipped { get; set; }
    public bool Unreadable { get; set; }
    public bool IsUpdating { get; init; }
    public bool Detached { get; set; }
    public HardLink? Link { get; set; }
    public FileTimes Times { get; set; }
    public long Bytes { get; set; }
    public long Files { get; set; }
    public long Issues { get; set; }
    public List<ScanNode> Children => children ??= [];
    public void SortChildren() => children?.Sort((left, right) => right.Bytes.CompareTo(left.Bytes));

    public static string FormatSize(long bytes)
    {
        double value = bytes;
        int unit = 0;
        while (value >= 1024 && unit < SizeUnits.Length - 1)
        {
            value /= 1024;
            unit++;
        }
        return unit == 0 ? string.Create(UiText.Culture, $"{bytes:N0} B")
            : string.Create(UiText.Culture, $"{value:0.#} {SizeUnits[unit]}");
    }
}

internal record ScanProgress(ScanNode Overview, string CurrentPath, long CompletedFolders, long DiscoveredFolders)
{
    public string? RequestedFolder { get; init; }
    public int EstimatedPercent => DiscoveredFolders == 0 ? 0 :
        Math.Min(99, (int)(CompletedFolders * 100.0 / DiscoveredFolders));
}
internal record ScanResult(ScanNode Root, bool Stopped, Dictionary<NativeFiles.FileIdentity, List<ScanNode>> Links);

internal static class DiskScanner
{
    private readonly record struct Entry(string Name, FileAttributes Attributes, FileTimes Times);

    private sealed record DirectoryFrame(ScanNode Node, string Path, IEnumerator<Entry> Entries) : IDisposable
    {
        public string MetadataPath { get; } = NativeFiles.ExtendedPath(Path);
        public void Dispose() => Entries.Dispose();
    }

    private static readonly EnumerationOptions Options = new()
    {
        AttributesToSkip = 0,
        IgnoreInaccessible = false,
        BufferSize = 64 * 1024
    };

    public static ScanResult Scan(string path, CancellationToken cancellation, Action<ScanProgress>? report = null,
        FileTimes rootTimes = default, Func<string?>? requestedFolder = null)
    {
        path = Path.TrimEndingDirectorySeparator(Path.GetFullPath(path));
        var root = new ScanNode(Path.GetFileName(path) is { Length: > 0 } name ? name : path, null, true, path)
            { Times = rootTimes };
        Dictionary<NativeFiles.FileIdentity, List<ScanNode>> links = [];
        if (cancellation.IsCancellationRequested)
            return new ScanResult(root, Stopped: true, links);

        var frames = new Stack<DirectoryFrame>();
        var clock = Stopwatch.StartNew();
        long discovered = 0, completed = 0;
        ScanNode? focused = null;
        bool fullVolume = path == Path.GetPathRoot(path);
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

                if (entry is not { } found)
                {
                    frames.Pop().Dispose();
                    Sort(current.Node);
                    completed++;
                    Report(current);
                    continue;
                }

                if (fullVolume && current.Node == root && IsRecycleBinName(found.Name))
                    continue;

                var node = new ScanNode(found.Name, current.Node, found.Attributes.HasFlag(FileAttributes.Directory))
                    { Times = found.Times };
                current.Node.Children.Add(node);
                if (found.Attributes.HasFlag(FileAttributes.ReparsePoint))
                    node.Skipped = true;
                else if (node.IsDirectory)
                    Open(node, Path.Join(current.Path, node.Name));
                else
                {
                    ReadFile(node, Path.Join(current.MetadataPath, node.Name), found.Attributes, links);
                }

                Report(current);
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

        return new ScanResult(root, cancellation.IsCancellationRequested, links);

        void Report(DirectoryFrame frame)
        {
            if (report is null || clock.ElapsedMilliseconds < 250)
                return;
            string? requested = requestedFolder?.Invoke();
            if (requested is null)
                focused = root;
            else if (focused?.FullPath != requested)
                focused = FindDirectory(root, requested);
            report(CreateProgress(root, frame.Node, frame.Path, focused, completed, discovered)
                with { RequestedFolder = requested });
            clock.Restart();
        }

        void Open(ScanNode node, string directory)
        {
            discovered++;
            try
            {
                var attributes = File.GetAttributes(directory);
                if (attributes.HasFlag(FileAttributes.ReparsePoint))
                {
                    node.Skipped = true;
                    completed++;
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
                completed++;
            }
        }
    }

    internal static bool IsRecycleBinName(string name) => name.Equals("$Recycle.Bin", StringComparison.OrdinalIgnoreCase);

    internal static ScanResult? ReadItem(string path, string scanRoot, CancellationToken cancellation)
    {
        try
        {
            cancellation.ThrowIfCancellationRequested();
            for (string? parent = Path.GetDirectoryName(path); parent is not null; parent = Path.GetDirectoryName(parent))
            {
                if (File.GetAttributes(parent).HasFlag(FileAttributes.ReparsePoint))
                    return null;
                if (parent.Equals(scanRoot, StringComparison.OrdinalIgnoreCase))
                    break;
            }
            var attributes = File.GetAttributes(path);
            // Paths resolve case-insensitively, so after a case-only rename the old spelling still opens the
            // item. Read it only under its exact on-disk name, or the rename adds a second copy.
            if (!HasExactName(path))
                return null;
            var times = new FileTimes(File.GetCreationTimeUtc(path), File.GetLastWriteTimeUtc(path),
                File.GetLastAccessTimeUtc(path));
            bool directory = attributes.HasFlag(FileAttributes.Directory);
            bool skipped = attributes.HasFlag(FileAttributes.ReparsePoint);
            if (directory && !skipped)
                return Scan(path, cancellation, rootTimes: times);

            Dictionary<NativeFiles.FileIdentity, List<ScanNode>> links = [];
            var node = new ScanNode(Path.GetFileName(path), null, directory, path) { Times = times, Skipped = skipped };
            if (!skipped)
                ReadFile(node, NativeFiles.ExtendedPath(path), attributes, links);
            return new ScanResult(node, Stopped: false, links);
        }
        catch (Exception error) when (error is FileNotFoundException or DirectoryNotFoundException)
        {
            return null;
        }
    }

    internal static bool HasExactName(string path)
    {
        string name = Path.GetFileName(path);
        if (Path.GetDirectoryName(path) is null || name.Length == 0)
            return true;
        // A wildcard-free lookup finds only this entry and reports its on-disk spelling.
        return NativeFiles.OnDiskName(path) is not { } actual || actual.Equals(name, StringComparison.Ordinal);
    }

    private static void ReadFile(ScanNode node, string path, FileAttributes attributes,
        Dictionary<NativeFiles.FileIdentity, List<ScanNode>> links)
    {
        if (!NativeFiles.TryReadExtendedSize(path, attributes, out long bytes, out var identity))
            MarkUnreadable(node);
        else if (identity is { } key)
        {
            node.Link = new HardLink(key, bytes);
            if (links.TryGetValue(key, out var group))
                bytes = 0;
            else
                links.Add(key, group = []);
            group.Add(node);
        }

        for (ScanNode? item = node; item is not null; item = item.Parent)
        {
            item.Bytes += bytes;
            item.Files++;
        }
    }

    internal static void Sort(ScanNode node) => node.SortChildren();

    private static void MarkUnreadable(ScanNode node)
    {
        if (node.Unreadable)
            return;
        node.Unreadable = true;
        for (ScanNode? item = node; item is not null; item = item.Parent)
            item.Issues++;
    }

    internal static ScanNode FindDirectory(ScanNode root, string path)
    {
        var folder = root;
        string relative = Path.GetRelativePath(root.FullPath, path);
        if (Path.IsPathRooted(relative) || relative == ".")
            return folder;
        foreach (string name in relative.Split(Path.DirectorySeparatorChar))
        {
            if (folder.Children.Find(child => child.IsDirectory && !child.Skipped &&
                child.Name.Equals(name, StringComparison.Ordinal)) is not { } child)
                break;
            folder = child;
        }
        return folder;
    }

    internal static ScanProgress CreateProgress(ScanNode root, ScanNode activeFolder, string currentPath,
        ScanNode? focused = null, long completed = 0, long discovered = 0)
    {
        const int maxDepth = 8;
        const int maxNodes = 2400;
        var activeBranch = new Dictionary<ScanNode, ScanNode?>();
        for (ScanNode? folder = activeFolder, child = null; folder is not null; child = folder, folder = folder.Parent)
            activeBranch.Add(folder, child);

        var viewRoot = focused ?? root;
        var ancestors = new Stack<ScanNode>();
        for (var ancestor = viewRoot.Parent; ancestor is not null; ancestor = ancestor.Parent)
            ancestors.Push(ancestor);
        ScanNode? parentCopy = null;
        while (ancestors.TryPop(out var ancestor))
            parentCopy = Copy(ancestor, parentCopy);
        var overview = Copy(viewRoot, parentCopy);
        var pending = new LinkedList<(ScanNode Source, ScanNode Copy, int Level)>();
        pending.AddFirst((viewRoot, overview, 0));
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
                ? LargestChildren(source.Children, activeChild is null ? limit : limit - 1, activeChild)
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
        return new ScanProgress(overview, currentPath, completed, discovered);

        ScanNode Copy(ScanNode source, ScanNode? parent) =>
            new(source.Name, parent, source.IsDirectory, parent is null ? source.FullPath : null)
            {
                Bytes = source.Bytes, Files = source.Files, Issues = source.Issues,
                Unreadable = source.Unreadable, Skipped = source.Skipped,
                Times = source.Times,
                IsUpdating = parent is not null && activeBranch.ContainsKey(source)
            };
    }

    private static List<ScanNode> LargestChildren(List<ScanNode> children, int limit, ScanNode? excluded)
    {
        if (limit == 0)
            return [];
        if (children.Count <= limit * 4)
            return children.Where(node => node != excluded).OrderByDescending(node => node.Bytes).Take(limit).ToList();

        // Keep only the entries that can make it into the snapshot. Earlier equal-size entries win ties.
        var largest = new PriorityQueue<ScanNode, (long Bytes, int Order)>(limit);
        for (int index = 0; index < children.Count; index++)
        {
            var child = children[index];
            if (child == excluded)
                continue;
            var priority = (child.Bytes, -index);
            if (largest.Count < limit)
                largest.Enqueue(child, priority);
            else
                largest.EnqueueDequeue(child, priority);
        }
        var ordered = new List<ScanNode>(largest.Count);
        while (largest.TryDequeue(out var child, out _))
            ordered.Add(child);
        ordered.Reverse();
        return ordered;
    }
}

internal static class NativeFiles
{
    private static readonly uint StandardInfoSize = (uint)Marshal.SizeOf<StandardInfo>();
    private static readonly uint IdentitySize = (uint)Marshal.SizeOf<FileIdentity>();
    private static readonly uint CompressionInfoSize = (uint)Marshal.SizeOf<CompressionInfo>();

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

    public static bool TryReadSize(string path, FileAttributes attributes, out long bytes, out FileIdentity? identity) =>
        TryReadExtendedSize(ExtendedPath(path), attributes, out bytes, out identity);

    public static bool TryReadExtendedSize(string path, FileAttributes attributes, out long bytes, out FileIdentity? identity)
    {
        bytes = 0;
        identity = null;
        using var handle = OpenExtendedMetadata(path);
        if (handle.IsInvalid ||
            !ReadStandardInfo(handle, 1, out var info, StandardInfoSize) ||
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
            if (!ReadCompressionInfo(handle, 8, out var compression, CompressionInfoSize))
                return false;
            bytes = Math.Max(0, compression.CompressedFileSize);
        }
        else
            bytes = Math.Max(0, info.AllocationSize);
        return true;
    }

    public static SafeFileHandle OpenMetadata(string path) => OpenExtendedMetadata(ExtendedPath(path));

    /// <summary>The entry's name as stored on disk, or null when it cannot be looked up.</summary>
    public static string? OnDiskName(string path)
    {
        if (path.AsSpan().IndexOfAny('*', '?') >= 0)
            return null;
        nint search = FindFirstFileEx(ExtendedPath(path), 1 /* FindExInfoBasic */, out var data, 0, 0, 0);
        if (search == -1)
            return null;
        FindClose(search);
        return data.FileName;
    }

    // WIN32_FIND_DATAW: FILETIME fields are 4-byte aligned.
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode, Pack = 4)]
    private struct FindData
    {
        public uint Attributes;
        public long Created, Accessed, Written;
        public uint SizeHigh, SizeLow, Reserved0, Reserved1;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string FileName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 14)] public string AlternateName;
    }

    [DllImport("kernel32.dll", EntryPoint = "FindFirstFileExW", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern nint FindFirstFileEx(string path, int infoLevel, out FindData data, int searchOp,
        nint filter, int flags);

    [DllImport("kernel32.dll", ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool FindClose(nint search);

    public static string ExtendedPath(string path)
    {
        if (path.StartsWith(@"\\?\", StringComparison.Ordinal))
            return path;
        return path.StartsWith(@"\\", StringComparison.Ordinal) ? @"\\?\UNC\" + path[2..] : @"\\?\" + path;
    }

    // Backup semantics permits directory handles. Open the reparse point itself without following it.
    private static SafeFileHandle OpenExtendedMetadata(string path) =>
        CreateFile(path, 0x80, FileShare.ReadWrite | FileShare.Delete, 0, 3, 0x02200000, 0);

    public static bool TryGetIdentity(SafeFileHandle handle, out FileIdentity identity) =>
        ReadIdentity(handle, 18, out identity, IdentitySize);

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
