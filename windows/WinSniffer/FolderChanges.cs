using System.Collections.Concurrent;

namespace WinSniffer;

internal sealed class FolderChanges : IDisposable
{
    private readonly FileSystemWatcher watcher;
    private readonly CancellationTokenSource cancellation = new();
    private readonly ConcurrentDictionary<string, byte> pending = new(StringComparer.Ordinal);
    private readonly bool fullVolume;
    private int pendingCount;
    private int failed;
    public bool Failed => Volatile.Read(ref failed) != 0;
    public bool HasChanges => Volatile.Read(ref pendingCount) > 0;
    public CancellationToken Token { get; }

    public FolderChanges(string path)
    {
        Token = cancellation.Token;
        fullVolume = path == Path.GetPathRoot(path);
        watcher = new FileSystemWatcher(path)
        {
            IncludeSubdirectories = true,
            // Size changes are reported for files only, so a write re-reads that file, never a whole folder.
            NotifyFilter = NotifyFilters.FileName | NotifyFilters.DirectoryName | NotifyFilters.Size,
            InternalBufferSize = 64 * 1024
        };
        watcher.Created += (_, change) => Queue(change.Name, change.FullPath);
        watcher.Deleted += (_, change) => Queue(change.Name, change.FullPath);
        watcher.Changed += (_, change) =>
        {
            // Never re-walk a folder for a change notice; its files report their own sizes.
            if (!Directory.Exists(change.FullPath))
                Queue(change.Name, change.FullPath);
        };
        watcher.Renamed += (_, change) =>
        {
            Queue(change.OldName, change.OldFullPath);
            Queue(change.Name, change.FullPath);
        };
        watcher.Error += (_, _) => Interlocked.Exchange(ref failed, 1);
        try
        {
            watcher.EnableRaisingEvents = true;
        }
        catch
        {
            Dispose();
            throw;
        }
    }

    public List<string> TakePaths(int limit)
    {
        var batch = new List<string>();
        foreach (var (path, _) in pending)
        {
            if (!pending.TryRemove(path, out _))
                continue;
            Interlocked.Decrement(ref pendingCount);
            batch.Add(path);
            if (batch.Count == limit)
                break;
        }
        batch.Sort((left, right) => left.Length.CompareTo(right.Length));
        return batch;
    }

    public bool HasPending(string path) => pending.ContainsKey(path);

    private void Queue(string? name, string path)
    {
        if (name is null || Failed || Token.IsCancellationRequested)
            return;
        int separator = name.IndexOf(Path.DirectorySeparatorChar);
        if (fullVolume && DiskScanner.IsRecycleBinName(separator < 0 ? name : name[..separator]))
            return;
        if (pending.TryAdd(path, 0) && Interlocked.Increment(ref pendingCount) > 65_536)
            Interlocked.Exchange(ref failed, 1);
    }

    public void Dispose()
    {
        cancellation.Cancel();
        watcher.Dispose();
        cancellation.Dispose();
    }
}
