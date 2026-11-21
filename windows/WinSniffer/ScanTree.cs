using System.Runtime.CompilerServices;

namespace WinSniffer;

internal sealed class ScanTree(ScanResult scan)
{
    public ScanNode Root { get; } = scan.Root;
    private readonly Dictionary<NativeFiles.FileIdentity, List<ScanNode>> links = scan.Links;
    private readonly ConditionalWeakTable<ScanNode, Dictionary<string, ScanNode>> childIndexes = new();
    private readonly HashSet<ScanNode> dirty = [];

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
                    index.TryAdd(child.Name, child);
                return index;
            }).GetValueOrDefault(name);
        }

        foreach (var child in parent.Children)
        {
            if (child.Name.Equals(name, StringComparison.Ordinal))
                return child;
        }
        return null;
    }

    public bool Remove(ScanNode node)
    {
        if (node == Root || node.Parent is not { } parent || !Contains(node) || !parent.Children.Remove(node))
            return false;

        node.Detached = true;
        if (childIndexes.TryGetValue(parent, out var index) && index.GetValueOrDefault(node.Name) == node)
        {
            index.Remove(node.Name);
            if (index.Count < parent.Children.Count &&
                parent.Children.Find(child => child.Name.Equals(node.Name, StringComparison.Ordinal)) is { } duplicate)
                index.Add(duplicate.Name, duplicate);
        }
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
        foreach (var node in dirty)
        {
            if (Contains(node))
                DiskScanner.Sort(node);
        }
        dirty.Clear();
    }
}
