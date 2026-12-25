using System.Collections.Concurrent;
using System.Runtime.InteropServices.WindowsRuntime;
using System.Text.Json;
using Microsoft.UI.Xaml.Media.Imaging;
using Tiptop.Engine;
using Windows.Foundation;
using Windows.UI;

namespace Tiptop;

/// How a device is drawn: a shape for its kind, and one of 5 finishes. The same as `DeviceLook.swift`.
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

    /// The ones there are pictures of. The first is what a kind starts with.
    public static (string Id, string Name)[] Shapes(string kind) => shapes.GetValueOrDefault(kind) ?? [];
    static readonly Dictionary<string, (string, string)[]> shapes = Kinds.ToDictionary(kind => kind, kind =>
    {
        // The designer's order, which the list doesn't have. Any other shape comes after these.
        var usual = (kind switch
        {
            "desktop" => "studio frame wide round duo curved two upright arena easel desk stack",
            "laptop" => "classic slim pro power fold office arena tent slate duo school tough",
            _ => "classic cube glass slim mini showcase office drum station server rack board",
        }).Split(' ');
        int Place(string id) => Array.IndexOf(usual, id) is >= 0 and var place ? place : usual.Length;
        return DeviceArt.Shapes(kind).OrderBy(Place).Select(id => (id, NameOf(kind, id))).ToArray();
    });

    /// The same names as in the Mac app.
    static string NameOf(string kind, string id) => (kind, id) switch
    {
        ("desktop", "frame") => "All-in-one",
        ("desktop", "duo") => "Mini",
        ("laptop", "duo") => "Two",
        ("tower", "drum") => "Round",
        (_, "arena") or ("tower", "showcase") => "Gaming",
        ("laptop", "fold") => "Tablet",
        _ => char.ToUpperInvariant(id[0]) + id[1..],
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

/// What a computer's screen shows on its picture: a wallpaper, and on top the bar of its system.
sealed record Lit(RealWallpaper Wallpaper, HostSystem Runs)
{
    /// `mac`, `windows`, `windows-dark` or `linux`: as the pictures of the bars are called.
    public string Bar => Runs.ToString().ToLowerInvariant() + (Runs == HostSystem.Windows && !Wallpaper.HasLightBar ? "-dark" : "");
}

/// Keeps only the last few that were asked for. For one thread.
sealed class Recent<TKey, T>(int most) where TKey : notnull
{
    /// The newest is at the end.
    readonly List<(TKey Key, T Value)> kept = [];

    public T Get(TKey key, Func<T> make)
    {
        var at = kept.FindIndex(one => one.Key.Equals(key));
        var value = at < 0 ? make() : kept[at].Value;
        if (at >= 0) kept.RemoveAt(at);
        kept.Add((key, value));
        if (kept.Count > most) kept.RemoveAt(0);
        return value;
    }
}

/// Loads the rendered pictures, the same files as in the Mac app.
static class DeviceArt
{
    public const int Frames = 16;
    static readonly string folder = Path.Combine(AppContext.BaseDirectory, "Devices");
    /// Almost 6 MB each. Whoever shows one keeps it, so these are only for coming back to it, as when trying shapes and colours.
    static readonly Recent<(string, Lit?), Task<WriteableBitmap?>> stills = new(4);
    static readonly ConcurrentDictionary<string, Task<WriteableBitmap?>> thumbnails = new();
    static readonly ConcurrentDictionary<string, Task<BarPicture?>> bars = new();
    static readonly Rect middle = new(0.35, 0.35, 0.3, 0.3);
    static readonly Dictionary<string, Shape> shapes = ReadShapes();
    static readonly Dictionary<string, double[]> floors = ReadFloors();
    static readonly Dictionary<string, Bounds> bounds = [];
    static readonly Lazy<RealWallpaper?> copper = new(() =>
        HasScreens && EngineTools.OpenOwnPicture(Path.Combine(folder, "wall-mac.webp")) is { } picture ? new([], picture) : null);

    /// `Screen`: in the last frame, as fractions of the picture. `Places`: all screens in each frame, or empty when the pictures
    /// have something on them already. `Bars`: which bar fits each screen, or null where none belongs, as above a keyboard.
    sealed record Shape(Rect Screen, ScreenPlace[][] Places, string?[] Bars);

    public static IEnumerable<string> Shapes(string kind) =>
        shapes.Keys.Select(key => key.Split('-')).Where(parts => parts.Length == 2 && parts[0] == kind && parts[1] != "").Select(parts => parts[1]);

    /// Our own, for a Mac whose wallpaper isn't here. Windows and Linux have none like it: their screens stay dark.
    public static RealWallpaper? Copper => copper.Value;

    /// The pictures have black screens, for what the computers really show.
    public static bool HasScreens => shapes.Values.Any(shape => shape.Places.Length > 0);

    /// With nothing on it, its screen is dark.
    public static Task<WriteableBitmap?> Still(DeviceLook look, Lit? lit) =>
        stills.Get((look.Id, lit), () => Load($"{look.Id}-00", look, 0, lit));
    public static Task<WriteableBitmap?> Thumbnail(DeviceLook look, Lit? lit) =>
        (lit?.Wallpaper.Thumbnails ?? thumbnails).GetOrAdd($"{look.Id} {lit?.Bar}", _ => Load($"s-{look.Id}", look, 0, lit));

    /// The device turning to face you. Large, so nobody keeps it longer than needed.
    public static async Task<WriteableBitmap[]> Turn(DeviceLook look, Lit? lit)
    {
        var loaded = await Task.WhenAll(Enumerable.Range(0, Frames).Select(i => Load($"{look.Id}-{i:00}", look, i, lit)));
        return [.. loaded.OfType<WriteableBitmap>()];
    }

    /// The engine reads WebP, because not every Windows does. Call it on the window's thread, which alone may make bitmaps.
    static async Task<WriteableBitmap?> Load(string name, DeviceLook look, int frame, Lit? lit)
    {
        // A wallpaper that can't be drawn leaves the screen dark, and never closes the app.
        try { return await Draw(name, look, frame, lit); }
        catch (Exception) when (lit != null) { return await Load(name, look, frame, null); }
    }

    static async Task<WriteableBitmap?> Draw(string name, DeviceLook look, int frame, Lit? lit)
    {
        var path = Path.Combine(folder, name + ".webp");
        var shape = shapes.GetValueOrDefault(look.Hint);
        ScreenPlace[] places = shape?.Places is { Length: Frames } all ? all[frame] : [];
        BarPicture?[] over = shape == null || lit == null ? [] : await Task.WhenAll(shape.Bars.Select(bar => Bar(lit.Bar, bar)));
        if (await Task.Run(() => EngineTools.ReadWebp(path, places, lit?.Wallpaper.Picture, over)) is not { } picture) return null;
        var bitmap = new WriteableBitmap((int)picture.Width, (int)picture.Height);
        picture.Pixels.CopyTo(bitmap.PixelBuffer);
        bitmap.Invalidate();
        return bitmap;
    }

    static Task<BarPicture?> Bar(string bar, string? fits) => fits == null ? Task.FromResult<BarPicture?>(null)
        : bars.GetOrAdd($"bar-{bar}-{fits}.webp", name => Task.Run(() => EngineTools.OpenBar(Path.Combine(folder, name))));

    /// Where the screen is in the last frame, as fractions of the picture. Computers without a screen use their middle.
    public static Rect Screen(DeviceLook look) => shapes.TryGetValue(look.Hint, out var shape) ? shape.Screen : middle;

    /// Where the device itself is in its picture at rest, measured in the small one. The same for all finishes.
    public static Bounds Outline(DeviceLook look, WriteableBitmap small)
    {
        if (bounds.TryGetValue(look.Hint, out var known)) return known;
        return bounds[look.Hint] = Bounds.Of(small.PixelBuffer.ToArray(), small.PixelWidth, small.PixelHeight, Edge(look, 0));
    }

    /// Where the middle of the shadow is under this picture of the turn, as a fraction of the picture's height.
    public static double Shadow(DeviceLook look, int frame) => Floor.Shadow(Edge(look, frame));
    /// How much lower this picture of the turn is drawn, its shadow too.
    public static double Shift(DeviceLook look, int frame) => Floor.Shift(Edge(look, frame), frame / (Frames - 1.0));
    static double? Edge(DeviceLook look, int frame) => floors.TryGetValue(look.Hint, out var edges) ? edges[frame] : null;

    static Dictionary<string, double[]> ReadFloors()
    {
        try { return Floor.Read(File.ReadAllBytes(Path.Combine(folder, "floor.json")), Frames); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return []; }
    }

    static Dictionary<string, Shape> ReadShapes()
    {
        try
        {
            using var file = JsonDocument.Parse(File.ReadAllBytes(Path.Combine(folder, "screens.json")));
            var read = file.RootElement.EnumerateObject().ToDictionary(item => item.Name, item => item.Value.ValueKind == JsonValueKind.Array ? WithScreens(item.Value) : WithoutScreens(item.Value));
            // The old list leaves out the towers, which had no screen then.
            if (read.Values.All(shape => shape.Places.Length == 0))
                foreach (var tower in (string[])["classic", "cube", "glass", "slim", "mini"]) read.TryAdd($"tower-{tower}", new(middle, [], []));
            return read;
        }
        catch (Exception error) when (error is IOException or JsonException) { return []; }
    }

    /// Something is on the screen in the pictures themselves.
    static Shape WithoutScreens(JsonElement shape)
    {
        double Side(string name) => shape.GetProperty(name).GetDouble();
        return new(new Rect(Side("x"), Side("y"), Side("w"), Side("h")), [], []);
    }

    /// A list of screens, the main one first, each with a row of points for every frame: `studies/looks/v2/pack.py`.
    static Shape WithScreens(JsonElement screens)
    {
        ScreenPlace Place(JsonElement screen, int frame) => new(screen.GetProperty("ratio").GetSingle(), screen.GetProperty("corner").GetSingle(),
            [.. screen.GetProperty("points")[frame].EnumerateArray().Select(number => number.GetSingle())]);
        ScreenPlace[][] places = [.. Enumerable.Range(0, Frames).Select(frame => screens.EnumerateArray().Select(screen => Place(screen, frame)).ToArray())];
        var points = places[^1][0].Points;
        var (across, down) = (points.Where((_, i) => i % 2 == 0).ToArray(), points.Where((_, i) => i % 2 == 1).ToArray());
        return new(new Rect(across.Min(), down.Min(), across.Max() - across.Min(), down.Max() - down.Min()), places, [.. screens.EnumerateArray().Select(screen => screen.GetProperty("bar").GetString())]);
    }
}
