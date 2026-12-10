using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using Microsoft.Win32;

namespace WinSniffer;

/// <summary>
/// One appearance of the frosted-glass look shared with MacSniffer (<c>TreemapPalette.dark</c> and
/// <c>TreemapPalette.light</c> in <c>Sources/MacSniffer/TreemapView.swift</c>). The sand and slate panes are the same
/// in both; the backdrop, glass tints, rims, chrome, and text change.
/// </summary>
internal sealed record Palette(
    bool IsDark,
    Color BackdropTop, Color BackdropBottom,
    Color Chrome, Color Field, Color Control, Color ControlBorder, Color ControlHover, Color Menu,
    Color Text, Color Muted, Color Disabled,
    Color FrameTop, Color FrameBottom, Color UnavailableTop, Color UnavailableBottom, Color Hatch,
    int RimAlpha, int HighlightAlpha, int FolderGrain, int FileGrain)
{
    /// <summary>The middle of the backdrop diagonal, for colours composed over it.</summary>
    public Color BackdropMiddle => Theme.Blend(BackdropTop, BackdropBottom, 0.5);
}

/// <summary>
/// The current appearance. WinForms cannot composite against a live DWM blur, so the map paints the same stand-in
/// backdrop the Mac snapshot renderer uses and lays translucent panes and grain over it.
/// </summary>
internal static class Theme
{
    public static readonly Palette Dark = new(
        IsDark: true,
        BackdropTop: Rgb(0x292E3D), BackdropBottom: Rgb(0x171A21),
        // A frosted dark grey between the two backdrop colours.
        Chrome: Rgb(0x23272F), Field: Rgb(0x1B1E26), Control: Rgb(0x2F343E), ControlBorder: Rgb(0x434957),
        ControlHover: Rgb(0x3A404C), Menu: Rgb(0x2B2F38),
        // White at 94 % and 66 % over the chrome, as the Mac label and sublabel.
        Text: Rgb(0xF2F2F3), Muted: Rgb(0xB4B5B8), Disabled: Rgb(0x7A7D84),
        // The Mac's dark glass: a warm frame tint at 7.5 % and an unreadable tint at 9 %, each thinning to 80 % and
        // 72 % at the bottom, white hatching at 13 %, a black rim at 38 %, and a white top edge at 30 %.
        FrameTop: Alpha(19, 0xFFDBAD), FrameBottom: Alpha(15, 0xFFDBAD),
        UnavailableTop: Alpha(23, 0xFFFFFF), UnavailableBottom: Alpha(17, 0xFFFFFF), Hatch: Alpha(33, 0xFFFFFF),
        RimAlpha: 97, HighlightAlpha: 77,
        // Speck strength matching the Mac's 10 % overlay grain over the middle of the sand and slate sweeps.
        FolderGrain: 14, FileGrain: 24);

    public static readonly Palette Light = new(
        IsDark: false,
        BackdropTop: Rgb(0xE6EBF2), BackdropBottom: Rgb(0xCCD4E0),
        // A frosted light grey just above the backdrop, with white fields like the Mac's light controls.
        Chrome: Rgb(0xECEFF3), Field: Rgb(0xFBFBFC), Control: Rgb(0xF8F9FA), ControlBorder: Rgb(0xC4C9D2),
        ControlHover: Rgb(0xE1E5EB), Menu: Rgb(0xF6F7F9),
        // Black at 86 % over the chrome; the muted line keeps 4.5:1 on the unreadable tint.
        Text: Rgb(0x232427), Muted: Rgb(0x4D4F54), Disabled: Rgb(0xA4A7AD),
        // The Mac's light glass: a white frame at 34 %, an unreadable tint of black at 10 % with black hatching at
        // 14 %, a black rim at 20 %, and a white top edge at 85 %.
        FrameTop: Alpha(87, 0xFFFFFF), FrameBottom: Alpha(70, 0xFFFFFF),
        UnavailableTop: Alpha(26, 0x000000), UnavailableBottom: Alpha(19, 0x000000), Hatch: Alpha(36, 0x000000),
        RimAlpha: 51, HighlightAlpha: 217,
        // The Mac's light grain is a 7 % overlay.
        FolderGrain: 10, FileGrain: 17);

    private static readonly string SettingsPath = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "WinSniffer", "appearance.txt");

    /// <summary>"system", "light", or "dark".</summary>
    public static string Appearance { get; private set; } = "system";

    public static Palette Current { get; private set; } = Dark;

    /// <summary>Raised on the UI thread after <see cref="Current"/> changes.</summary>
    public static event Action? Changed;

    public static Color BackdropTop => Current.BackdropTop;
    public static Color BackdropBottom => Current.BackdropBottom;
    public static Color Chrome => Current.Chrome;
    public static Color Field => Current.Field;
    public static Color Control => Current.Control;
    public static Color ControlBorder => Current.ControlBorder;
    public static Color ControlHover => Current.ControlHover;
    public static Color Menu => Current.Menu;
    public static Color Text => Current.Text;
    public static Color Muted => Current.Muted;
    public static Color Disabled => Current.Disabled;

    /// <summary>Selection colour: the Windows accent colour, like the Mac uses the system accent.</summary>
    public static Color Accent { get; private set; } = ReadAccent();

    /// <summary>Link text (breadcrumbs): the accent moved towards the text colour so it stays legible.</summary>
    public static Color Link => Current.IsDark ? Blend(Accent, Color.White, 0.7) : Blend(Accent, Color.Black, 0.75);

    /// <summary>
    /// Reusable low-contrast textures for the satin panes. The Mac overlays its grain on everything, but an overlay
    /// all but vanishes over the dark backdrop and the glass, so only the satin shows it; these specks reproduce
    /// its strength there.
    /// </summary>
    public static TextureBrush Grain(bool folder) => (Current.IsDark, folder) switch
    {
        (true, true) => DarkFolderGrain,
        (true, false) => DarkFileGrain,
        (false, true) => LightFolderGrain,
        _ => LightFileGrain
    };

    private static readonly TextureBrush DarkFolderGrain = CreateGrain(Dark.FolderGrain);
    private static readonly TextureBrush DarkFileGrain = CreateGrain(Dark.FileGrain);
    private static readonly TextureBrush LightFolderGrain = CreateGrain(Light.FolderGrain);
    private static readonly TextureBrush LightFileGrain = CreateGrain(Light.FileGrain);

    public static Color Rgb(int value) => Color.FromArgb(255, Color.FromArgb(value));

    public static Color Alpha(int alpha, int rgb) => Color.FromArgb(Math.Clamp(alpha, 0, 255), Rgb(rgb));

    /// <summary>Blends <paramref name="foreground"/> over <paramref name="background"/> at the given opacity.</summary>
    public static Color Blend(Color foreground, Color background, double opacity) => Color.FromArgb(
        (int)Math.Round(foreground.R * opacity + background.R * (1 - opacity)),
        (int)Math.Round(foreground.G * opacity + background.G * (1 - opacity)),
        (int)Math.Round(foreground.B * opacity + background.B * (1 - opacity)));

    public static ToolStripRenderer MenuRenderer { get; } = new FrostedMenuRenderer();

    /// <summary>Reads the saved choice and starts following the Windows app mode.</summary>
    public static void Load()
    {
        try { SetAppearance(File.ReadAllText(SettingsPath).Trim()); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { SetAppearance("system"); }
        SystemEvents.UserPreferenceChanged += (_, e) =>
        {
            if (e.Category is UserPreferenceCategory.General or UserPreferenceCategory.Color or
                UserPreferenceCategory.VisualStyle)
            {
                var accent = ReadAccent();
                bool accentChanged = accent != Accent;
                Accent = accent;
                if (!Update() && accentChanged)
                    Changed?.Invoke();
            }
        };
    }

    public static void SetAppearance(string appearance, bool save = false)
    {
        Appearance = appearance is "light" or "dark" ? appearance : "system";
        Update();
        if (!save)
            return;
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(SettingsPath)!);
            File.WriteAllText(SettingsPath, Appearance);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }

    /// <summary>The palette for a choice; "system" follows the Windows app mode (light or dark apps).</summary>
    public static Palette Resolve(string appearance, bool systemUsesLight) => appearance switch
    {
        "light" => Light,
        "dark" => Dark,
        _ => systemUsesLight ? Light : Dark
    };

    // Applies the resolved palette; true when it changed.
    private static bool Update()
    {
        var palette = Resolve(Appearance, SystemUsesLightApps());
        if (palette == Current)
            return false;
        Current = palette;
        Changed?.Invoke();
        return true;
    }

    private static bool SystemUsesLightApps()
    {
        try
        {
            return Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize",
                "AppsUseLightTheme", 1) is not 0;
        }
        catch (Exception)
        {
            return true; // the Windows default
        }
    }

    /// <summary>Styles a context menu like the system menus on the Mac.</summary>
    public static void Apply(ContextMenuStrip menu)
    {
        menu.Renderer = MenuRenderer;
        menu.BackColor = Menu;
        menu.ForeColor = Text;
    }

    /// <summary>
    /// Title bar in the chrome colour, dark or light. Each attribute is ignored on Windows versions that lack it.
    /// </summary>
    public static void ApplyFrame(IntPtr handle)
    {
        int dark = Current.IsDark ? 1 : 0;
        _ = DwmSetWindowAttribute(handle, 20, ref dark, sizeof(int));     // DWMWA_USE_IMMERSIVE_DARK_MODE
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

    private static TextureBrush CreateGrain(int alpha)
    {
        // Keep the specks faint against the satin.
        using var bitmap = new Bitmap(64, 64, PixelFormat.Format32bppArgb);
        var random = new Random(17);
        for (int y = 0; y < bitmap.Height; y++)
        {
            for (int x = 0; x < bitmap.Width; x++)
            {
                int value = random.Next(256) - 128;
                bitmap.SetPixel(x, y, Color.FromArgb(Math.Abs(value) * alpha / 128, value >= 0 ? Color.White : Color.Black));
            }
        }
        return new TextureBrush(bitmap, WrapMode.Tile);
    }

    [DllImport("dwmapi.dll", ExactSpelling = true)]
    private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attribute, ref int value, int size);

    private sealed class FrostedMenuRenderer() : ToolStripProfessionalRenderer(new FrostedMenuColors())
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
            // The stock check glyph is always black; draw one in the text colour.
            TextRenderer.DrawText(e.Graphics, "✓", e.Item.Font, e.ImageRectangle, Text,
                TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPadding);
        }
    }

    // Read on every paint, so an open menu follows an appearance change.
    private sealed class FrostedMenuColors : ProfessionalColorTable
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
