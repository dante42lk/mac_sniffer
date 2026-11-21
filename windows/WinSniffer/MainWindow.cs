using System.ComponentModel;
using System.Runtime.InteropServices;

namespace WinSniffer;

internal sealed class MainWindow : Form
{
    private static readonly Color Chrome = Color.FromArgb(31, 38, 50);
    private static readonly Color TextColor = Color.FromArgb(237, 241, 248);
    private static readonly Color Muted = Color.FromArgb(176, 190, 210);
    private static readonly Color Accent = Color.FromArgb(247, 197, 129);
    private readonly TreemapView map = new() { Dock = DockStyle.Fill, Margin = Padding.Empty };
    private readonly Button open = Button("Open folder");
    private readonly Button drive = Button("Scan drive ▾");
    private readonly Button refresh = Button("Rescan");
    private readonly Button stop = Button("Stop");
    private readonly Button back = Button("Back");
    private readonly Button forward = Button("Forward");
    private readonly Button up = Button("Up");
    private readonly FlowLayoutPanel toolbar = Row(new Padding(12, 6, 12, 6));
    private readonly FlowLayoutPanel breadcrumbs = Row();
    private readonly TextBox filter = new()
    {
        PlaceholderText = "Highlight by name",
        AccessibleName = "Highlight tiles by name",
        Width = 172,
        Margin = new Padding(4, 0, 8, 0),
        BackColor = TreemapView.Surface,
        ForeColor = TextColor
    };
    private readonly NumericUpDown depth = new()
    {
        Minimum = 1, Maximum = 6, Value = 2, Width = 44, Margin = new Padding(2, 0, 0, 0),
        AccessibleName = "Treemap depth", BackColor = TreemapView.Surface, ForeColor = TextColor
    };
    private readonly Label summary = Label(dock: DockStyle.Fill);
    private readonly Label free = Label(dock: DockStyle.Fill);
    private readonly Label activity = Label(dock: DockStyle.Fill);
    private readonly ContextMenuStrip driveMenu = new();
    private readonly ContextMenuStrip itemMenu = new();
    private readonly ToolTip tips = new();
    private readonly System.Windows.Forms.Timer timer = new() { Interval = 175 };
    private readonly List<ScanNode> history = [];
    private ScanTree? tree;
    private FolderChanges? changes;
    private FolderChanges? readingWatcher;
    private ScanNode? current, selection, overview;
    private ScanProgress? progress;
    private CancellationTokenSource? cancellation;
    private int historyIndex = -1;
    private string? scanPath;
    private bool spacePending;
    private long nextSpaceCheck;
    private string scanStatus = "";

    public MainWindow(string? startPath)
    {
        Text = "WinSniffer";
        AutoScaleDimensions = new SizeF(96, 96);
        AutoScaleMode = AutoScaleMode.Dpi;
        ClientSize = new Size(1190, 790);
        MinimumSize = new Size(710, 460);
        StartPosition = FormStartPosition.CenterScreen;
        Font = new Font("Segoe UI", 10);
        BackColor = Chrome;
        ForeColor = TextColor;
        KeyPreview = true;

        var body = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 3 };
        body.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        body.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
        body.RowStyles.Add(new RowStyle(SizeType.Absolute, 38));
        var title = Label("WinSniffer");
        title.Font = new Font("Segoe UI Semibold", 15);
        title.ForeColor = Accent;
        title.Margin = new Padding(0, 0, 14, 0);
        back.Margin = new Padding(8, 2, 6, 1);

        var depthLabel = Label("Depth");
        depthLabel.Margin = new Padding(3, 0, 0, 0);
        depthLabel.Anchor = depth.Anchor = AnchorStyles.Left;
        var depthGroup = Row();
        depthGroup.Dock = DockStyle.None;
        depthGroup.WrapContents = false;
        depthGroup.Controls.AddRange([depthLabel, depth]);
        breadcrumbs.AutoSize = false;
        breadcrumbs.AutoScroll = true;
        breadcrumbs.WrapContents = false;
        breadcrumbs.Dock = DockStyle.None;
        breadcrumbs.Margin = new Padding(8, 0, 0, 0);
        toolbar.Controls.AddRange([title, open, drive, refresh, stop, back, forward, up, filter, depthGroup, breadcrumbs]);
        foreach (Control control in toolbar.Controls)
            control.Anchor = AnchorStyles.Left;

        free.TextAlign = ContentAlignment.MiddleRight;
        free.ForeColor = Muted;
        free.Margin = new Padding(12, 0, 0, 0);

        var status = new TableLayoutPanel
        {
            ColumnCount = 3, RowCount = 1, Dock = DockStyle.Fill, Margin = Padding.Empty,
            Padding = new Padding(12, 0, 12, 0)
        };
        status.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 65));
        status.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 35));
        status.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
        status.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
        summary.AutoSize = false;
        summary.AutoEllipsis = true;
        summary.ForeColor = TextColor;
        activity.AutoSize = false;
        activity.AutoEllipsis = true;
        activity.TextAlign = ContentAlignment.MiddleRight;
        activity.ForeColor = Muted;
        status.Controls.Add(summary, 0, 0);
        status.Controls.Add(activity, 1, 0);
        status.Controls.Add(free, 2, 0);

        body.Controls.Add(toolbar, 0, 0);
        body.Controls.Add(map, 0, 1);
        body.Controls.Add(status, 0, 2);
        Controls.Add(body);

        open.Click += (_, _) => PickFolder();
        drive.Click += (_, _) => WithError(PickDrive);
        refresh.Click += (_, _) => Rescan();
        stop.Click += (_, _) => RequestStop();
        back.Click += (_, _) => Travel(historyIndex - 1);
        forward.Click += (_, _) => Travel(historyIndex + 1);
        up.Click += (_, _) => { if (current?.Parent is { } parent) Zoom(parent); };
        depth.ValueChanged += (_, _) => UpdateMap();
        filter.TextChanged += (_, _) => UpdateMap();
        map.ZoomRequested += Zoom;
        map.MenuRequested += ShowActions;
        map.SelectionChanged += node => { selection = node; UpdateSummary(current); };
        timer.Tick += (_, _) => Tick();
        timer.Start();
        FormClosing += (_, _) => cancellation?.Cancel();
        Shown += (_, _) =>
        {
            SizeChrome();
            if (startPath is not null)
            {
                StartScan(startPath);
                map.Focus();
            }
            else
                open.Focus();
        };
        DpiChanged += (_, _) => BeginInvoke(SizeChrome);
        ClientSizeChanged += (_, _) => FitBreadcrumbs();
        UpdateNavigation();

        void SizeChrome()
        {
            body.RowStyles[2].Height = Font.Height + 14;
            filter.Width = TextRenderer.MeasureText("Highlight by name", filter.Font).Width + 20;
            depth.Width = TextRenderer.MeasureText("00", depth.Font).Width + 25;
            FitBreadcrumbs();
        }
    }

    private void FitBreadcrumbs()
    {
        breadcrumbs.Visible = breadcrumbs.Controls.Count > 0;
        if (breadcrumbs.Controls.Count == 0)
            return;

        int available = Math.Max(1, ClientSize.Width - toolbar.Padding.Horizontal);
        int used = 0;
        foreach (Control control in toolbar.Controls)
        {
            if (control == breadcrumbs)
                break;
            int width = OuterSize(control).Width;
            used = used + width > available ? width : used + width;
        }

        int pathWidth = Math.Max(0, available - used - breadcrumbs.Margin.Horizontal);
        int smallestPath = TextRenderer.MeasureText("C:\\", Font).Width + 24;
        if (pathWidth < smallestPath)
            pathWidth = Math.Max(1, available - breadcrumbs.Margin.Horizontal);

        var sizes = breadcrumbs.Controls.Cast<Control>().Select(OuterSize).ToArray();
        int pathHeight = sizes.Max(size => size.Height);
        if (sizes.Sum(size => size.Width) > pathWidth)
            pathHeight += SystemInformation.HorizontalScrollBarHeight;

        breadcrumbs.Size = new Size(pathWidth, pathHeight);
        breadcrumbs.ScrollControlIntoView(breadcrumbs.Controls[^1]);

        static Size OuterSize(Control control)
        {
            // Edit controls size their height to the font but keep the width assigned by SizeChrome.
            Size size = control.AutoSize && control is not (TextBox or NumericUpDown)
                ? control.GetPreferredSize(Size.Empty)
                : control.Size;
            return size + control.Margin.Size;
        }
    }

    private static Button Button(string text)
    {
        var button = new Button
        {
            Text = text, AutoSize = true, FlatStyle = FlatStyle.Flat, Height = 32,
            ForeColor = TextColor, BackColor = Color.FromArgb(45, 55, 72), UseVisualStyleBackColor = false,
            Margin = new Padding(0, 2, 6, 1)
        };
        button.FlatAppearance.BorderColor = Color.FromArgb(70, 82, 102);
        button.FlatAppearance.MouseOverBackColor = Color.FromArgb(60, 73, 94);
        return button;
    }

    private static FlowLayoutPanel Row(Padding padding = default) => new()
    {
        AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink,
        Dock = DockStyle.Fill, Margin = Padding.Empty, Padding = padding
    };

    private static Label Label(string text = "", DockStyle dock = DockStyle.None) => new()
    {
        Text = text, Dock = dock, AutoSize = true, TextAlign = ContentAlignment.MiddleLeft
    };

    private void PickFolder()
    {
        using var dialog = new FolderBrowserDialog { Description = "Choose a folder to scan", UseDescriptionForTitle = true };
        if (dialog.ShowDialog(this) == DialogResult.OK)
            StartScan(dialog.SelectedPath);
    }

    private void PickDrive()
    {
        if (driveMenu.Visible)
            return;

        var volumes = DriveInfo.GetDrives();
        ClearMenuItems(driveMenu);
        foreach (var volume in volumes)
        {
            string path = volume.Name;
            driveMenu.Items.Add(path, null, (_, _) => StartScan(path));
        }
        if (volumes.Length == 0)
            driveMenu.Items.Add("No drives available").Enabled = false;
        driveMenu.Show(drive, new Point(0, drive.Height));
    }

    private async void StartScan(string path, string? focusPath = null)
    {
        if (cancellation is not null)
            return;
        StopWatching();
        tree = null;
        var tokenSource = new CancellationTokenSource();
        cancellation = tokenSource;
        scanPath = path;
        current = selection = overview = null;
        historyIndex = -1;
        history.Clear();
        progress = null;
        scanStatus = "Scanning…";
        free.Text = "";
        nextSpaceCheck = 0;
        UpdateNavigation();
        UpdateMap();
        UpdateSummary(null);

        try
        {
            var result = await Task.Run(() => DiskScanner.Scan(path, tokenSource.Token,
                value => Interlocked.Exchange(ref progress, value)));
            if (IsDisposed)
                return;
            var root = result.Root;
            tree = new ScanTree(result);
            current = root;
            if (focusPath is not null)
            {
                string relative = Path.GetRelativePath(root.FullPath, focusPath);
                foreach (var segment in relative.Split(Path.DirectorySeparatorChar))
                {
                    var child = current.Children.Find(node => node.IsDirectory && !node.Skipped &&
                        string.Equals(node.Name, segment, StringComparison.Ordinal));
                    if (child is null)
                        break;
                    current = child;
                }
            }
            history.Add(current);
            historyIndex = 0;
            scanStatus = result.Stopped ? "Stopped · partial results" : "";
            if (!root.Skipped && !root.Unreadable)
            {
                try { changes = new FolderChanges(root.FullPath); }
                catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException or Win32Exception)
                {
                    ReportWatcherUnavailable();
                }
            }
        }
        catch (Exception error) when (error is ArgumentException or IOException or UnauthorizedAccessException or NotSupportedException)
        {
            scanStatus = error.Message;
        }
        finally
        {
            cancellation = null;
            tokenSource.Dispose();
            progress = null;
            overview = null;
            if (!IsDisposed)
            {
                UpdateNavigation();
                UpdateMap();
                UpdateSummary(current);
            }
        }
    }

    private void RequestStop()
    {
        cancellation?.Cancel();
        stop.Enabled = false;
        activity.Text = "Stopping…";
    }

    private void Rescan()
    {
        if (scanPath is { } path)
            StartScan(path, current?.FullPath);
    }

    private async void Tick()
    {
        RefreshChanges();
        var snapshot = Interlocked.Exchange(ref progress, null);
        if (snapshot is not null && cancellation is not null)
        {
            overview = snapshot.Overview;
            UpdateMap();
            UpdateSummary(overview);
            activity.Text = cancellation.IsCancellationRequested ? "Stopping…" : snapshot.CurrentPath;
        }
        if (spacePending || scanPath is not { } path || Environment.TickCount64 < nextSpaceCheck)
            return;
        spacePending = true;
        nextSpaceCheck = Environment.TickCount64 + 4000;
        try
        {
            var available = await Task.Run(() => new DriveInfo(Path.GetPathRoot(Path.GetFullPath(path))!).AvailableFreeSpace);
            if (!IsDisposed && path == scanPath)
                free.Text = $"{ScanNode.FormatSize(available)} free";
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException)
        {
            if (!IsDisposed && path == scanPath)
                free.Text = "Free space unavailable";
        }
        finally
        {
            spacePending = false;
        }
    }

    private void StopWatching()
    {
        changes?.Dispose();
        changes = null;
    }

    private void ReportWatcherUnavailable()
    {
        StopWatching();
        scanStatus = scanStatus.Length == 0
            ? "Live updates unavailable · Rescan to refresh"
            : scanStatus + " · Live updates unavailable";
        activity.Text = scanStatus;
    }

    private async void RefreshChanges()
    {
        if (tree is not { } liveTree || changes is not { } watcher)
            return;
        if (watcher.Failed)
        {
            ReportWatcherUnavailable();
            return;
        }
        if (readingWatcher == watcher || !watcher.HasChanges)
            return;
        var requests = new List<(string Path, string Name, ScanNode Parent, ScanNode? Previous)>();
        var rootPath = liveTree.Root.FullPath;
        foreach (string path in watcher.TakePaths(32))
        {
            if (Path.GetDirectoryName(path) is { } parentPath &&
                liveTree.Find(parentPath) is { IsDirectory: true, Skipped: false } parent)
            {
                string name = Path.GetFileName(path);
                requests.Add((path, name, parent, liveTree.FindChild(parent, name)));
            }
        }
        if (requests.Count == 0)
            return;

        readingWatcher = watcher;
        try
        {
            var updates = await Task.Run(() =>
            {
                var results = new List<(string Path, string Name, ScanNode Parent, ScanNode? Previous, ScanResult? Item)>();
                foreach (var request in requests)
                {
                    try
                    {
                        var item = DiskScanner.ReadItem(request.Path, rootPath, watcher.Token);
                        results.Add((request.Path, request.Name, request.Parent, request.Previous, item));
                    }
                    catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException)
                    {
                        // A path can temporarily be inaccessible while Explorer is moving it.
                    }
                }
                return results;
            }, watcher.Token);
            if (IsDisposed || changes != watcher || tree != liveTree)
                return;

            bool modified = false;
            foreach (var update in updates)
            {
                if (watcher.HasPending(update.Path) || !liveTree.Contains(update.Parent) ||
                    liveTree.FindChild(update.Parent, update.Name) != update.Previous)
                    continue;
                if (update.Previous is { } previous)
                    modified |= liveTree.Remove(previous);
                if (update.Item is { } item)
                    modified |= liveTree.Add(update.Parent, item);
            }
            if (modified)
                RefreshTree();
        }
        catch (OperationCanceledException) when (watcher.Token.IsCancellationRequested)
        {
        }
        finally
        {
            if (readingWatcher == watcher)
                readingWatcher = null;
        }
    }

    private void RefreshTree()
    {
        var liveTree = tree!;
        liveTree.SortChanges();
        var priorFolder = current;
        while (current is { } node && !liveTree.Contains(node))
            current = node.Parent;
        if (selection is { } selected && !liveTree.Contains(selected))
            selection = null;

        if (historyIndex >= 0 && current is { } survivingFolder)
            history[historyIndex] = survivingFolder;
        for (int index = history.Count - 1; index >= 0; index--)
        {
            if (liveTree.Contains(history[index]))
                continue;
            history.RemoveAt(index);
            if (index < historyIndex)
                historyIndex--;
        }
        UpdateNavigation(rebuildPath: current != priorFolder);
        if (current == priorFolder)
            map.RefreshLayout();
        else
            UpdateMap();
        UpdateSummary(current);
    }

    private void Zoom(ScanNode node)
    {
        if (cancellation is not null || node == current || !node.IsDirectory || node.Skipped ||
            tree?.Contains(node) != true)
            return;
        history.RemoveRange(historyIndex + 1, history.Count - historyIndex - 1);
        history.Add(node);
        Travel(history.Count - 1);
    }

    private void Travel(int index)
    {
        if (index < 0 || index >= history.Count || cancellation is not null)
            return;
        current = history[index];
        historyIndex = index;
        selection = null;
        UpdateNavigation();
        UpdateMap();
        UpdateSummary(current);
    }

    private void UpdateMap() => map.Display(current ?? overview, (int)depth.Value, filter.Text.Trim(), cancellation is not null);

    private void UpdateNavigation(bool rebuildPath = true)
    {
        bool idle = cancellation is null;
        open.Enabled = drive.Enabled = idle;
        refresh.Enabled = idle && scanPath is not null;
        stop.Enabled = !idle;
        back.Enabled = idle && historyIndex > 0;
        forward.Enabled = idle && historyIndex + 1 < history.Count;
        up.Enabled = idle && current?.Parent is not null;
        if (!rebuildPath)
            return;
        breadcrumbs.SuspendLayout();
        while (breadcrumbs.Controls.Count > 0)
            breadcrumbs.Controls[0].Dispose();
        if (current is null && scanPath is not null)
            breadcrumbs.Controls.Add(Label(scanPath));
        var ancestors = new Stack<ScanNode>();
        for (var node = current; node is not null; node = node.Parent)
            ancestors.Push(node);
        while (ancestors.TryPop(out var part))
        {
            var button = Button(part.Name.Replace("&", "&&"));
            button.MaximumSize = new Size(275, 0);
            button.AutoEllipsis = true;
            button.Click += (_, _) => Zoom(part);
            breadcrumbs.Controls.Add(button);
            tips.SetToolTip(button, part.FullPath);
        }
        breadcrumbs.ResumeLayout(true);
        FitBreadcrumbs();
    }

    private void UpdateSummary(ScanNode? node)
    {
        var item = selection ?? node;
        summary.Text = item is null ? "" :
            $"{item.Name}   ·   {ScanNode.FormatSize(item.Bytes)} allocated" +
            (item.IsDirectory ? $"   ·   {item.Files:N0} files" : "") +
            (item.Issues > 0 ? $"   ·   {item.Issues:N0} unreadable" : "") +
            (item.Skipped ? "   ·   skipped" : "");
        tips.SetToolTip(summary, item is null ? null : TreemapView.Describe(item));
        activity.Text = scanStatus;
    }

    private void ShowActions(ScanNode node, Point point)
    {
        if (cancellation is not null || itemMenu.Visible)
            return;

        ClearMenuItems(itemMenu);
        if (node.IsDirectory && !node.Skipped)
            itemMenu.Items.Add("Open in treemap", null, (_, _) => Zoom(node));
        itemMenu.Items.Add("Show in File Explorer", null, (_, _) => WithError(() => ShellActions.Reveal(node.FullPath)));
        itemMenu.Items.Add("Preview", null, (_, _) => Preview(node));
        itemMenu.Items.Add("Copy path", null, (_, _) => WithError(() => Clipboard.SetText(node.FullPath)));
        itemMenu.Items.Add(new ToolStripSeparator());
        itemMenu.Items.Add("Move to Recycle Bin…", null, (_, _) => Recycle(node)).Enabled = !node.Skipped;
        itemMenu.Show(map, point);
    }

    private static void ClearMenuItems(ContextMenuStrip menu)
    {
        while (menu.Items.Count > 0)
            menu.Items[0].Dispose();
    }

    private void Preview(ScanNode node)
    {
        using var font = new Font("Consolas", 11);
        using var dialog = new Form
        {
            Text = $"Preview · {node.Name}", ClientSize = new Size(650, 420),
            StartPosition = FormStartPosition.CenterParent, ShowInTaskbar = false, MinimizeBox = false
        };
        var text = new TextBox
        {
            Dock = DockStyle.Fill, Multiline = true, ReadOnly = true, ScrollBars = ScrollBars.Both, WordWrap = false,
            Font = font,
            Text = TreemapView.Describe(node).Replace("\n", Environment.NewLine)
        };
        dialog.Controls.Add(text);
        if (!node.IsDirectory && !node.Skipped)
        {
            string details = text.Text;
            dialog.Shown += async (_, _) =>
            {
                string contents = await Task.Run(() => ReadPreview(node.FullPath));
                if (!text.IsDisposed)
                    text.Text = details + Environment.NewLine + Environment.NewLine + contents;
            };
        }
        dialog.ShowDialog(this);
    }

    private static string ReadPreview(string path)
    {
        try
        {
            if (File.GetAttributes(path).HasFlag(FileAttributes.ReparsePoint))
                return "Preview unavailable for links and placeholders.";
            using var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            using var reader = new StreamReader(file);
            var buffer = new char[12000];
            int count = reader.ReadBlock(buffer);
            if (buffer.AsSpan(0, count).Contains('\0'))
                return "Text preview unavailable for this file.";
            return count == buffer.Length ? new string(buffer) + "\r\n…" : new string(buffer, 0, count);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            return error.Message;
        }
    }

    private void Recycle(ScanNode node) => WithError(() =>
    {
        if (tree is not { } liveTree || !liveTree.Contains(node) || cancellation is not null)
            return;
        string path = node.FullPath;
        var identity = ShellActions.RecycleIdentity(path, node.IsDirectory);
        if (MessageBox.Show(this, $"Move this {(node.IsDirectory ? "folder and its contents" : "file")} to the Recycle Bin?" +
            $"\n\n{path}\n{ScanNode.FormatSize(node.Bytes)} allocated in this scan",
            "Move to Recycle Bin", MessageBoxButtons.YesNo, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2)
            != DialogResult.Yes)
            return;
        if (tree != liveTree || !liveTree.Contains(node) || ShellActions.RecycleIdentity(path, node.IsDirectory) != identity)
            throw new IOException("The item changed while the confirmation was open.");
        ShellActions.Recycle(path);
        if (liveTree.Remove(node))
            RefreshTree();
        nextSpaceCheck = 0;
    });

    private void WithError(Action action)
    {
        try { action(); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or ExternalException or ArgumentException or Win32Exception)
        {
            MessageBox.Show(this, error.Message, "WinSniffer", MessageBoxButtons.OK, MessageBoxIcon.Information);
        }
    }

    protected override bool ProcessCmdKey(ref Message msg, Keys keyData)
    {
        if (keyData == (Keys.Control | Keys.O) && open.Enabled)
        {
            PickFolder();
            return true;
        }
        if (keyData == Keys.F5 && refresh.Enabled)
        {
            Rescan();
            return true;
        }
        if (keyData == Keys.Escape && stop.Enabled)
        {
            RequestStop();
            return true;
        }
        return base.ProcessCmdKey(ref msg, keyData);
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            StopWatching();
            timer.Dispose();
            tips.Dispose();
            // WinForms still uses the menus after their Closed event has returned.
            driveMenu.Dispose();
            itemMenu.Dispose();
        }
        base.Dispose(disposing);
    }
}
