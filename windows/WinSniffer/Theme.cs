using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using Microsoft.Win32;

namespace WinSniffer;

/// <summary>
/// The dark frosted-glass look shared with MacSniffer (<c>TreemapPalette.dark</c> in
/// <c>Sources/MacSniffer/TreemapView.swift</c>). WinForms cannot composite against a live DWM blur, so the
/// map paints the same stand-in backdrop the Mac snapshot renderer uses and lays translucent panes and grain over it.
/// </summary>
internal static class Theme
{
    // Backdrop behind the panes: the Mac's blurred-desktop stand-in, a diagonal from the top to the bottom colour.
    public static readonly Color BackdropTop = Rgb(0x292E3D);
    public static readonly Color BackdropBottom = Rgb(0x171A21);

    // Window chrome, a frosted dark grey between the two backdrop colours.
    public static readonly Color Chrome = Rgb(0x23272F);
    public static readonly Color Field = Rgb(0x1B1E26);
    public static readonly Color Control = Rgb(0x2F343E);
    public static readonly Color ControlBorder = Rgb(0x434957);
    public static readonly Color ControlHover = Rgb(0x3A404C);
    public static readonly Color Menu = Rgb(0x2B2F38);

    // Text: white at 94 % and 66 % over the chrome, as the Mac label and sublabel.
    public static readonly Color Text = Rgb(0xF2F2F3);
    public static readonly Color Muted = Rgb(0xB4B5B8);
    public static readonly Color Disabled = Rgb(0x7A7D84);

    /// <summary>Selection colour: the Windows accent colour, like the Mac uses the system accent.</summary>
    public static readonly Color Accent = ReadAccent();

    /// <summary>Link text (breadcrumbs): the accent lifted towards white so it stays legible on the dark chrome.</summary>
    public static readonly Color Link = Blend(Accent, Color.White, 0.7);

    /// <summary>Fine monochrome noise that gives the panes their frosted texture (the Mac grain at 10 % overlay).</summary>
    public static readonly TextureBrush Grain = CreateGrain();

    public static Color Rgb(int value) => Color.FromArgb(255, Color.FromArgb(value));

    public static Color Alpha(int alpha, int rgb) => Color.FromArgb(Math.Clamp(alpha, 0, 255), Rgb(rgb));

    /// <summary>Blends <paramref name="foreground"/> over <paramref name="background"/> at the given opacity.</summary>
    public static Color Blend(Color foreground, Color background, double opacity) => Color.FromArgb(
        (int)Math.Round(foreground.R * opacity + background.R * (1 - opacity)),
        (int)Math.Round(foreground.G * opacity + background.G * (1 - opacity)),
        (int)Math.Round(foreground.B * opacity + background.B * (1 - opacity)));

    public static ToolStripRenderer MenuRenderer { get; } = new DarkMenuRenderer();

    /// <summary>Styles a context menu like the dark system menus on the Mac.</summary>
    public static void Apply(ContextMenuStrip menu)
    {
        menu.Renderer = MenuRenderer;
        menu.BackColor = Menu;
        menu.ForeColor = Text;
    }

    /// <summary>
    /// Dark title bar in the chrome colour. Each attribute is ignored on Windows versions that lack it.
    /// </summary>
    public static void ApplyFrame(IntPtr handle)
    {
        int on = 1;
        _ = DwmSetWindowAttribute(handle, 20, ref on, sizeof(int));       // DWMWA_USE_IMMERSIVE_DARK_MODE
        int caption = ColorTranslator.ToWin32(Chrome);
        _ = DwmSetWindowAttribute(handle, 35, ref caption, sizeof(int));  // DWMWA_CAPTION_COLOR (Windows 11)
        int text = ColorTranslator.ToWin32(Text);
        _ = DwmSetWindowAttribute(handle, 36, ref text, sizeof(int));     // DWMWA_TEXT_COLOR (Windows 11)
    }

    private static Color ReadAccent()
    {
        try
        {
            // AccentColor is stored as 0xAABBGGRR.
            if (Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\DWM", "AccentColor", null) is int abgr)
                return Color.FromArgb(abgr & 0xFF, (abgr >> 8) & 0xFF, (abgr >> 16) & 0xFF);
        }
        catch (Exception)
        {
            // Fall back to the default below when the registry cannot be read.
        }
        return Rgb(0x0A84FF); // the Mac's dark-mode blue
    }

    private static TextureBrush CreateGrain()
    {
        // Zero-mean noise: lighter and darker specks up to about 10 % opacity, as an overlay blend at 10 % gives.
        using var bitmap = new Bitmap(64, 64, PixelFormat.Format32bppArgb);
        var random = new Random(17);
        for (int y = 0; y < bitmap.Height; y++)
        {
            for (int x = 0; x < bitmap.Width; x++)
            {
                int value = random.Next(256) - 128;
                bitmap.SetPixel(x, y, Color.FromArgb(Math.Abs(value) * 26 / 128, value >= 0 ? Color.White : Color.Black));
            }
        }
        return new TextureBrush(bitmap, WrapMode.Tile);
    }

    [DllImport("dwmapi.dll", ExactSpelling = true)]
    private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attribute, ref int value, int size);

    private sealed class DarkMenuRenderer() : ToolStripProfessionalRenderer(new DarkMenuColors())
    {
        protected override void OnRenderItemText(ToolStripItemTextRenderEventArgs e)
        {
            e.TextColor = e.Item.Enabled ? Text : Disabled;
            base.OnRenderItemText(e);
        }

        protected override void OnRenderArrow(ToolStripArrowRenderEventArgs e)
        {
            e.ArrowColor = e.Item?.Enabled != false ? Text : Disabled;
            base.OnRenderArrow(e);
        }

        protected override void OnRenderItemCheck(ToolStripItemImageRenderEventArgs e)
        {
            // The stock check glyph is black; draw a light one on the dark menu.
            TextRenderer.DrawText(e.Graphics, "✓", e.Item.Font, e.ImageRectangle, Text,
                TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPadding);
        }
    }

    private sealed class DarkMenuColors : ProfessionalColorTable
    {
        public override Color ToolStripDropDownBackground => Menu;
        public override Color ImageMarginGradientBegin => Menu;
        public override Color ImageMarginGradientMiddle => Menu;
        public override Color ImageMarginGradientEnd => Menu;
        public override Color MenuBorder => ControlBorder;
        public override Color MenuItemBorder => ControlHover;
        public override Color MenuItemSelected => ControlHover;
        public override Color MenuItemSelectedGradientBegin => ControlHover;
        public override Color MenuItemSelectedGradientEnd => ControlHover;
        public override Color MenuItemPressedGradientBegin => Control;
        public override Color MenuItemPressedGradientEnd => Control;
        public override Color CheckBackground => Menu;
        public override Color CheckSelectedBackground => ControlHover;
        public override Color CheckPressedBackground => ControlHover;
        public override Color SeparatorDark => ControlBorder;
        public override Color SeparatorLight => Menu;
    }
}
