using System.ComponentModel;
using System.Runtime.InteropServices;
using static WinSniffer.UiText;

namespace WinSniffer;

internal sealed class MainWindow : Form
{
    private static Color Chrome => Theme.Chrome;
    private static Color TextColor => Theme.Text;
    private static Color Muted => Theme.Muted;
    // The sand folder colour; deepened in light mode so it reads on the pale chrome.
    private static Color Accent => Theme.Current.IsDark ? Color.FromArgb(240, 214, 179) : Color.FromArgb(150, 104, 62);
    private readonly TreemapView map = new() { Dock = DockStyle.Fill, Margin = Padding.Empty };
    private readonly Button open = Button("Open folder");
    private readonly Button drive = Button("Scan drive ▾");
    private readonly Button refresh = Button("Rescan");
    private readonly Button stop = Button("Stop");
    private readonly Button back = Button("Back");
    private readonly Button forward = Button("Forward");
    private readonly Button up = Button("Up");
    private readonly Button language = Button("Language ▾");
    private readonly Button appearance = Button("Appearance ▾");
    private readonly Button updates = Button("Updates ▾");
    private readonly Label title = Label("WinSniffer");
    private readonly Label depthLabel = Label("Depth");
    private readonly FlowLayoutPanel toolbar = Row(new Padding(12, 6, 12, 6));
    private readonly FlowLayoutPanel breadcrumbs = Row();
    private readonly TextBox filter = new()
    {
        PlaceholderText = "Highlight by name",
        AccessibleName = "Highlight tiles by name",
        Width = 172,
        Margin = new Padding(4, 0, 8, 0),
        BackColor = Theme.Field,
        ForeColor = TextColor
    };
    private readonly NumericUpDown depth = new()
    {
        Minimum = 1, Maximum = 8, Value = 2, Width = 44, Margin = new Padding(2, 0, 0, 0),
        AccessibleName = "Treemap depth", BackColor = Theme.Field, ForeColor = TextColor
    };
    private readonly Label summary = Label(dock: DockStyle.Fill);
    private readonly Label free = Label(dock: DockStyle.Fill);
    private readonly Label activity = Label(dock: DockStyle.Fill);
    private readonly Label progressLabel = Label();
    private readonly ProgressBar progressBar = new() { Width = 80, Height = 8, Style = ProgressBarStyle.Continuous };
    private readonly FlowLayoutPanel progressPanel = Row();
    private readonly ContextMenuStrip driveMenu = new();
    private readonly ContextMenuStrip itemMenu = new();
    private readonly ContextMenuStrip languageMenu = new();
    private readonly ContextMenuStrip appearanceMenu = new();
    private readonly ContextMenuStrip updatesMenu = new();
    private readonly CancellationTokenSource closing = new();
    private bool updating;
    private readonly ToolTip tips = new();
    private readonly System.Windows.Forms.Timer timer = new() { Interval = 175 };
    private readonly List<string> history = [];
    private ScanTree? tree;
    private FolderChanges? changes;
    private FolderChanges? readingWatcher;
    private ScanNode? current, selection;
    private ScanProgress? progress;
    private CancellationTokenSource? cancellation;
    private int historyIndex = -1;
    private string? scanPath;
    private string? scanFocus;
    private string? activeScanPath;
    private bool spacePending;
    private bool freeKnown;
    private long? freeBytes;
    private long? totalBytes;
    private long recycledBytes;
    private int? scanPercent;
    private bool progressEstimated;
    private long nextSpaceCheck;
    private string scanStatus = "";
    private string? dropFolder;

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
        title.Font = new Font("Segoe UI Semibold", 15);
        title.ForeColor = Accent;
        title.Margin = new Padding(0, 0, 14, 0);
        back.Margin = new Padding(8, 2, 6, 1);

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
        toolbar.Controls.AddRange([title, open, drive, refresh, stop, back, forward, up, filter, depthGroup, language, appearance, updates, breadcrumbs]);
        foreach (Control control in toolbar.Controls)
            control.Anchor = AnchorStyles.Left;

        free.TextAlign = ContentAlignment.MiddleRight;
        free.ForeColor = Muted;
        free.Margin = new Padding(12, 0, 0, 0);

        var status = new TableLayoutPanel
        {
            ColumnCount = 4, RowCount = 1, Dock = DockStyle.Fill, Margin = Padding.Empty,
            Padding = new Padding(12, 0, 12, 0)
        };
        status.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 65));
        status.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 35));
        status.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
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
        progressPanel.Visible = false;
        progressPanel.Anchor = AnchorStyles.Left;
        progressPanel.Dock = DockStyle.None;
        progressPanel.WrapContents = false;
        progressPanel.Margin = new Padding(8, 0, 0, 0);
        progressLabel.Anchor = progressBar.Anchor = AnchorStyles.Left;
        progressPanel.Controls.AddRange([progressBar, progressLabel]);
        status.Controls.Add(progressPanel, 2, 0);
        status.Controls.Add(free, 3, 0);

        body.Controls.Add(toolbar, 0, 0);
        body.Controls.Add(map, 0, 1);
        body.Controls.Add(status, 0, 2);
        Controls.Add(body);

        open.Click += (_, _) => PickFolder();
        drive.Click += (_, _) => PickDrive();
        refresh.Click += (_, _) => Rescan();
        stop.Click += (_, _) => RequestStop();
        language.Click += (_, _) => PickLanguage(ApplyLanguage);
        appearance.Click += (_, _) => PickAppearance();
        updates.Click += (_, _) => PickUpdates();
        Theme.Changed += OnThemeChanged;
        FormClosed += (_, _) => Theme.Changed -= OnThemeChanged;
        back.Click += (_, _) => Travel(historyIndex - 1);
        forward.Click += (_, _) => Travel(historyIndex + 1);
        up.Click += (_, _) => { if (current?.Parent is { } parent) Zoom(parent); };
        depth.ValueChanged += (_, _) => UpdateMap();
        filter.TextChanged += (_, _) => UpdateMap();
        map.OpenRequested += OpenItem;
        map.MenuRequested += ShowActions;
        map.SelectionChanged += node => { selection = node; UpdateSummary(current); };
        timer.Tick += (_, _) => Tick();
        timer.Start();
        FormClosing += (_, _) => { cancellation?.Cancel(); closing.Cancel(); };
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
        foreach (var menu in new[] { driveMenu, itemMenu, languageMenu, appearanceMenu, updatesMenu })
            Theme.Apply(menu);
        // Drop a folder (or a file, for its folder) on the window to scan it, as on the Mac.
        foreach (Control target in new Control[] { this, map })
        {
            target.AllowDrop = true;
            // Resolve the dropped path once per drag: DragOver repeats with every pointer move, and checking a
            // network path there would stall the window.
            target.DragEnter += (_, e) =>
            {
                dropFolder = cancellation is null ? DropTarget(e.Data) : null;
                map.DropTarget = AcceptDrop(e);
            };
            target.DragOver += (_, e) => AcceptDrop(e);
            target.DragLeave += (_, _) => map.DropTarget = false;
            target.DragDrop += (_, e) =>
            {
                map.DropTarget = false;
                if (AcceptDrop(e) && dropFolder is { } folder)
                    StartScan(folder);
            };
        }
        ApplyLanguage();
        UpdateNavigation();

        void SizeChrome()
        {
            body.RowStyles[2].Height = Font.Height + 14;
            filter.Width = TextRenderer.MeasureText(filter.PlaceholderText, filter.Font).Width + 20;
            depth.Width = TextRenderer.MeasureText("00", depth.Font).Width + 25;
            FitBreadcrumbs();
        }

        void ApplyLanguage()
        {
            open.Text = T("Open folder"); drive.Text = T("Scan drive ▾");
            refresh.Text = T("Rescan"); stop.Text = T("Stop");
            back.Text = T("Back"); forward.Text = T("Forward"); up.Text = T("Up");
            language.Text = T("Language ▾");
            appearance.Text = T("Appearance ▾");
            if (!updating)
                updates.Text = T("Updates ▾");
            depthLabel.Text = T("Depth");
            filter.PlaceholderText = T("Highlight by name");
            filter.AccessibleName = T("Highlight tiles by name");
            depth.AccessibleName = T("Treemap depth");
            map.ApplyLanguage();
            SizeChrome();
            UpdateFreeSpace();
            UpdateProgress();
            UpdateSummary(current);
        }
    }

    private void PickAppearance()
    {
        if (appearanceMenu.Visible)
            return;
        ClearMenuItems(appearanceMenu);
        foreach (var (code, name) in new[] { ("system", T("Use Windows setting")), ("light", T("Light")), ("dark", T("Dark")) })
        {
            var item = new ToolStripMenuItem(name) { Checked = Theme.Appearance == code };
            item.Click += (_, _) => Theme.SetAppearance(code, save: true);
            appearanceMenu.Items.Add(item);
        }
        appearanceMenu.Show(appearance, new Point(0, appearance.Height));
    }

    private void PickUpdates()
    {
        if (updatesMenu.Visible || updating)
            return;
        ClearMenuItems(updatesMenu);
        updatesMenu.Items.Add(new ToolStripMenuItem(F("Version {0}", Updater.Current?.ToString() ?? T("unknown"))) { Enabled = false });
        var check = new ToolStripMenuItem(T("Check for updates…"));
        check.Click += (_, _) => CheckForUpdates();
        updatesMenu.Items.Add(check);
        updatesMenu.Items.Add(new ToolStripSeparator());
        foreach (var (candidates, name) in new[] { (false, T("Latest release")), (true, T("Release candidates")) })
        {
            var item = new ToolStripMenuItem(name) { Checked = Updater.Candidates == candidates };
            item.Click += (_, _) =>
            {
                Updater.SetChannel(candidates);
                CheckForUpdates();
            };
            updatesMenu.Items.Add(item);
        }
        updatesMenu.Items.Add(new ToolStripSeparator());
        var page = new ToolStripMenuItem(T("Open releases page"));
        page.Click += (_, _) => WithError(() =>
            System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(Updater.ReleasesPage) { UseShellExecute = true })?.Dispose());
        updatesMenu.Items.Add(page);
        updatesMenu.Show(updates, new Point(0, updates.Height));
    }

    /// <summary>Asks GitHub for the chosen channel's newest release and, once confirmed, installs it and restarts.</summary>
    private async void CheckForUpdates()
    {
        if (updating)
            return;
        updating = true;
        var token = closing.Token;
        try
        {
            string? executable = Environment.ProcessPath;
            if (Updater.Blocked(executable) is { } reason || Updater.Current is null)
            {
                Tell(T("This is a development build. Download a release to use updates."));
                return;
            }
            var installed = Updater.Current.Value;
            updates.Text = T("Checking…");
            var release = await Updater.FindAsync(Updater.Candidates, token);
            if (release is null)
            {
                Tell(T("No release is available for this choice yet."));
                return;
            }
            int order = release.Version.CompareTo(installed);
            // Only leaving the candidates goes back; an older candidate than the installed build is not offered.
            if (order == 0 || order < 0 && (Updater.Candidates || installed.Candidate is null))
            {
                Tell(F("WinSniffer {0} is up to date.", installed));
                return;
            }
            string text = order > 0
                ? F("WinSniffer {0} is available. You have {1}.", release.Version, installed)
                : F("The latest full release is WinSniffer {0}, which is older than your {1}. Go back to it?", release.Version, installed);
            text += "\n\n" + T("WinSniffer will download it from GitHub and restart.");
            if (release.Version.CompareTo(Updater.FirstUpdatable) < 0)
                text += "\n\n" + T("That version cannot update itself. To get a newer one later, download it from GitHub.");
            if (MessageBox.Show(this, text, T(order > 0 ? "Update WinSniffer?" : "Switch version?"), MessageBoxButtons.OKCancel,
                order > 0 ? MessageBoxIcon.Question : MessageBoxIcon.Warning) != DialogResult.OK)
                return;
            var progress = new Progress<int>(percent =>
            {
                if (updating && !IsDisposed)
                    updates.Text = F("Downloading {0}%", percent);
            });
            await Updater.InstallAsync(release, executable!, progress, token);
            var start = new System.Diagnostics.ProcessStartInfo(executable!) { UseShellExecute = false };
            if (tree?.Root.FullPath is { } scanned)
                start.ArgumentList.Add(scanned);
            System.Diagnostics.Process.Start(start)?.Dispose();
            Close();
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { }
        catch (Exception error) when (error is HttpRequestException or OperationCanceledException or System.Text.Json.JsonException
            or KeyNotFoundException or InvalidOperationException)
        {
            Tell(T("Could not reach GitHub. Check your connection and try again."));
        }
        catch (Exception error) when (error is IOException or InvalidDataException or UnauthorizedAccessException or Win32Exception)
        {
            Tell(T("The update was not installed.") + "\n\n" + T(error.Message));
        }
        finally
        {
            updating = false;
            if (!IsDisposed)
                updates.Text = T("Updates ▾");
        }

        void Tell(string text)
        {
            if (!IsDisposed)
                MessageBox.Show(this, text, "WinSniffer", MessageBoxButtons.OK, MessageBoxIcon.Information);
        }
    }

    private void OnThemeChanged()
    {
        if (IsDisposed)
            return;
        if (InvokeRequired)
        {
            BeginInvoke(OnThemeChanged);
            return;
        }
        ApplyTheme();
    }

    /// <summary>Recolours the window, its controls, menus, and the map in the current appearance.</summary>
    private void ApplyTheme()
    {
        SuspendLayout();
        BackColor = Chrome;
        ForeColor = TextColor;
        title.ForeColor = Accent;
        foreach (var button in new[] { open, drive, refresh, stop, back, forward, up, language, appearance, updates })
            StyleButton(button);
        foreach (Control field in new Control[] { filter, depth })
        {
            field.BackColor = Theme.Field;
            field.ForeColor = TextColor;
        }
        summary.ForeColor = TextColor;
        free.ForeColor = activity.ForeColor = Muted;
        foreach (var menu in new[] { driveMenu, itemMenu, languageMenu, appearanceMenu, updatesMenu })
            Theme.Apply(menu);
        if (IsHandleCreated)
            Theme.ApplyFrame(Handle);
        map.ApplyTheme();
        UpdateNavigation();
        ResumeLayout(true);
        Invalidate(true);
    }

    private void PickLanguage(Action apply)
    {
        if (languageMenu.Visible)
            return;
        ClearMenuItems(languageMenu);
        foreach (var (code, name) in new[] { ("system", T("System language")), ("en", "English"), ("ru", "Русский") })
        {
            var item = new ToolStripMenuItem(name) { Checked = Language == code };
            item.Click += (_, _) =>
            {
                SetLanguage(code, save: true);
                apply();
            };
            languageMenu.Items.Add(item);
        }
        languageMenu.Show(language, new Point(0, language.Height));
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
            UseVisualStyleBackColor = false, Margin = new Padding(0, 2, 6, 1)
        };
        StyleButton(button);
        return button;
    }

    private static void StyleButton(Button button)
    {
        button.ForeColor = TextColor;
        button.BackColor = Theme.Control;
        button.FlatAppearance.BorderColor = Theme.ControlBorder;
        button.FlatAppearance.MouseOverBackColor = Theme.ControlHover;
        button.FlatAppearance.MouseDownBackColor = Theme.ControlBorder;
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
        using var dialog = new FolderBrowserDialog { Description = T("Choose a folder to scan"), UseDescriptionForTitle = true };
        if (dialog.ShowDialog(this) == DialogResult.OK)
            StartScan(dialog.SelectedPath);
    }

    private bool drivesLoading;

    private async void PickDrive()
    {
        if (driveMenu.Visible || drivesLoading)
            return;

        // Labels and sizes can stall on a slow or disconnected drive, so read them off the UI thread.
        drivesLoading = true;
        List<(string Path, string Title, bool Ready)> volumes;
        try
        {
            volumes = await Task.Run(() => DriveInfo.GetDrives().Select(DriveEntry).ToList());
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            volumes = [];
        }
        finally
        {
            drivesLoading = false;
        }
        if (IsDisposed || !drive.Enabled)
            return;

        ClearMenuItems(driveMenu);
        string home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        if (home.Length > 0)
        {
            driveMenu.Items.Add(F("Home folder — {0}", home), null, (_, _) => StartScan(home));
            driveMenu.Items.Add(new ToolStripSeparator());
        }
        foreach (var (path, title, ready) in volumes)
            driveMenu.Items.Add(title, null, (_, _) => StartScan(path)).Enabled = ready;
        if (volumes.Count == 0)
            driveMenu.Items.Add(T("No drives available")).Enabled = false;
        driveMenu.Show(drive, new Point(0, drive.Height));

        // "C:\ Windows — 476 GiB", like the Mac's volume menu.
        static (string Path, string Title, bool Ready) DriveEntry(DriveInfo volume)
        {
            try
            {
                if (!volume.IsReady)
                    return (volume.Name, F("{0} not ready", volume.Name), false);
                string label = volume.VolumeLabel.Length > 0 ? $"{volume.Name}  {volume.VolumeLabel}" : volume.Name;
                return (volume.Name, $"{label} — {ScanNode.FormatSize(volume.TotalSize)}", true);
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException)
            {
                return (volume.Name, volume.Name, true);
            }
        }
    }

    private async void StartScan(string path, string? focusPath = null)
    {
        if (cancellation is not null)
            return;
        try { path = Path.TrimEndingDirectorySeparator(Path.GetFullPath(path)); }
        catch (Exception error) when (error is ArgumentException or IOException or NotSupportedException)
        {
            MessageBox.Show(this, error.Message, "WinSniffer", MessageBoxButtons.OK, MessageBoxIcon.Information);
            return;
        }
        StopWatching();
        tree = null;
        var tokenSource = new CancellationTokenSource();
        cancellation = tokenSource;
        scanPath = path;
        // The scanned folder in the title bar and taskbar, like "MacSniffer — /path" on the Mac.
        Text = $"WinSniffer — {path}";
        current = selection = null;
        Volatile.Write(ref scanFocus, focusPath ?? path);
        history.Clear();
        history.Add(scanFocus!);
        historyIndex = 0;
        progress = null;
        scanStatus = "Scanning…";
        activeScanPath = null;
        scanPercent = 0;
        progressEstimated = true;
        freeKnown = false;
        totalBytes = null;
        recycledBytes = 0;
        UpdateProgress();
        UpdateFreeSpace();
        nextSpaceCheck = 0;
        UpdateNavigation();
        UpdateMap();
        UpdateSummary(null);

        try
        {
            var result = await Task.Run(() => DiskScanner.Scan(path, tokenSource.Token,
                value => Interlocked.Exchange(ref progress, value),
                requestedFolder: () => Volatile.Read(ref scanFocus)));
            if (IsDisposed)
                return;
            var root = result.Root;
            tree = new ScanTree(result);
            current = DiskScanner.FindDirectory(root, scanFocus ?? path);
            PruneHistory(tree);
            scanStatus = result.Stopped ? "Stopped · partial results" : "";
            if (root.Unreadable || root.Skipped)
                scanPercent = null;
            else if (!result.Stopped)
            {
                scanPercent = 100;
                progressEstimated = false;
            }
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
            scanPercent = null;
        }
        finally
        {
            cancellation = null;
            tokenSource.Dispose();
            progress = null;
            activeScanPath = null;
            if (!IsDisposed)
            {
                UpdateNavigation();
                UpdateMap();
                UpdateSummary(current);
                UpdateProgress();
            }
        }
    }

    private void RequestStop()
    {
        cancellation?.Cancel();
        stop.Enabled = false;
        scanStatus = "Stopping…";
        UpdateSummary(current);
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
            scanPercent = snapshot.EstimatedPercent;
            activeScanPath = snapshot.CurrentPath;
            UpdateProgress();
            if (snapshot.RequestedFolder == scanFocus)
            {
                bool folderChanged = current?.FullPath != snapshot.Overview.FullPath;
                current = snapshot.Overview;
                UpdateNavigation(rebuildPath: folderChanged);
                UpdateMap();
            }
            UpdateSummary(current);
        }
        if (spacePending || scanPath is not { } path || Environment.TickCount64 < nextSpaceCheck)
            return;
        spacePending = true;
        nextSpaceCheck = Environment.TickCount64 + 4000;
        try
        {
            var (available, total) = await Task.Run(() =>
            {
                var volume = new DriveInfo(Path.GetPathRoot(Path.GetFullPath(path))!);
                return (volume.AvailableFreeSpace, volume.TotalSize);
            });
            if (!IsDisposed && path == scanPath)
            {
                freeKnown = true;
                freeBytes = available;
                totalBytes = total;
                UpdateFreeSpace();
            }
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException)
        {
            if (!IsDisposed && path == scanPath)
            {
                freeKnown = true;
                freeBytes = null;
                UpdateFreeSpace();
            }
        }
        finally
        {
            spacePending = false;
        }
    }

    private void UpdateFreeSpace()
    {
        // As on the Mac: what was recycled this session, then free space out of the volume's capacity.
        string space = !freeKnown ? "" : freeBytes is { } bytes
            ? totalBytes is { } capacity
                ? F("{0} free of {1}", ScanNode.FormatSize(bytes), ScanNode.FormatSize(capacity))
                : F("{0} free", ScanNode.FormatSize(bytes))
            : T("Free space unavailable");
        string recycled = recycledBytes > 0
            ? F("Moved to Recycle Bin: {0} — empty it to free space", ScanNode.FormatSize(recycledBytes))
            : "";
        free.Text = recycled.Length > 0 && space.Length > 0 ? $"{recycled}   ·   {space}" : recycled + space;
    }

    private void UpdateProgress()
    {
        progressPanel.Visible = scanPercent is not null;
        var style = scanPercent == 0 && cancellation is { IsCancellationRequested: false }
            ? ProgressBarStyle.Marquee
            : ProgressBarStyle.Continuous;
        if (progressBar.Style != style)
            progressBar.Style = style;
        progressBar.Value = scanPercent ?? 0;
        progressLabel.Text = progressEstimated ? $"≈{progressBar.Value}%" : $"{progressBar.Value}%";
        progressLabel.AccessibleName = progressEstimated ? T("Estimated scan progress") : T("Scan progress");
        tips.SetToolTip(progressPanel, progressEstimated ? T("Estimate from folders discovered so far") : null);
        tips.SetToolTip(progressLabel, progressEstimated ? T("Estimate from folders discovered so far") : null);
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
            : "Stopped · partial results · Live updates unavailable";
        activity.Text = T(scanStatus);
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
        foreach (string path in watcher.TakePaths(512))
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
                if (update.Previous is { } existing && update.Item is { } fresh &&
                    liveTree.Update(existing, fresh.Root) is { } updated)
                {
                    modified |= updated;
                    continue;
                }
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

        PruneHistory(liveTree);
        UpdateNavigation(rebuildPath: current != priorFolder);
        if (current == priorFolder)
            map.RefreshLayout();
        else
            UpdateMap();
        UpdateSummary(current);
    }

    private void PruneHistory(ScanTree liveTree)
    {
        if (historyIndex >= 0 && current is { } survivingFolder)
            history[historyIndex] = survivingFolder.FullPath;
        for (int index = history.Count - 1; index >= 0; index--)
        {
            if (liveTree.Find(history[index]) is { IsDirectory: true, Skipped: false } ||
                index == historyIndex)
                continue;
            history.RemoveAt(index);
            if (index < historyIndex)
                historyIndex--;
        }
    }

    private void Zoom(ScanNode node)
    {
        if (!node.IsDirectory || node.Skipped)
            return;
        string path = node.FullPath;
        if (cancellation is not null ? path == scanFocus :
            path == current?.FullPath || tree?.Find(path) is not { IsDirectory: true, Skipped: false })
            return;
        history.RemoveRange(historyIndex + 1, history.Count - historyIndex - 1);
        history.Add(path);
        Travel(history.Count - 1, node);
    }

    private void Travel(int index, ScanNode? target = null)
    {
        if (index < 0 || index >= history.Count)
            return;
        var path = history[index];
        if (cancellation is not null)
        {
            Volatile.Write(ref scanFocus, path);
            current = target ?? FindLiveFolder(path);
        }
        else
            current = tree?.Find(path);
        historyIndex = index;
        selection = null;
        UpdateNavigation();
        UpdateMap();
        UpdateSummary(current);
    }

    private ScanNode? FindLiveFolder(string path)
    {
        for (var ancestor = current; ancestor is not null; ancestor = ancestor.Parent)
        {
            if (ancestor.FullPath == path)
                return ancestor;
        }
        var nearby = current is null ? null : DiskScanner.FindDirectory(current, path);
        return nearby?.FullPath == path ? nearby : null;
    }

    private void UpdateMap() => map.Display(current, (int)depth.Value, filter.Text.Trim(), cancellation is not null);

    private void UpdateNavigation(bool rebuildPath = true)
    {
        bool idle = cancellation is null;
        open.Enabled = drive.Enabled = idle;
        refresh.Enabled = idle && scanPath is not null;
        stop.Enabled = !idle && cancellation?.IsCancellationRequested != true;
        back.Enabled = historyIndex > 0;
        forward.Enabled = historyIndex >= 0 && historyIndex + 1 < history.Count;
        up.Enabled = current?.Parent is not null;
        if (!rebuildPath)
            return;
        breadcrumbs.SuspendLayout();
        while (breadcrumbs.Controls.Count > 0)
            breadcrumbs.Controls[0].Dispose();
        if (current is null && scanPath is not null)
            breadcrumbs.Controls.Add(Label(!idle ? scanFocus ?? scanPath : scanPath));
        var ancestors = new Stack<ScanNode>();
        for (var node = current; node is not null; node = node.Parent)
            ancestors.Push(node);
        while (ancestors.TryPop(out var part))
        {
            var button = Button(part.Name.Replace("&", "&&"));
            button.MaximumSize = new Size(275, 0);
            button.AutoEllipsis = true;
            // Breadcrumbs read as links, as on the Mac: borderless, the current folder in plain text.
            button.FlatAppearance.BorderSize = 0;
            button.BackColor = Chrome;
            button.ForeColor = part == current ? TextColor : Theme.Link;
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
            $"{item.Name}   ·   {F("{0} allocated", ScanNode.FormatSize(item.Bytes))}" +
            (item.IsDirectory ? $"   ·   {Unit(item.Files, "file")}" : "") +
            (item.Issues > 0 ? $"   ·   {F("{0:N0} unreadable", item.Issues)}" : "") +
            (item.Skipped ? $"   ·   {T("skipped")}" : "");
        tips.SetToolTip(summary, item is null ? null : TreemapView.Describe(item));
        activity.Text = scanStatus == "Scanning…" && activeScanPath is not null ? activeScanPath : T(scanStatus);
    }

    private void OpenItem(ScanNode node)
    {
        if (node.Skipped)
            return;
        if (node.IsDirectory)
            Zoom(node);
        else if (!ShellActions.RunsAsProgram(node.FullPath) ||
                 MessageBox.Show(this, $"{T("Opening this file runs it as a program.")}\n\n{node.FullPath}",
                     T("Run program?"), MessageBoxButtons.YesNo, MessageBoxIcon.Warning,
                     MessageBoxDefaultButton.Button2) == DialogResult.Yes)
            WithError(() => ShellActions.OpenFile(node.FullPath));
    }

    private void ShowActions(ScanNode node, Point point)
    {
        if (itemMenu.Visible)
            return;

        ClearMenuItems(itemMenu);
        if (!node.Skipped)
            itemMenu.Items.Add(T(node.IsDirectory ? "Open in treemap" : "Open file"), null, (_, _) => OpenItem(node));
        itemMenu.Items.Add(T("Show in File Explorer"), null, (_, _) => WithError(() => ShellActions.Reveal(node.FullPath)));
        itemMenu.Items.Add(T("Preview"), null, (_, _) => Preview(node));
        itemMenu.Items.Add(T("Copy path"), null, (_, _) => WithError(() => Clipboard.SetText(node.FullPath)));
        itemMenu.Items.Add(new ToolStripSeparator());
        var recycle = itemMenu.Items.Add(T("Move to Recycle Bin…"), null, (_, _) => Recycle(node));
        recycle.Enabled = cancellation is null && !node.Skipped;
        if (cancellation is not null)
            recycle.ToolTipText = T("Recycling is available after the scan finishes or stops.");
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
            Text = F("Preview · {0}", node.Name), ClientSize = new Size(650, 420),
            StartPosition = FormStartPosition.CenterParent, ShowInTaskbar = false, MinimizeBox = false,
            BackColor = Chrome, ForeColor = TextColor
        };
        dialog.HandleCreated += (_, _) => Theme.ApplyFrame(dialog.Handle);
        var text = new TextBox
        {
            Dock = DockStyle.Fill, Multiline = true, ReadOnly = true, ScrollBars = ScrollBars.Both, WordWrap = false,
            Font = font, BackColor = Theme.Field, ForeColor = TextColor, BorderStyle = BorderStyle.None,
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
                return T("Preview unavailable for links and placeholders.");
            using var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            using var reader = new StreamReader(file);
            var buffer = new char[12000];
            int count = reader.ReadBlock(buffer);
            if (buffer.AsSpan(0, count).Contains('\0'))
                return T("Text preview unavailable for this file.");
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
        string question = T(node.IsDirectory ? "Move this folder and its contents to the Recycle Bin?" :
            "Move this file to the Recycle Bin?");
        if (MessageBox.Show(this, $"{question}\n\n{path}\n{F("{0} allocated in this scan", ScanNode.FormatSize(node.Bytes))}",
            T("Move to Recycle Bin"), MessageBoxButtons.YesNo, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2)
            != DialogResult.Yes)
            return;
        if (tree != liveTree || !liveTree.Contains(node) || ShellActions.RecycleIdentity(path, node.IsDirectory) != identity)
            throw new IOException("The item changed while the confirmation was open.");
        ShellActions.Recycle(path);
        recycledBytes += node.Bytes;
        if (liveTree.Remove(node))
            RefreshTree();
        UpdateFreeSpace();
        nextSpaceCheck = 0;
    });

    private void WithError(Action action)
    {
        try { action(); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or ExternalException or ArgumentException or Win32Exception)
        {
            MessageBox.Show(this, T(error.Message), "WinSniffer", MessageBoxButtons.OK, MessageBoxIcon.Information);
        }
    }

    private bool AcceptDrop(DragEventArgs e)
    {
        bool accepted = cancellation is null && dropFolder is not null;
        e.Effect = accepted ? DragDropEffects.Link : DragDropEffects.None;
        return accepted;
    }

    private static string? DropTarget(IDataObject? data)
    {
        if (data?.GetData(DataFormats.FileDrop) is not string[] { Length: > 0 } paths)
            return null;
        string path = paths[0];
        return Directory.Exists(path) ? path : File.Exists(path) ? Path.GetDirectoryName(path) : null;
    }

    protected override void OnHandleCreated(EventArgs e)
    {
        base.OnHandleCreated(e);
        Theme.ApplyFrame(Handle);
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
        // History, parent and depth, matching the Mac's ⌘[, ⌘], ⌘↑ and ⌘− / ⌘=.
        switch (keyData)
        {
            case Keys.Alt | Keys.Left when back.Enabled:
                Travel(historyIndex - 1);
                return true;
            case Keys.Alt | Keys.Right when forward.Enabled:
                Travel(historyIndex + 1);
                return true;
            case Keys.Alt | Keys.Up when up.Enabled && current?.Parent is { } parent:
                Zoom(parent);
                return true;
            case Keys.Control | Keys.OemMinus or Keys.Control | Keys.Subtract when depth.Value > depth.Minimum:
                depth.Value--;
                return true;
            case Keys.Control | Keys.Oemplus or Keys.Control | Keys.Add when depth.Value < depth.Maximum:
                depth.Value++;
                return true;
        }
        // Actions on the selected tile while the map has focus: Delete recycles (after confirmation), Space
        // previews and Ctrl+C copies the path, like ⌘⌫, Space and Copy Path on the Mac.
        if (map.Focused && selection is { } item)
        {
            switch (keyData)
            {
                case Keys.Delete when cancellation is null && !item.Skipped:
                    Recycle(item);
                    return true;
                case Keys.Space:
                    Preview(item);
                    return true;
                case Keys.Control | Keys.C:
                    WithError(() => Clipboard.SetText(item.FullPath));
                    return true;
            }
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
            languageMenu.Dispose();
            appearanceMenu.Dispose();
            updatesMenu.Dispose();
        }
        base.Dispose(disposing);
    }
}
