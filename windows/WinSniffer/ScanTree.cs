using System.Runtime.CompilerServices;

namespace WinSniffer;

internal sealed class ScanTree(ScanResult scan)
{
    public ScanNode Root { get; } = scan.Root;
    private readonly Dictionary<NativeFiles.FileIdentity, List<ScanNode>> links = scan.Links;
    private readonly ConditionalWeakTable<ScanNode, Dictionary<string, ScanNode>> childIndexes = new();
    private readonly HashSet<ScanNode> dirty = [];
    // Folders with detached children still in their lists; compacted once per batch in SortChanges, so removing
    // many files from a wide folder costs one pass instead of one list search per file.
    private readonly HashSet<ScanNode> compact = [];

    public bool Contains(ScanNode node)
    {
        for (ScanNode? current = node; current is not null && !current.Detached; current = current.Parent)
        {
            if (current == Root)
                return true;
        }
        return false;
    }

    public ScanNode? Find(string path)
    {
        string relative = Path.GetRelativePath(Root.FullPath, path);
        if (relative == ".")
            return Root;
        if (Path.IsPathRooted(relative))
            return null;
        ScanNode? node = Root;
        foreach (string name in relative.Split(Path.DirectorySeparatorChar))
        {
            node = FindChild(node, name);
            if (node is null)
                break;
        }
        return node;
    }

    public ScanNode? FindChild(ScanNode parent, string name)
    {
        if (!parent.IsDirectory)
            return null;
        if (parent.Children.Count >= 256)
        {
            return childIndexes.GetValue(parent, static folder =>
            {
                var index = new Dictionary<string, ScanNode>(folder.Children.Count, StringComparer.Ordinal);
                foreach (var child in folder.Children)
                {
                    if (!child.Detached)
                        index.TryAdd(child.Name, child);
                }
                return index;
            }).GetValueOrDefault(name);
        }

        foreach (var child in parent.Children)
        {
            if (!child.Detached && child.Name.Equals(name, StringComparison.Ordinal))
                return child;
        }
        return null;
    }

    public bool Remove(ScanNode node)
    {
        if (node == Root || node.Parent is not { } parent || !Contains(node))
            return false;

        node.Detached = true;
        compact.Add(parent);
        // Names in one folder are unique (Add refuses a second), so no other child can take this index entry.
        if (childIndexes.TryGetValue(parent, out var index) && index.GetValueOrDefault(node.Name) == node)
            index.Remove(node.Name);
        Adjust(parent, -node.Bytes, -node.Files, -node.Issues);
        if (links.Count > 0)
        {
            var affected = new HashSet<NativeFiles.FileIdentity>();
            var pending = new Stack<ScanNode>();
            pending.Push(node);
            while (pending.TryPop(out var item))
            {
                if (item.Link is { } link)
                    affected.Add(link.Identity);
                if (item.IsDirectory)
                {
                    foreach (var child in item.Children)
                        pending.Push(child);
                }
            }
            foreach (var identity in affected)
            {
                var group = links[identity];
                bool lostOwner = !Contains(group[0]);
                group.RemoveAll(item => !Contains(item));
                if (group.Count == 0)
                    links.Remove(identity);
                else if (lostOwner && group[0].Link is { } link)
                    Adjust(group[0], link.AllocatedBytes, 0, 0);
            }
        }
        return true;
    }

    public bool Add(ScanNode parent, ScanResult item)
    {
        var node = item.Root;
        if (item.Stopped || !Contains(parent) || !parent.IsDirectory || parent.Skipped ||
            FindChild(parent, node.Name) is not null)
            return false;

        dirty.Add(parent);
        foreach (var (identity, incoming) in item.Links)
        {
            if (links.TryGetValue(identity, out var existing))
            {
                // The incoming subtree was scanned independently and charged its own first link.
                Adjust(incoming[0], -incoming[0].Bytes, 0, 0);
                existing.AddRange(incoming);
            }
            else
                links.Add(identity, incoming);
        }

        node.Parent = parent;
        parent.Children.Add(node);
        if (childIndexes.TryGetValue(parent, out var index))
            index.Add(node.Name, node);
        Adjust(parent, node.Bytes, node.Files, node.Issues);
        return true;
    }

    /// <summary>
    /// Updates a file in place from a fresh read of the same path, so a write keeps its tile, selection and
    /// history. Returns null when the item must be replaced instead (a folder, a type change, or a hard link).
    /// </summary>
    public bool? Update(ScanNode node, ScanNode fresh)
    {
        if (node.IsDirectory || fresh.IsDirectory || node.Link is not null || fresh.Link is not null ||
            node.Unreadable || fresh.Unreadable || node.Skipped != fresh.Skipped || !Contains(node))
            return null;
        bool changed = node.Times != fresh.Times || node.Bytes != fresh.Bytes;
        node.Times = fresh.Times;
        if (fresh.Bytes != node.Bytes)
            Adjust(node, fresh.Bytes - node.Bytes, 0, 0);
        return changed;
    }

    private void Adjust(ScanNode? node, long bytes, long files, long issues)
    {
        for (; node is not null; node = node.Parent)
        {
            node.Bytes += bytes;
            node.Files += files;
            node.Issues += issues;
            if (bytes != 0 && node.Parent is { } parent)
                dirty.Add(parent);
        }
    }

    // Keep path lookups current during a batch and sort each affected directory before relayout.
    public void SortChanges()
    {
        foreach (var folder in compact)
            folder.Children.RemoveAll(static child => child.Detached);
        compact.Clear();
        foreach (var node in dirty)
        {
            if (Contains(node))
                DiskScanner.Sort(node);
        }
        dirty.Clear();
    }
}
