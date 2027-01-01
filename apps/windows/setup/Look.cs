using System;
using System.IO;
using System.Reflection;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Microsoft.Win32;

namespace Tiptop.Setup;

/// The values of design/DESIGN.md, as in `Theme.cs`. With high contrast Windows' own colours.
sealed class Look
{
    public readonly bool IsDark = Number(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "AppsUseLightTheme", 1) == 0;
    public readonly bool IsContrast = SystemParameters.HighContrast;
    /// How much bigger the person has made all text in Windows. 1 is normal.
    public readonly double TextScale = Math.Min(2.25, Math.Max(1, Number(@"Software\Microsoft\Accessibility", "TextScaleFactor", 100) / 100.0));
    public static bool IsStill => !SystemParameters.ClientAreaAnimation;

    public readonly Brush Base, Glow, Text, Soft, Accent, Button, ButtonText, Fill;
    /// Null: none.
    public readonly Brush? Shadow;

    public Look()
    {
        if (IsContrast)
        {
            (Base, Glow, Text, Soft, Accent) = (SystemColors.WindowBrush, Brushes.Transparent, SystemColors.WindowTextBrush, SystemColors.WindowTextBrush, SystemColors.HotTrackBrush);
            (Button, ButtonText, Fill) = (SystemColors.HighlightBrush, SystemColors.HighlightTextBrush, SystemColors.ControlBrush);
            return;
        }
        Brush Of(uint light, uint dark) => new SolidColorBrush(Hex(IsDark ? dark : light));
        (Base, Text, Soft, Accent) = (Of(0xFFEFEAE4, 0xFF171210), Of(0xFF241D19, 0xFFF5EEE7), Of(0xFF695E56, 0xFFAB9D92), Of(0xFF9F5437, 0xFFDD9A76));
        (Button, ButtonText, Fill, Shadow) = (Of(0xFF2A211C, 0xFFF3E9DF), Of(0xFFFBF7F2, 0xFF231A15), Of(0x12463022, 0x24FFEBDC), Of(0x334A3020, 0x6B000000));
        var glow = Hex(IsDark ? 0xFF241C18 : 0xFFF8F5F1);
        Glow = new RadialGradientBrush(glow, Color.FromArgb(0, glow.R, glow.G, glow.B));
    }

    static Color Hex(uint argb) => Color.FromArgb((byte)(argb >> 24), (byte)(argb >> 16), (byte)(argb >> 8), (byte)argb);
    static int Number(string key, string name, int otherwise)
    {
        try { using var open = Registry.CurrentUser.OpenSubKey(key); return open?.GetValue(name) as int? ?? otherwise; }
        catch (Exception error) when (error is System.Security.SecurityException or UnauthorizedAccessException or IOException) { return otherwise; }
    }

    /// May run on any thread. In the size that this screen needs, where `scale` is 1 for 100 %. Otherwise Windows makes it smaller again for every
    /// single frame, and a PC without a quick graphics card misses most of the movement.
    public static BitmapSource Picture(string name, double scale)
    {
        using var file = Assembly.GetExecutingAssembly().GetManifestResourceStream(name)!;
        var picture = BitmapFrame.Create(file, BitmapCreateOptions.None, BitmapCacheOption.OnLoad);
        // The pictures are made for 200 %.
        BitmapSource ready = new FormatConvertedBitmap(picture, PixelFormats.Pbgra32, null, 0);
        if (scale < 2) ready = new TransformedBitmap(ready, new ScaleTransform(scale / 2, scale / 2));
        ready = new CachedBitmap(ready, BitmapCreateOptions.None, BitmapCacheOption.OnLoad);
        ready.Freeze();
        return ready;
    }
}
