using System.Drawing.Drawing2D;
using static WinSniffer.UiText;

namespace WinSniffer;

internal record MapCell(ScanNode Node, Rectangle Bounds, int Depth, bool Expanded)
{
    public int HeaderHeight => Expanded ? 29 : Bounds.Height;
}

internal static class TreemapLayout
{
    public static List<MapCell> Build(ScanNode root, Rectangle bounds, int levels)
    {
        var cells = new List<MapCell>();
        Place(root, bounds, 0);
        return cells;

        void Place(ScanNode folder, RectangleF area, int depth)
        {
            if (folder.Children.Count == 0 || area.Width < 6 || area.Height < 6)
                return;

            const int siblingLimit = 1000;
            var children = folder.Children.Take(siblingLimit)
                .Where(node => node.Bytes > 0 || node.IsDirectory || node.Unreadable || node.Skipped ||
                    folder.Children.Count <= 45)
                .ToArray();
            if (children.Length == 0)
                return;

            // Reserve a small share for empty and unavailable entries so they remain discoverable.
            int emptyCount = children.Count(node => node.Bytes == 0);
            double emptyWeight = folder.Bytes == 0 || emptyCount == 0 ? 1 : folder.Bytes * 0.07 / emptyCount;
            double scale = (double)area.Width * area.Height /
                (Math.Max((double)folder.Bytes, children.Sum(node => (double)node.Bytes)) + emptyCount * emptyWeight);
            double[] sizes = children.Select(node => (node.Bytes == 0 ? emptyWeight : node.Bytes) * scale).ToArray();

            for (int start = 0; start < children.Length && cells.Count < 3500;)
            {
                if (area.Width < 1 || area.Height < 1)
                    break;

                bool vertical = area.Width >= area.Height;
                double edge = vertical ? area.Height : area.Width;
                int end = start + 1;
                double sum = sizes[start];
                double min = sum, max = sum;
                while (end < sizes.Length)
                {
                    double next = sizes[end];
                    double nextMin = Math.Min(min, next), nextMax = Math.Max(max, next);
                    if (Aspect(sum + next, nextMin, nextMax, edge) > Aspect(sum, min, max, edge))
                        break;
                    sum += next;
                    min = nextMin;
                    max = nextMax;
                    end++;
                }

                float strip = (float)(sum / edge);
                float offset = vertical ? area.Top : area.Left;
                for (int index = start; index < end && cells.Count < 3500; index++)
                {
                    float length = (float)(sizes[index] / strip);
                    var rectangle = vertical ? new RectangleF(area.Left, offset, strip, length)
                                             : new RectangleF(offset, area.Top, length, strip);
                    offset += length;
                    rectangle = RectangleF.Intersect(rectangle, area);
                    var cell = Rectangle.Truncate(rectangle);
                    cell.Width -= 2;
                    cell.Height -= 2;
                    if (cell.Width < 3 || cell.Height < 3)
                        continue;

                    var node = children[index];
                    bool expanded = depth + 1 < levels && node.IsDirectory && node.Children.Count > 0 &&
                        cell.Width >= 64 && cell.Height >= 55;
                    var tile = new MapCell(node, cell, depth, expanded);
                    cells.Add(tile);
                    if (expanded)
                        Place(node, new RectangleF(cell.X + 5, cell.Y + tile.HeaderHeight,
                            cell.Width - 8, cell.Height - tile.HeaderHeight - 3), depth + 1);
                }

                area = vertical
                    ? RectangleF.FromLTRB(area.Left + strip, area.Top, area.Right, area.Bottom)
                    : RectangleF.FromLTRB(area.Left, area.Top + strip, area.Right, area.Bottom);
                start = end;
            }
        }
    }

    private static double Aspect(double total, double min, double max, double side)
    {
        double ratio = total * total / (side * side);
        return Math.Max(max / ratio, ratio / min);
    }
}

internal sealed class TreemapView : Control
{
    private static readonly ColorBlend Sand = Gradient(0xEFD6B2, 0xD3B38F, 0xA68667);
    private static readonly ColorBlend Slate = Gradient(0x637292, 0x515C7F, 0x3B3C59);
    private static readonly ColorBlend Frame = Gradient(0x57473E, 0x443933, 0x2D2B33);
    private static readonly ColorBlend Unavailable = Gradient(0x655B74, 0x50465F, 0x373144);
    private static readonly ColorBlend Dimmed = Gradient(0x3E4651, 0x313945, 0x272C36);
    private static readonly ColorBlend HoverGlow = GlowGradient(0xFFF0D4, 26, 67, 31);
    private static readonly ColorBlend UpdateGlow = GlowGradient(0xFFC475, 16, 48, 22);
    private static readonly Color PaleInk = Rgb(0xFFF9F0);
    private static readonly Color SandInk = Rgb(0x2B211B);
    private readonly ToolTip tooltip = new();
    private readonly System.Windows.Forms.Timer tooltipTimer = new() { Interval = 350 };
    private List<MapCell> cells = [];
    private ScanNode? root;
    private ScanNode? hovered;
    private ScanNode? selected;
    private Point? pointer;
    private string filter = "";
    private int levels = 2;
    private bool scanning;
    private bool tooltipShown;
    private readonly Font[] titleFonts = [new("Segoe UI Semibold", 9), new("Segoe UI Semibold", 8),
        new("Segoe UI Semibold", 7)];
    private readonly Font[] detailFonts = [new("Segoe UI", 8), new("Segoe UI", 7)];
    private const TextFormatFlags LabelFlags = TextFormatFlags.NoPrefix | TextFormatFlags.EndEllipsis |
        TextFormatFlags.SingleLine | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPadding;

    public event Action<ScanNode>? OpenRequested;
    public event Action<ScanNode, Point>? MenuRequested;
    public event Action<ScanNode?>? SelectionChanged;
    public static readonly Color Surface = Rgb(0x191B23);

    public TreemapView()
    {
        SetStyle(ControlStyles.OptimizedDoubleBuffer | ControlStyles.AllPaintingInWmPaint |
            ControlStyles.UserPaint | ControlStyles.ResizeRedraw | ControlStyles.Selectable, true);
        BackColor = Surface;
        TabStop = true;
        ApplyLanguage();
        tooltipTimer.Tick += (_, _) => ShowIdleTooltip();
    }

    public void ApplyLanguage()
    {
        AccessibleName = T("Disk usage treemap");
        AccessibleDescription = T("Use the arrow keys to select a tile, Enter to open it, and Shift+F10 for actions.");
        DismissTooltip();
        Invalidate();
    }

    public void Display(ScanNode? node, int depth, string query, bool isScanning)
    {
        bool rebuild = root != node || levels != depth;
        string? selectionPath = root != node && root?.FullPath == node?.FullPath ? selected?.FullPath : null;
        if (root != node && selectionPath is null)
            FocusTile(null);
        root = node;
        levels = depth;
        filter = query;
        scanning = isScanning;
        if (rebuild)
            Rebuild(selectionPath);
        else
            RefreshHover();
        Invalidate();
    }

    private void Rebuild(string? selectionPath = null)
    {
        var area = Rectangle.Inflate(ClientRectangle, -9, -9);
        cells = root is null ? [] : TreemapLayout.Build(root, area, levels);
        if (selectionPath is not null)
            FocusTile(cells.Find(cell => cell.Node.FullPath == selectionPath)?.Node);
        else if (selected is not null && !cells.Any(cell => cell.Node == selected))
            FocusTile(null);
        RefreshHover();
    }

    public void RefreshLayout()
    {
        Rebuild();
        Invalidate();
    }

    protected override void OnResize(EventArgs e)
    {
        base.OnResize(e);
        Rebuild();
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        base.OnPaint(e);
        if (cells.Count == 0)
        {
            string empty = scanning ? "Reading files…" : root switch
            {
                null => "Choose a folder or drive to begin",
                { Skipped: true } => "Links and mounted folders are skipped",
                { Unreadable: true } => "Windows denied access or could not read this folder",
                _ => "This folder has no items to display"
            };
            TextRenderer.DrawText(e.Graphics, T(empty), Font, ClientRectangle, Color.FromArgb(191, 204, 221),
                TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix);
            return;
        }

        e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
        foreach (var cell in cells)
        {
            if (e.ClipRectangle.IntersectsWith(cell.Bounds))
                DrawTile(e.Graphics, cell);
        }

        // Paint the glow over the whole folder, including nested content, then paint crisp labels.
        foreach (var cell in cells)
        {
            if (cell.Node.IsDirectory && (cell.Node == hovered || cell.Node.IsUpdating) &&
                e.ClipRectangle.IntersectsWith(cell.Bounds))
                DrawFolderGlow(e.Graphics, cell.Bounds, cell.Node == hovered ? HoverGlow : UpdateGlow);
        }

        foreach (var cell in cells)
        {
            if (e.ClipRectangle.IntersectsWith(cell.Bounds))
                DrawLabel(e.Graphics, cell, LabelColor(cell));
        }

        foreach (var cell in cells)
        {
            bool selectedTile = cell.Node == selected;
            bool hoveredFile = cell.Node == hovered && !cell.Node.IsDirectory;
            if (!e.ClipRectangle.IntersectsWith(cell.Bounds) || !(selectedTile || hoveredFile))
                continue;

            using var outline = PaneShape(cell.Bounds, 1.5f);
            using var pen = new Pen(selectedTile ? Rgb(0xFFE2A7) : Rgb(0xFFF5E4), 2);
            e.Graphics.DrawPath(pen, outline);
        }
    }

    private void DrawTile(Graphics graphics, MapCell cell)
    {
        var node = cell.Node;
        bool dim = IsDimmed(cell);
        bool unavailable = node.Unreadable || node.Skipped;
        var colors = dim ? Dimmed : unavailable ? Unavailable : cell.Expanded ? Frame : node.IsDirectory ? Sand : Slate;
        var bounds = cell.Bounds;
        if (Math.Min(bounds.Width, bounds.Height) < 7)
        {
            using var smallFill = new SolidBrush(colors.Colors[1]);
            graphics.FillRectangle(smallFill, bounds);
            return;
        }

        using var pane = PaneShape(bounds, 0.5f);
        using var fill = new LinearGradientBrush(bounds, Color.Black, Color.Black, 45, true)
            { InterpolationColors = colors };
        graphics.FillPath(fill, pane);
        if (unavailable)
        {
            using var hatch = new HatchBrush(HatchStyle.ForwardDiagonal, Color.FromArgb(dim ? 18 : 36, Color.White),
                Color.Transparent);
            graphics.FillPath(hatch, pane);
        }

        // A stronger rim distinguishes a folder from both its children and neighboring files.
        float rimWidth = node.IsDirectory ? 2 : 1;
        Color rim = dim ? Rgb(0x505766) : node.IsDirectory
            ? unavailable ? Rgb(0xA99AB7) : cell.Expanded ? Rgb(0xBF9A76) : Rgb(0x796049)
            : Rgb(0x34394E);
        using var rimPath = PaneShape(bounds, rimWidth / 2);
        using var rimPen = new Pen(rim, rimWidth);
        graphics.DrawPath(rimPen, rimPath);
        if (bounds.Width >= 20 && bounds.Height >= 16)
        {
            using var inset = PaneShape(bounds, rimWidth + 0.5f);
            using var light = new LinearGradientBrush(bounds, Color.FromArgb(dim ? 22 : 90, Color.White),
                Color.FromArgb(0, Color.White), LinearGradientMode.Vertical);
            using var highlight = new Pen(light);
            graphics.DrawPath(highlight, inset);
        }

    }

    private static void DrawFolderGlow(Graphics graphics, Rectangle bounds, ColorBlend colors)
    {
        using var pane = PaneShape(bounds, 1);
        using var glow = new LinearGradientBrush(bounds, Color.Black, Color.Black, 45, true)
            { InterpolationColors = colors };
        graphics.FillPath(glow, pane);
    }

    private bool IsDimmed(MapCell cell) => !cell.Expanded && filter.Length > 0 &&
        !cell.Node.Name.Contains(filter, StringComparison.OrdinalIgnoreCase);

    private Color LabelColor(MapCell cell) => IsDimmed(cell) ? Rgb(0xB6BDCA)
        : cell.Node.IsDirectory && !cell.Expanded && !cell.Node.Unreadable && !cell.Node.Skipped ? SandInk : PaleInk;

    private static GraphicsPath PaneShape(Rectangle bounds, float inset)
    {
        var rect = RectangleF.Inflate(bounds, -inset, -inset);
        var shape = new GraphicsPath();
        float radius = Math.Min(5, Math.Min(rect.Width, rect.Height) / 3);
        if (radius >= 1)
            shape.AddRoundedRectangle(rect, new SizeF(radius, radius));
        else if (rect.Width > 0 && rect.Height > 0)
            shape.AddRectangle(rect);
        return shape;
    }

    private static ColorBlend Gradient(int light, int middle, int shade) => new()
    {
        Colors = [Rgb(light), Rgb(middle), Rgb(shade)],
        Positions = [0, 0.45f, 1]
    };

    private static ColorBlend GlowGradient(int rgb, int start, int center, int end) => new()
    {
        Colors = [Color.FromArgb(start, Rgb(rgb)), Color.FromArgb(center, Rgb(rgb)), Color.FromArgb(end, Rgb(rgb))],
        Positions = [0, 0.5f, 1]
    };

    private static Color Rgb(int value) => Color.FromArgb(255, Color.FromArgb(value));

    private void DrawLabel(Graphics graphics, MapCell cell, Color foreground)
    {
        if (cell.Bounds.Width < 20 || cell.HeaderHeight < 17)
            return;
        int padding = cell.Bounds.Width >= 44 ? 7 : 4;
        var label = new Rectangle(cell.Bounds.X + padding, cell.Bounds.Y + 2,
            cell.Bounds.Width - 2 * padding, Math.Min(23, cell.HeaderHeight - 4));
        string size = cell.Node.Unreadable ? T("Unreadable") : cell.Node.Skipped ? T("Skipped") :
            ScanNode.FormatSize(cell.Node.Bytes);
        if (cell.Expanded)
        {
            // Give the name most of the header. Drop the size when even its smallest font won't fit.
            var sizeFont = FindFont(graphics, size, detailFonts, label.Width / 3, label.Height);
            if (sizeFont is not null)
            {
                int width = MeasureLabel(graphics, size, sizeFont).Width;
                TextRenderer.DrawText(graphics, size, sizeFont,
                    new Rectangle(label.Right - width, label.Y, width, label.Height),
                    foreground, LabelFlags | TextFormatFlags.Right);
                label.Width -= width + 6;
            }
        }
        DrawFittedLabel(graphics, cell.Node.Name, titleFonts, label, foreground, ellipsize: true);
        if (!cell.Expanded && cell.Bounds.Height >= 44)
        {
            label.Y += 23;
            label.Height = Math.Min(label.Height, cell.Bounds.Bottom - label.Y - 2);
            DrawFittedLabel(graphics, size, detailFonts, label, foreground, ellipsize: false);
        }
    }

    private static void DrawFittedLabel(Graphics graphics, string text, Font[] fonts, Rectangle bounds,
        Color color, bool ellipsize)
    {
        var font = FindFont(graphics, text, fonts, bounds.Width, bounds.Height);
        if (font is null && ellipsize)
        {
            var minimum = MeasureLabel(graphics, "M…", fonts[^1]);
            if (minimum.Width <= bounds.Width && minimum.Height <= bounds.Height)
                font = fonts[^1];
        }
        if (font is not null)
            TextRenderer.DrawText(graphics, text, font, bounds, color, LabelFlags);
    }

    private static Font? FindFont(Graphics graphics, string text, Font[] fonts, int width, int height)
    {
        foreach (var font in fonts)
        {
            var size = MeasureLabel(graphics, text, font);
            if (size.Width <= width && size.Height <= height)
                return font;
        }
        return null;
    }

    private static Size MeasureLabel(Graphics graphics, string text, Font font) =>
        TextRenderer.MeasureText(graphics, text, font, Size.Empty, LabelFlags & ~TextFormatFlags.EndEllipsis);

    private ScanNode? Hit(Point point)
    {
        for (int index = cells.Count - 1; index >= 0; index--)
        {
            if (cells[index].Bounds.Contains(point))
                return cells[index].Node;
        }
        return null;
    }

    private void InvalidateTile(ScanNode? node)
    {
        if (node is null)
            return;
        foreach (var cell in cells)
        {
            if (cell.Node != node)
                continue;
            Invalidate(cell.Bounds);
            return;
        }
    }

    public static string Describe(ScanNode node) =>
        $"{node.FullPath}\n{F("{0} allocated", ScanNode.FormatSize(node.Bytes))}" +
        (node.IsDirectory ? $" · {Unit(node.Files, "file")}" : "") +
        (node.Skipped ? $"\n{T("Link, mount point, or cloud placeholder skipped")}" : "") +
        (node.Issues > 0 ? $"\n{F("{0:N0} unreadable", node.Issues)}" : "");

    internal static string DescribeHover(ScanNode node, DateTime now) =>
        Describe(node) +
        $"\n\n{T("Creation")}: {FormatAge(node.Times.Created, now)}" +
        $"\n{T("Modified")}: {FormatAge(node.Times.Modified, now)}" +
        $"\n{T("Accessed")}: {FormatAge(node.Times.Accessed, now)}";

    private static string FormatAge(DateTime timestamp, DateTime now)
    {
        if (timestamp <= DateTime.FromFileTimeUtc(0))
            return T("Unavailable");

        TimeSpan difference = now - timestamp;
        TimeSpan age = difference.Duration();
        if (age.TotalSeconds < 1)
            return T("just now");
        string text = age.Days >= 365 ? Units(age.Days / 365, "year", age.Days % 365, "day")
            : age.Days > 0 ? Units(age.Days, "day", age.Hours, "hour")
            : age.Hours > 0 ? Units(age.Hours, "hour", age.Minutes, "minute")
            : age.Minutes > 0 ? Units(age.Minutes, "minute", age.Seconds, "second")
            : Unit(age.Seconds, "second");
        return F(difference < TimeSpan.Zero ? "in {0}" : "{0} ago", text);

        static string Units(int count, string name, int remainder, string next) =>
            Unit(count, name) + (remainder > 0 ? " " + Unit(remainder, next) : "");
    }

    private void RefreshHover(bool moved = false)
    {
        var node = pointer is { } point ? Hit(point) : null;
        bool changed = hovered != node;
        if (!changed && !moved)
            return;

        // Live snapshots replace the nodes even when the cursor is still over the same path.
        bool sameItem = changed && !moved && node is not null && hovered is not null &&
            string.Equals(node.FullPath, hovered.FullPath, StringComparison.Ordinal);
        var previous = hovered;
        hovered = node;
        if (!sameItem)
        {
            DismissTooltip();
            if (node is not null)
                tooltipTimer.Start();
        }
        if (changed)
        {
            InvalidateTile(previous);
            InvalidateTile(node);
        }
    }

    private void ShowIdleTooltip()
    {
        tooltipTimer.Stop();
        if (hovered is not { } node || pointer is not { } point || !Visible || !IsHandleCreated ||
            PointToClient(MousePosition) != point || MouseButtons != MouseButtons.None)
            return;

        var offset = new Size(12, Math.Max(16, Cursor.Size.Height / 2));
        tooltip.Show(DescribeHover(node, DateTime.UtcNow), this, point + offset, 19000);
        tooltipShown = true;
    }

    private void DismissTooltip()
    {
        tooltipTimer.Stop();
        if (tooltipShown && IsHandleCreated)
            tooltip.Hide(this);
        tooltipShown = false;
    }

    private void FocusTile(ScanNode? node)
    {
        if (selected == node)
            return;
        var previous = selected;
        selected = node;
        SelectionChanged?.Invoke(node);
        InvalidateTile(previous);
        InvalidateTile(node);
    }

    protected override void OnMouseMove(MouseEventArgs e)
    {
        if (pointer == e.Location)
            return;
        pointer = e.Location;
        RefreshHover(moved: true);
    }

    protected override void OnMouseLeave(EventArgs e)
    {
        pointer = null;
        RefreshHover(moved: true);
    }
    protected override void OnMouseDown(MouseEventArgs e)
    {
        base.OnMouseDown(e);
        DismissTooltip();
        Focus();
        var target = Hit(e.Location);
        FocusTile(target);
        if (e.Button == MouseButtons.Right && target is not null)
            MenuRequested?.Invoke(target, e.Location);
    }
    protected override void OnMouseDoubleClick(MouseEventArgs e)
    {
        if (e.Button == MouseButtons.Left && Hit(e.Location) is { Skipped: false } target)
            OpenRequested?.Invoke(target);
    }

    protected override bool IsInputKey(Keys keyData) => (keyData & Keys.KeyCode) is
        Keys.Left or Keys.Right or Keys.Up or Keys.Down or Keys.Enter || base.IsInputKey(keyData);

    protected override void OnKeyDown(KeyEventArgs e)
    {
        base.OnKeyDown(e);
        if (cells.Count == 0)
            return;

        int index = cells.FindIndex(cell => cell.Node == selected);
        if (e.KeyCode is Keys.Left or Keys.Right or Keys.Up or Keys.Down)
        {
            int step = e.KeyCode is Keys.Right or Keys.Down ? 1 : -1;
            FocusTile(cells[index < 0 ? 0 : (index + step + cells.Count) % cells.Count].Node);
            e.Handled = true;
        }
        else if (e.KeyCode == Keys.Enter && selected is { Skipped: false } item)
        {
            OpenRequested?.Invoke(item);
            e.Handled = true;
        }
        else if ((e.KeyCode == Keys.Apps || e.Shift && e.KeyCode == Keys.F10) && index >= 0)
        {
            DismissTooltip();
            MenuRequested?.Invoke(cells[index].Node, cells[index].Bounds.Location);
            e.Handled = true;
        }
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            tooltipTimer.Dispose();
            tooltip.Dispose();
            foreach (var font in titleFonts)
                font.Dispose();
            foreach (var font in detailFonts)
                font.Dispose();
        }
        base.Dispose(disposing);
    }
}
