using System.ComponentModel;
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
    private readonly record struct LeafLabel(Font NameFont, Rectangle NameBounds, string Detail,
        Font? DetailFont, Rectangle DetailBounds);

    // Satin panes matching the Mac palette: warm sand folders and cool slate files, each a slightly translucent
    // sweep from a lit top-left corner to a shaded bottom-right one.
    private const double DimOpacity = 0.22;
    private static readonly ColorBlend Sand = SatinGradient(0xF0D6B3, 0xD4B38F, 0xA88566);
    private static readonly ColorBlend Slate = SatinGradient(0x99A6C4, 0x757A9E, 0x524F75);
    private static readonly ColorBlend DimSand = DimGradient(Sand);
    private static readonly ColorBlend DimSlate = DimGradient(Slate);
    // Glass tints, rims, and ink follow the current appearance; the satin panes are the same in both.
    private static Color FrameTop => Theme.Current.FrameTop;
    private static Color FrameBottom => Theme.Current.FrameBottom;
    private static Color UnavailableTop => Theme.Current.UnavailableTop;
    private static Color UnavailableBottom => Theme.Current.UnavailableBottom;
    private static readonly ColorBlend HoverGlow = GlowGradient(0xFFF0D4, 26, 67, 31);
    private static readonly ColorBlend UpdateGlow = GlowGradient(0xFFC475, 16, 48, 22);
    private static readonly Color SandInk = Rgb(0x291C12);
    private static readonly Color SlateInk = Rgb(0xF7F8FA);
    private static Color PaleInk => Theme.Text;
    private readonly ToolTip tooltip = new() { OwnerDraw = true };
    private readonly Font tooltipFont = new("Segoe UI", 9);
    private string tooltipText = "";
    private readonly System.Windows.Forms.Timer tooltipTimer = new() { Interval = 350 };
    private List<MapCell> cells = [];
    private readonly Dictionary<ScanNode, LeafLabel?> leafLabels = [];
    private SizeF labelDpi;
    private ScanNode? root;
    private ScanNode? hovered;
    private ScanNode? selected;
    private Point? pointer;
    private string filter = "";
    private int levels = 2;
    private bool scanning;
    private bool tooltipShown;
    private bool dropTarget;

    /// <summary>Highlights the map while a folder is dragged over the window.</summary>
    [Browsable(false), DesignerSerializationVisibility(DesignerSerializationVisibility.Hidden)]
    public bool DropTarget
    {
        get => dropTarget;
        set
        {
            if (dropTarget == value)
                return;
            dropTarget = value;
            Invalidate();
        }
    }
    private readonly Font[] titleFonts = [new("Segoe UI Semibold", 9), new("Segoe UI Semibold", 8),
        new("Segoe UI Semibold", 7)];
    private readonly Font[] leafFonts = [new("Segoe UI", 10, FontStyle.Bold), new("Segoe UI", 9, FontStyle.Bold),
        new("Segoe UI", 8, FontStyle.Bold), new("Segoe UI", 7, FontStyle.Bold)];
    private readonly Font[] detailFonts = [new("Segoe UI", 9), new("Segoe UI", 8), new("Segoe UI", 7)];
    private const TextFormatFlags LabelFlags = TextFormatFlags.NoPrefix | TextFormatFlags.EndEllipsis |
        TextFormatFlags.SingleLine | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPadding;
    private const TextFormatFlags LeafLabelFlags = (LabelFlags & ~TextFormatFlags.NoPadding) |
        TextFormatFlags.HorizontalCenter;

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

    /// <summary>Repaints in the current appearance.</summary>
    public void ApplyTheme()
    {
        BackColor = Theme.BackdropBottom;
        DismissTooltip();
        Invalidate();
    }

    public void ApplyLanguage()
    {
        AccessibleName = T("Disk usage treemap");
        AccessibleDescription = T("Use the arrow keys to select a tile, Enter to open it, and Shift+F10 for actions.");
        leafLabels.Clear();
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
        leafLabels.Clear();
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
            DrawDropTarget(e.Graphics);
            return;
        }

        e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
        var dpi = new SizeF(e.Graphics.DpiX, e.Graphics.DpiY);
        if (dpi != labelDpi)
        {
            labelDpi = dpi;
            leafLabels.Clear();
        }
        foreach (var cell in cells)
        {
            if (e.ClipRectangle.IntersectsWith(cell.Bounds))
                DrawTile(e.Graphics, cell);
        }

        // Paint the glow over the whole folder, including nested content, then paint crisp labels.
        foreach (var cell in cells)
        {
            if (!e.ClipRectangle.IntersectsWith(cell.Bounds))
                continue;
            if (cell.Node.IsDirectory && (cell.Node == hovered || cell.Node.IsUpdating))
                DrawFolderGlow(e.Graphics, cell.Bounds, cell.Node == hovered ? HoverGlow : UpdateGlow);
            else if (cell.Node == hovered)
            {
                using var pane = PaneShape(cell.Bounds, 1);
                using var wash = new SolidBrush(Color.FromArgb(26, Color.White));
                e.Graphics.FillPath(wash, pane);
            }
        }

        foreach (var cell in cells)
        {
            if (e.ClipRectangle.IntersectsWith(cell.Bounds))
                DrawLabel(e.Graphics, cell, preserveClip: !e.ClipRectangle.Contains(cell.Bounds));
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
            using var pen = new Pen(Color.FromArgb(cell.Node.IsDirectory ? 140 : 230, Color.White), 1.5f);
            e.Graphics.DrawPath(pen, outline);
        }
        DrawDropTarget(e.Graphics);
    }

    // The Mac's drop highlight: an accent border with a faint accent wash.
    private void DrawDropTarget(Graphics graphics)
    {
        if (!dropTarget)
            return;
        graphics.SmoothingMode = SmoothingMode.AntiAlias;
        using var shape = PaneShape(Rectangle.Inflate(ClientRectangle, -2, -2), 1.5f);
        using var wash = new SolidBrush(Color.FromArgb(20, Theme.Accent));
        graphics.FillPath(wash, shape);
        using var border = new Pen(Color.FromArgb(180, Theme.Accent), 3);
        graphics.DrawPath(border, shape);
    }

    // The Mac's pane drawing (drawTreemapPanes in Sources/MacSniffer/TreemapView.swift): a satin sweep for readable
    // leaves, a lit-from-above glass tint for open folders and unreadable leaves, hatching on unreadable ones, then a
    // hairline rim and a bright top edge.
    private void DrawTile(Graphics graphics, MapCell cell)
    {
        var node = cell.Node;
        bool dimmed = IsDimmed(cell);
        double opacity = dimmed ? DimOpacity : 1;
        bool unavailable = !cell.Expanded && (node.Unreadable || node.Skipped);
        var bounds = cell.Bounds;
        bool solid = !cell.Expanded && !unavailable;
        var satin = node.IsDirectory ? (dimmed ? DimSand : Sand) : (dimmed ? DimSlate : Slate);
        var top = ScaleAlpha(cell.Expanded ? FrameTop : UnavailableTop, opacity);
        var bottom = ScaleAlpha(cell.Expanded ? FrameBottom : UnavailableBottom, opacity);

        if (Math.Min(bounds.Width, bounds.Height) < 7)
        {
            // Too small for gradients: a solid pane with the Mac's hairline gap.
            using var smallFill = new SolidBrush(solid ? satin.Colors[1] : top);
            graphics.FillRectangle(smallFill, RectangleF.Inflate(bounds, -0.25f, -0.25f));
            return;
        }

        using var pane = PaneShape(bounds, 1);
        if (solid)
        {
            // Satin sweep from the lit top-left corner to the shaded bottom-right, like folded paper.
            using var fill = new LinearGradientBrush(bounds, Color.Black, Color.Black, 45, true)
            {
                InterpolationColors = satin
            };
            graphics.FillPath(fill, pane);
            if (!dimmed && bounds.Width >= 14 && bounds.Height >= 14)
            {
                // Stay inside the rounded corners without another antialiased path fill.
                graphics.FillRectangle(Theme.Grain(node.IsDirectory), Rectangle.Inflate(bounds, -3, -3));
            }
        }
        else
        {
            // Lit from above: slightly denser at the top, thinning towards the bottom.
            using var fill = new LinearGradientBrush(bounds, top, bottom, LinearGradientMode.Vertical);
            graphics.FillPath(fill, pane);
        }

        if (unavailable)
        {
            // Diagonal hatching, rising to the right every 7 pixels, clipped to the pane.
            var state = graphics.Save();
            graphics.SetClip(pane, CombineMode.Intersect);
            using var hatch = new Pen(ScaleAlpha(Theme.Current.Hatch, opacity), 1);
            for (int x = bounds.Left - bounds.Height; x < bounds.Right; x += 7)
                graphics.DrawLine(hatch, x, bounds.Bottom, x + bounds.Height, bounds.Top);
            graphics.Restore(state);
        }

        // A dark hairline rim around every pane, then a bright top edge fading out down the sides, like light
        // catching the rim of a pane of glass.
        using var rim = new Pen(Color.FromArgb((int)(Theme.Current.RimAlpha * opacity), Color.Black), 1);
        graphics.DrawPath(rim, pane);
        using var inner = PaneShape(bounds, 1.75f, maxRadius: 5.5f);
        float fade = Math.Min(bounds.Height, 46f) / bounds.Height;
        int edge = (int)(Theme.Current.HighlightAlpha * opacity);
        using var light = new LinearGradientBrush(bounds, Color.White, Color.White, LinearGradientMode.Vertical)
        {
            InterpolationColors = new ColorBlend
            {
                Colors = fade < 0.999f
                    ? [Color.FromArgb(edge, Color.White), Color.FromArgb(0, Color.White),
                        Color.FromArgb(0, Color.White)]
                    : [Color.FromArgb(edge, Color.White), Color.FromArgb(0, Color.White)],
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
        var node = cell.Node;
        bool glass = cell.Expanded || node.Unreadable || node.Skipped;
        if (IsDimmed(cell))
        {
            // As on the Mac, a filtered-out label keeps its ink at 30 % over its faded pane.
            var ink = glass ? PaleInk : node.IsDirectory ? SandInk : SlateInk;
            var backdrop = Theme.Current.BackdropMiddle;
            var under = glass ? backdrop
                : Theme.Blend(node.IsDirectory ? Sand.Colors[1] : Slate.Colors[1], backdrop, DimOpacity * 0.92);
            return (Theme.Blend(ink, under, 0.3), Theme.Blend(ink, under, 0.21));
        }
        if (glass)
            return (PaleInk, Theme.Muted);
        // The size line is the ink at 70 % over the middle of the satin sweep.
        return node.IsDirectory
            ? (SandInk, Theme.Blend(SandInk, Sand.Colors[1], 0.7))
            : (SlateInk, Theme.Blend(SlateInk, Slate.Colors[1], 0.7));
    }

    private static ColorBlend SatinGradient(int light, int middle, int shade) => new()
    {
        Colors = [Theme.Alpha(240, light), Theme.Alpha(235, middle), Theme.Alpha(235, shade)],
        Positions = [0, 0.45f, 1]
    };

    private static ColorBlend DimGradient(ColorBlend gradient) => new()
    {
        Colors = gradient.Colors.Select(color => ScaleAlpha(color, DimOpacity)).ToArray(),
        Positions = gradient.Positions
    };

    private static Color ScaleAlpha(Color color, double opacity) => Color.FromArgb((int)(color.A * opacity), color);

    private static GraphicsPath PaneShape(Rectangle bounds, float inset, float maxRadius = 6)
    {
        var rect = RectangleF.Inflate(bounds, -inset, -inset);
        var shape = new GraphicsPath();
        float radius = Math.Min(maxRadius, Math.Min(rect.Width, rect.Height) / 3.5f);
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

    private void DrawLabel(Graphics graphics, MapCell cell, bool preserveClip)
    {
        var bounds = cell.Bounds;
        if (bounds.Width < 20 || cell.HeaderHeight < 17)
            return;
        var (ink, sizeInk) = LabelColors(cell);
        if (cell.Expanded)
        {
            // The header reads "name — size", as on the Mac. When that cannot fit, show the name alone rather
            // than clipping the size.
            int padding = bounds.Width >= 44 ? 7 : 4;
            var header = new Rectangle(bounds.X + padding, bounds.Y + 2, bounds.Width - 2 * padding,
                Math.Min(23, cell.HeaderHeight - 4));
            string title = $"{cell.Node.Name} — {TileDetail(cell.Node)}";
            if (FindFont(graphics, title, titleFonts, header.Width, header.Height) is { } titleFont)
                TextRenderer.DrawText(graphics, title, titleFont, header, ink, LabelFlags);
            else if (FitFont(graphics, cell.Node.Name, titleFonts, header.Width, header.Height) is { } nameFont)
                TextRenderer.DrawText(graphics, cell.Node.Name, nameFont, header, ink, LabelFlags);
            return;
        }

        if (!leafLabels.TryGetValue(cell.Node, out var label))
        {
            label = LayoutLeafLabel(graphics, cell);
            leafLabels.Add(cell.Node, label);
        }
        if (label is not { } text)
            return;
        var flags = preserveClip ? LeafLabelFlags | TextFormatFlags.PreserveGraphicsClipping : LeafLabelFlags;
        TextRenderer.DrawText(graphics, cell.Node.Name, text.NameFont, text.NameBounds, ink, flags);
        if (text.DetailFont is { } detailFont)
            TextRenderer.DrawText(graphics, text.Detail, detailFont, text.DetailBounds, sizeInk, flags);
    }

    private LeafLabel? LayoutLeafLabel(Graphics graphics, MapCell cell)
    {
        var area = Rectangle.Inflate(cell.Bounds, -4, -3);
        int linePadding = Math.Max(2, (int)Math.Ceiling(graphics.DpiY / 48));
        if (FitLeafLine(graphics, cell.Node.Name, leafFonts, area.Size, linePadding, ellipsize: true) is not { } nameLine)
            return null;
        int gap = linePadding;
        string size = TileDetail(cell.Node);
        var sizeLine = FitLeafLine(graphics, size, detailFonts,
            new Size(area.Width, area.Height - nameLine.Height - gap), linePadding);
        int totalHeight = nameLine.Height + (sizeLine is { } line ? line.Height + gap : 0);
        int top = area.Y + (area.Height - totalHeight) / 2;
        var nameBounds = new Rectangle(area.X, top, area.Width, nameLine.Height);
        var detailBounds = new Rectangle(area.X, top + nameLine.Height + gap, area.Width, sizeLine?.Height ?? 0);
        return new LeafLabel(nameLine.Font, nameBounds, size, sizeLine?.Font, detailBounds);
    }

    private static string TileDetail(ScanNode node) => node.Unreadable ? T("Unreadable") :
        node.Skipped ? T("Skipped") : ScanNode.FormatSize(node.Bytes);

    private static (Font Font, int Height)? FitLeafLine(Graphics graphics, string text, Font[] fonts,
        Size available, int padding, bool ellipsize = false)
    {
        if (available.Height <= 0)
            return null;

        foreach (var font in fonts)
        {
            if (Fits(text, font) is { } height)
                return (font, height);
        }
        return ellipsize && Fits("M…", fonts[^1]) is { } minimum ? (fonts[^1], minimum) : null;

        int? Fits(string value, Font font)
        {
            var measured = TextRenderer.MeasureText(graphics, value, font, Size.Empty,
                LeafLabelFlags & ~TextFormatFlags.EndEllipsis);
            // GDI's measured line can be tight around descenders. Give each line its own padded box.
            int height = Math.Max(measured.Height, (int)Math.Ceiling(font.GetHeight(graphics))) + padding;
            return measured.Width <= available.Width && height <= available.Height ? height : null;
        }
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
        $"\n\n{T("Created")}: {FormatAge(node.Times.Created, now)}" +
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
            foreach (var font in leafFonts)
                font.Dispose();
            foreach (var font in detailFonts)
                font.Dispose();
        }
        base.Dispose(disposing);
    }
}
