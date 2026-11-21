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
    // Satin panes matching the Mac palette: warm sand folders and cool slate files, each a slightly translucent
    // sweep from a lit top-left corner to a shaded bottom-right one.
    private static readonly (int Rgb, int Alpha)[] Sand = [(0xF0D6B3, 240), (0xD4B38F, 235), (0xA88566, 235)];
    private static readonly (int Rgb, int Alpha)[] Slate = [(0x99A6C4, 240), (0x757A9E, 235), (0x524F75, 235)];
    // Open folders and unreadable leaves are thin tints, denser at the top, over the frosted backdrop.
    private static readonly (int Rgb, int Top, int Bottom) Frame = (0xFFDBAD, 19, 15);
    private static readonly (int Rgb, int Top, int Bottom) Unavailable = (0xFFFFFF, 23, 17);
    private const double DimOpacity = 0.22;
    private static readonly ColorBlend HoverGlow = GlowGradient(0xFFF0D4, 26, 67, 31);
    private static readonly ColorBlend UpdateGlow = GlowGradient(0xFFC475, 16, 48, 22);
    private static readonly Color SandInk = Rgb(0x291C12);
    private static readonly Color SlateInk = Rgb(0xF7F8FA);
    private static readonly Color PaleInk = Theme.Text;
    private static readonly Color DimInk = Theme.Blend(Theme.Text, Rgb(0x20242E), 0.3);
    private readonly ToolTip tooltip = new() { OwnerDraw = true };
    private readonly Font tooltipFont = new("Segoe UI", 9);
    private string tooltipText = "";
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
    public TreemapView()
    {
        SetStyle(ControlStyles.OptimizedDoubleBuffer | ControlStyles.AllPaintingInWmPaint |
            ControlStyles.UserPaint | ControlStyles.ResizeRedraw | ControlStyles.Selectable, true);
        BackColor = Theme.BackdropBottom;
        TabStop = true;
        ApplyLanguage();
        tooltipTimer.Tick += (_, _) => ShowIdleTooltip();
        // A dark material tooltip, like the Mac's, instead of the stock light one.
        tooltip.Popup += (_, e) => e.ToolTipSize =
            TextRenderer.MeasureText(tooltipText, tooltipFont, Size.Empty, TextFormatFlags.NoPrefix) + new Size(18, 12);
        tooltip.Draw += (_, e) =>
        {
            using var fill = new SolidBrush(Theme.Menu);
            e.Graphics.FillRectangle(fill, e.Bounds);
            using var border = new Pen(Theme.ControlBorder);
            e.Graphics.DrawRectangle(border, e.Bounds.X, e.Bounds.Y, e.Bounds.Width - 1, e.Bounds.Height - 1);
            TextRenderer.DrawText(e.Graphics, tooltipText, tooltipFont, Rectangle.Inflate(e.Bounds, -9, -6),
                Theme.Text, TextFormatFlags.NoPrefix | TextFormatFlags.Left | TextFormatFlags.Top);
        };
    }

    protected override void OnPaintBackground(PaintEventArgs e)
    {
        // The Mac's stand-in for its blurred desktop: a diagonal from the top-left to a point 30 % across the bottom.
        if (ClientSize.Width < 1 || ClientSize.Height < 1)
            return;
        // GDI+ repeats a gradient past its end point, so stretch it to the far corner and hold the end colour.
        float w = ClientSize.Width, h = ClientSize.Height;
        float dx = w * 0.3f, dy = h;
        float reach = Math.Max(1, (w * dx + h * dy) / (dx * dx + dy * dy));
        using var backdrop = new LinearGradientBrush(new PointF(0, 0), new PointF(dx * reach, dy * reach),
            Theme.BackdropTop, Theme.BackdropBottom)
        {
            InterpolationColors = new ColorBlend
            {
                Colors = [Theme.BackdropTop, Theme.BackdropBottom, Theme.BackdropBottom],
                Positions = [0, Math.Min(0.999f, 1 / reach), 1]
            }
        };
        e.Graphics.FillRectangle(backdrop, e.ClipRectangle);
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
            TextRenderer.DrawText(e.Graphics, T(empty), Font, ClientRectangle, Theme.Muted,
                TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix);
            return;
        }

        e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
        foreach (var cell in cells)
        {
            if (e.ClipRectangle.IntersectsWith(cell.Bounds))
                DrawTile(e.Graphics, cell);
        }

        // Frosted grain over all the glass, under the glow and the labels.
        e.Graphics.FillRectangle(Theme.Grain, e.ClipRectangle);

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
                DrawLabel(e.Graphics, cell);
        }

        // Outlines go last: the selection in the accent colour, then the hovered tile. A hovered folder is marked
        // mostly by its glow; a hovered file gets a light wash and a bright outline.
        foreach (var cell in cells)
        {
            if (cell.Node == selected && e.ClipRectangle.IntersectsWith(cell.Bounds))
            {
                using var outline = PaneShape(cell.Bounds, 1);
                using var pen = new Pen(Theme.Accent, 2.5f);
                e.Graphics.DrawPath(pen, outline);
            }
        }
        foreach (var cell in cells)
        {
            if (cell.Node != hovered || !e.ClipRectangle.IntersectsWith(cell.Bounds))
                continue;
            using var outline = PaneShape(cell.Bounds, 1);
            if (!cell.Node.IsDirectory)
            {
                using var wash = new SolidBrush(Color.FromArgb(26, Color.White));
                e.Graphics.FillPath(wash, outline);
            }
            using var pen = new Pen(Color.FromArgb(cell.Node.IsDirectory ? 140 : 230, Color.White), 1.5f);
            e.Graphics.DrawPath(pen, outline);
        }
    }

    private void DrawTile(Graphics graphics, MapCell cell)
    {
        var node = cell.Node;
        double opacity = IsDimmed(cell) ? DimOpacity : 1;
        bool unavailable = !cell.Expanded && (node.Unreadable || node.Skipped);
        var bounds = cell.Bounds;
        bool solid = !cell.Expanded && !unavailable;
        var satin = node.IsDirectory ? Sand : Slate;
        var tint = cell.Expanded ? Frame : Unavailable;

        if (Math.Min(bounds.Width, bounds.Height) < 7)
        {
            using var smallFill = new SolidBrush(solid
                ? Theme.Alpha((int)(satin[1].Alpha * opacity), satin[1].Rgb)
                : Theme.Alpha((int)(tint.Top * opacity), tint.Rgb));
            graphics.FillRectangle(smallFill, bounds);
            return;
        }

        using var pane = PaneShape(bounds, 0.5f);
        if (solid)
        {
            // Satin sweep from the lit top-left corner to the shaded bottom-right, like folded paper.
            using var fill = new LinearGradientBrush(bounds, Color.Black, Color.Black, 45, true)
            {
                InterpolationColors = new ColorBlend
                {
                    Colors = satin.Select(stop => Theme.Alpha((int)(stop.Alpha * opacity), stop.Rgb)).ToArray(),
                    Positions = [0, 0.45f, 1]
                }
            };
            graphics.FillPath(fill, pane);
        }
        else
        {
            // Lit from above: slightly denser at the top, thinning towards the bottom.
            using var fill = new LinearGradientBrush(bounds, Theme.Alpha((int)(tint.Top * opacity), tint.Rgb),
                Theme.Alpha((int)(tint.Bottom * opacity), tint.Rgb), LinearGradientMode.Vertical);
            graphics.FillPath(fill, pane);
        }

        if (unavailable)
        {
            var state = graphics.Save();
            graphics.SetClip(pane, CombineMode.Intersect);
            using var hatch = new Pen(Color.FromArgb((int)(33 * opacity), Color.White), 1);
            for (int x = bounds.Left - bounds.Height; x < bounds.Right; x += 7)
                graphics.DrawLine(hatch, x, bounds.Bottom, x + bounds.Height, bounds.Top);
            graphics.Restore(state);
        }

        if (bounds.Width <= 5 || bounds.Height <= 5)
            return;
        // A dark hairline rim around every pane, then a bright top edge fading out down the sides, like light
        // catching the rim of a pane of glass.
        using var rim = new Pen(Color.FromArgb((int)(97 * opacity), Color.Black), 1);
        graphics.DrawPath(rim, pane);
        using var inner = PaneShape(bounds, 1.25f);
        float fade = Math.Min(bounds.Height, 46f) / bounds.Height;
        using var light = new LinearGradientBrush(bounds, Color.White, Color.White, LinearGradientMode.Vertical)
        {
            InterpolationColors = new ColorBlend
            {
                Colors = fade < 0.999f
                    ? [Color.FromArgb((int)(77 * opacity), Color.White), Color.FromArgb(0, Color.White),
                        Color.FromArgb(0, Color.White)]
                    : [Color.FromArgb((int)(77 * opacity), Color.White), Color.FromArgb(0, Color.White)],
                Positions = fade < 0.999f ? [0, fade, 1] : [0, 1]
            }
        };
        using var highlight = new Pen(light, 1);
        graphics.DrawPath(highlight, inner);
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

    /// <summary>Name and size colours: dark ink on sand, light ink on slate and on the glass tints.</summary>
    private (Color Name, Color Size) LabelColors(MapCell cell)
    {
        if (IsDimmed(cell))
            return (DimInk, DimInk);
        var node = cell.Node;
        if (cell.Expanded || node.Unreadable || node.Skipped)
            return (PaleInk, Theme.Muted);
        // The size line is the ink at 70 % over the middle of the satin sweep.
        return node.IsDirectory
            ? (SandInk, Theme.Blend(SandInk, Rgb(Sand[1].Rgb), 0.7))
            : (SlateInk, Theme.Blend(SlateInk, Rgb(Slate[1].Rgb), 0.7));
    }

    private static GraphicsPath PaneShape(Rectangle bounds, float inset)
    {
        var rect = RectangleF.Inflate(bounds, -inset, -inset);
        var shape = new GraphicsPath();
        float radius = Math.Min(6, Math.Min(rect.Width, rect.Height) / 3.5f);
        if (radius >= 1)
            shape.AddRoundedRectangle(rect, new SizeF(radius, radius));
        else if (rect.Width > 0 && rect.Height > 0)
            shape.AddRectangle(rect);
        return shape;
    }

    private static ColorBlend GlowGradient(int rgb, int start, int center, int end) => new()
    {
        Colors = [Color.FromArgb(start, Rgb(rgb)), Color.FromArgb(center, Rgb(rgb)), Color.FromArgb(end, Rgb(rgb))],
        Positions = [0, 0.5f, 1]
    };

    private static Color Rgb(int value) => Color.FromArgb(255, Color.FromArgb(value));

    private void DrawLabel(Graphics graphics, MapCell cell)
    {
        var bounds = cell.Bounds;
        if (bounds.Width < 20 || cell.HeaderHeight < 17)
            return;
        var (ink, sizeInk) = LabelColors(cell);
        string size = cell.Node.Unreadable ? T("Unreadable") : cell.Node.Skipped ? T("Skipped") :
            ScanNode.FormatSize(cell.Node.Bytes);

        if (cell.Expanded)
        {
            // The header reads "name — size", as on the Mac. When that cannot fit, show the name alone rather
            // than clipping the size.
            int padding = bounds.Width >= 44 ? 7 : 4;
            var header = new Rectangle(bounds.X + padding, bounds.Y + 2, bounds.Width - 2 * padding,
                Math.Min(23, cell.HeaderHeight - 4));
            string title = $"{cell.Node.Name} — {size}";
            if (FindFont(graphics, title, titleFonts, header.Width, header.Height) is { } titleFont)
                TextRenderer.DrawText(graphics, title, titleFont, header, ink, LabelFlags);
            else if (FitFont(graphics, cell.Node.Name, titleFonts, header.Width, header.Height) is { } nameFont)
                TextRenderer.DrawText(graphics, cell.Node.Name, nameFont, header, ink, LabelFlags);
            return;
        }

        // Leaves centre the name with the size on a second line when there is room, as on the Mac.
        var area = Rectangle.Inflate(bounds, -4, -2);
        var font = FitFont(graphics, cell.Node.Name, titleFonts, area.Width, area.Height);
        if (font is null)
            return;
        int nameHeight = MeasureLabel(graphics, cell.Node.Name, font).Height;
        var sizeFont = FindFont(graphics, size, detailFonts, area.Width, area.Height - nameHeight);
        int sizeHeight = sizeFont is null ? 0 : MeasureLabel(graphics, size, sizeFont).Height;
        int top = area.Y + (area.Height - nameHeight - sizeHeight) / 2;
        const TextFormatFlags centered = LabelFlags | TextFormatFlags.HorizontalCenter;
        TextRenderer.DrawText(graphics, cell.Node.Name, font, new Rectangle(area.X, top, area.Width, nameHeight),
            ink, centered);
        if (sizeFont is not null)
            TextRenderer.DrawText(graphics, size, sizeFont,
                new Rectangle(area.X, top + nameHeight, area.Width, sizeHeight), sizeInk, centered);
    }

    /// <summary>The largest font that fits, or the smallest one when the name can be ellipsized to fit.</summary>
    private static Font? FitFont(Graphics graphics, string text, Font[] fonts, int width, int height)
    {
        if (FindFont(graphics, text, fonts, width, height) is { } font)
            return font;
        var minimum = MeasureLabel(graphics, "M…", fonts[^1]);
        return minimum.Width <= width && minimum.Height <= height ? fonts[^1] : null;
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
        tooltipText = DescribeHover(node, DateTime.UtcNow);
        tooltip.Show(tooltipText, this, point + offset, 19000);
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
            tooltipFont.Dispose();
            foreach (var font in titleFonts)
                font.Dispose();
            foreach (var font in detailFonts)
                font.Dispose();
        }
        base.Dispose(disposing);
    }
}
