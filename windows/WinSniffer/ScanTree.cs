namespace WinSniffer;

internal sealed class ScanTree(ScanResult scan)
{
    public ScanNode Root { get; } = scan.Root;
    private readonly Dictionary<NativeFiles.FileIdentity, List<ScanNode>> links = scan.Links;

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
            node = node?.Children.Find(child => child.Name.Equals(name, StringComparison.Ordinal));
            if (node is null)
                break;
        }
        return node;
    }

    public bool Remove(ScanNode node)
    {
        if (node == Root || node.Parent is not { } parent || !Contains(node) || !parent.Children.Remove(node))
            return false;

        node.Detached = true;
        var dirty = new HashSet<ScanNode> { parent };
        Adjust(parent, -node.Bytes, -node.Files, -node.Issues, dirty);
        if (links.Count > 0)
        {
            var affected = new HashSet<NativeFiles.FileIdentity>();
            var pending = new Stack<ScanNode>();
            pending.Push(node);
            while (pending.TryPop(out var item))
            {
                if (item.Link is { } link)
                    affected.Add(link.Identity);
                foreach (var child in item.Children)
                    pending.Push(child);
            }
            foreach (var identity in affected)
            {
                var group = links[identity];
                bool lostOwner = !Contains(group[0]);
                group.RemoveAll(item => !Contains(item));
                if (group.Count == 0)
                    links.Remove(identity);
                else if (lostOwner && group[0].Link is { } link)
                    Adjust(group[0], link.AllocatedBytes, 0, 0, dirty);
            }
        }
        Sort(dirty);
        return true;
    }

    public bool Add(ScanNode parent, ScanResult item)
    {
        var node = item.Root;
        if (item.Stopped || !Contains(parent) || !parent.IsDirectory || parent.Skipped ||
            parent.Children.Exists(child => child.Name.Equals(node.Name, StringComparison.Ordinal)))
            return false;

        var dirty = new HashSet<ScanNode> { parent };
        foreach (var (identity, incoming) in item.Links)
        {
            if (links.TryGetValue(identity, out var existing))
            {
                // The incoming subtree was scanned independently and charged its own first link.
                Adjust(incoming[0], -incoming[0].Bytes, 0, 0, dirty);
                existing.AddRange(incoming);
            }
            else
                links.Add(identity, incoming);
        }

        node.Parent = parent;
        parent.Children.Add(node);
        Adjust(parent, node.Bytes, node.Files, node.Issues, dirty);
        Sort(dirty);
        return true;
    }

    private static void Adjust(ScanNode? node, long bytes, long files, long issues, HashSet<ScanNode> dirty)
    {
        for (; node is not null; node = node.Parent)
        {
            node.Bytes += bytes;
            node.Files += files;
            node.Issues += issues;
            if (node.Parent is { } parent)
                dirty.Add(parent);
        }
    }

    private static void Sort(HashSet<ScanNode> nodes)
    {
        foreach (var node in nodes)
            DiskScanner.Sort(node);
    }
}
