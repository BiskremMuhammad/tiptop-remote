using System.Collections.Concurrent;
using System.Runtime.InteropServices.WindowsRuntime;
using System.Text.Json;
using Microsoft.UI.Xaml.Media.Imaging;
using Tiptop.Engine;
using Windows.Foundation;
using Windows.UI;

namespace Tiptop;

/// One of the 75 device styles: 5 shapes for each kind, 5 finishes for each shape. The same as `DeviceLook.swift`.
sealed record DeviceLook(string Kind, string Shape, string Finish)
{
    public static readonly string[] Kinds = ["desktop", "laptop", "tower"];
    public static readonly (string Id, string Name, Color Swatch)[] Finishes =
    [
        ("bronze", "Bronze", Theme.Hex(0x96694A)), ("graphite", "Graphite", Theme.Hex(0x55514F)), ("sand", "Sand", Theme.Hex(0xC9B8A3)),
        ("ceramic", "Ceramic", Theme.Hex(0xEEEAE4)), ("olive", "Olive", Theme.Hex(0x55523F)),
    ];
    public static readonly DeviceLook Fallback = new("desktop", "studio", "bronze");

    public string Hint => $"{Kind}-{Shape}";
    public string Id => $"{Hint}-{Finish}";

    public static (string Id, string Name)[] Shapes(string kind) => kind switch
    {
        "desktop" => [("studio", "Studio"), ("frame", "All-in-one"), ("wide", "Wide"), ("round", "Round"), ("duo", "Mini")],
        "laptop" => [("classic", "Classic"), ("slim", "Slim"), ("pro", "Pro"), ("power", "Power"), ("fold", "Tablet")],
        "tower" => [("classic", "Classic"), ("cube", "Cube"), ("glass", "Glass"), ("slim", "Slim"), ("mini", "Mini")],
        _ => [],
    };

    /// From a device's own hint such as "laptop-pro", or a saved "laptop-pro-sand". Anything unknown is refused.
    public static DeviceLook? Read(string? text)
    {
        var parts = (text ?? "").Split('-');
        if (parts.Length < 2 || !Shapes(parts[0]).Any(shape => shape.Id == parts[1])) return null;
        var usual = parts[0] switch { "desktop" => "bronze", "laptop" => "sand", _ => "graphite" };
        return new(parts[0], parts[1], parts.Length > 2 && Finishes.Any(finish => finish.Id == parts[2]) ? parts[2] : usual);
    }

    /// What this PC tells others about itself, so that they draw the right kind.
    public static string ThisPc => Native.PowerDeterminePlatformRoleEx(2) switch { 2 => "laptop-classic", 8 => "laptop-fold", _ => "tower-classic" };
}

/// Loads the rendered pictures, the same files as in the Mac app.
static class DeviceArt
{
    public const int Frames = 16;
    static readonly string folder = Path.Combine(AppContext.BaseDirectory, "Devices");
    static readonly ConcurrentDictionary<string, Task<WriteableBitmap?>> stills = new();
    static readonly Dictionary<string, Shape> shapes = ReadShapes();

    /// `Screen`: in the last frame, as fractions of the picture. `Places`: all screens in each frame, or empty when the pictures
    /// have something on them already.
    sealed record Shape(Rect Screen, ScreenPlace[][] Places);

    /// The pictures have black screens, for what the computers really show.
    public static bool HasScreens => shapes.Values.Any(shape => shape.Places.Length > 0);

    /// Without a wallpaper its screen is dark.
    public static Task<WriteableBitmap?> Still(DeviceLook look, RealWallpaper? wallpaper = null) => Cached($"{look.Id}-00", look, wallpaper);
    public static Task<WriteableBitmap?> Thumbnail(DeviceLook look, RealWallpaper? wallpaper = null) => Cached($"s-{look.Id}", look, wallpaper);
    static Task<WriteableBitmap?> Cached(string name, DeviceLook look, RealWallpaper? wallpaper) =>
        (wallpaper?.Pictures ?? stills).GetOrAdd(name, _ => Load(name, look, 0, wallpaper));

    /// The device turning to face you. Large, so nobody keeps it longer than needed.
    public static async Task<WriteableBitmap[]> Turn(DeviceLook look, RealWallpaper? wallpaper)
    {
        var loaded = await Task.WhenAll(Enumerable.Range(0, Frames).Select(i => Load($"{look.Id}-{i:00}", look, i, wallpaper)));
        return [.. loaded.OfType<WriteableBitmap>()];
    }

    /// The engine reads WebP, because not every Windows does. Call it on the window's thread, which alone may make bitmaps.
    static async Task<WriteableBitmap?> Load(string name, DeviceLook look, int frame, RealWallpaper? wallpaper)
    {
        var path = Path.Combine(folder, name + ".webp");
        ScreenPlace[] places = shapes.GetValueOrDefault(look.Hint)?.Places is { Length: Frames } all ? all[frame] : [];
        if (await Task.Run(() => EngineTools.ReadWebp(path, places, wallpaper?.Picture)) is not { } picture) return null;
        var bitmap = new WriteableBitmap((int)picture.Width, (int)picture.Height);
        picture.Pixels.CopyTo(bitmap.PixelBuffer);
        bitmap.Invalidate();
        return bitmap;
    }

    /// Where the screen is in the last frame, as fractions of the picture. Computers without a screen use their middle.
    public static Rect Screen(DeviceLook look) => shapes.TryGetValue(look.Hint, out var shape) ? shape.Screen : new Rect(0.35, 0.35, 0.3, 0.3);

    static Dictionary<string, Shape> ReadShapes()
    {
        try
        {
            using var file = JsonDocument.Parse(File.ReadAllBytes(Path.Combine(folder, "screens.json")));
            return file.RootElement.EnumerateObject().ToDictionary(item => item.Name, item => item.Value.ValueKind == JsonValueKind.Array ? WithScreens(item.Value) : WithoutScreens(item.Value));
        }
        catch (Exception error) when (error is IOException or JsonException) { return []; }
    }

    /// Something is on the screen in the pictures themselves.
    static Shape WithoutScreens(JsonElement shape)
    {
        double Side(string name) => shape.GetProperty(name).GetDouble();
        return new(new Rect(Side("x"), Side("y"), Side("w"), Side("h")), []);
    }

    /// A list of screens, the main one first, each with a row of points for every frame: `studies/looks/v2/pack.py`.
    static Shape WithScreens(JsonElement screens)
    {
        ScreenPlace Place(JsonElement screen, int frame) => new(screen.GetProperty("ratio").GetSingle(), screen.GetProperty("corner").GetSingle(),
            [.. screen.GetProperty("points")[frame].EnumerateArray().Select(number => number.GetSingle())]);
        ScreenPlace[][] places = [.. Enumerable.Range(0, Frames).Select(frame => screens.EnumerateArray().Select(screen => Place(screen, frame)).ToArray())];
        var points = places[^1][0].Points;
        var (across, down) = (points.Where((_, i) => i % 2 == 0).ToArray(), points.Where((_, i) => i % 2 == 1).ToArray());
        return new(new Rect(across.Min(), down.Min(), across.Max() - across.Min(), down.Max() - down.Min()), places);
    }
}
