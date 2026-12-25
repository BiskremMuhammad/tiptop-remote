using System.Collections.Concurrent;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml.Media.Imaging;
using Tiptop.Engine;
using Core = global::Tiptop.Engine.Tiptop;

namespace Tiptop;

/// The wallpaper that a computer really has, and the small pictures of devices that it is already on.
/// `hasLightBar`: of a Windows PC. Any other system has only one bar.
sealed class RealWallpaper(byte[] file, ScreenPicture picture, bool hasLightBar = true)
{
    public byte[] File => file;
    public ScreenPicture Picture => picture;
    public bool HasLightBar => hasLightBar;
    /// They go away together with it.
    public readonly ConcurrentDictionary<string, Task<WriteableBitmap?>> Thumbnails = new();
}

/// The wallpapers of the computers on the list, and the switches for them. The engine keeps both.
/// The engine asks for them too, by itself, but only while `InFront` says so. No question ever appears for that, and it opens nothing.
sealed class WallpaperModel : Observable, WallpaperEvents
{
    readonly Core core;
    readonly Viewer viewer;
    Dictionary<string, RealWallpaper> kept = [];
    string[] ids = [];
    Wallpapers? engine;
    Nearby[] near = [];
    bool isInFront;
    int look;

    public WallpaperModel(DispatcherQueue queue, Core core, Viewer viewer) : base(queue)
    {
        (this.core, this.viewer) = (core, viewer);
        // The first computer may only just have been paired.
        viewer.Changed += () => { if (engine == null || !viewer.Devices.Select(device => device.Id).SequenceEqual(ids)) Look(); };
        viewer.Found += computers => { near = computers; TellNear(); };
        Look();
    }

    /// Not before the devices' pictures have a screen to put them on, and a computer that could have one.
    /// Without a computer there may be no key yet either, and the engine would ask for Windows Hello to make it.
    public bool HasSwitches => engine != null && DeviceArt.HasScreens;

    /// Other computers may be asked now. Without black screens there is nothing to ask for.
    public bool IsAsking => isInFront && HasSwitches;

    /// See `Front`. On false a visit ends at once.
    public void InFront(bool now)
    {
        isInFront = now;
        engine?.SetInUse(IsAsking);
    }

    void TellNear() => engine?.SetNear([.. near.Select(one => new NearHost(one.Id, one.Address, one.Port))]);

    public bool IsOn => engine?.IsOn() ?? true;
    public bool IsOnFor(string id) => engine?.IsOnFor(id) ?? true;
    public void Set(bool on) => Switch(() => engine?.SetOn(on));
    public void Set(string id, bool on) => Switch(() => engine?.SetOnFor(id, on));

    /// Null: the screen is dark. So it is for every computer whose system isn't known, because then its bar isn't either.
    public Lit? On(string id, HostSystem? system)
    {
        if (system is not { } known) return null;
        var wallpaper = kept.GetValueOrDefault(id) ?? (known == HostSystem.Mac ? DeviceArt.Copper : null);
        return wallpaper == null ? null : new(wallpaper, known);
    }

    /// The computer may also have said for the first time which system it runs.
    void WallpaperEvents.Changed() => Queue.TryEnqueue(() => { viewer.Refresh(); Look(); });

    void Switch(Action change)
    {
        // It still counts until the app ends.
        try { change(); } catch (EngineException) { }
        Notify();
    }

    async void Look()
    {
        var own = ++look;
        ids = [.. viewer.Devices.Select(device => device.Id)];
        try
        {
            if (engine == null && core.Hosts().Length > 0)
            {
                engine = core.Wallpapers(this);
                TellNear();
                InFront(isInFront);
            }
        }
        catch (EngineException) { return; }
        if (engine is not { } asked) return;
        var (all, before) = (ids, kept);
        var now = await Task.Run(() =>
        {
            var found = new Dictionary<string, RealWallpaper>();
            foreach (var id in all)
            {
                try
                {
                    if (asked.Wallpaper(id) is not { } its) continue;
                    // The same one stays, with everything that was drawn with it. With another bar it is drawn anew.
                    var same = before.TryGetValue(id, out var old) && old.File.AsSpan().SequenceEqual(its.Picture) ? old : null;
                    if (same != null && same.HasLightBar == its.HasLightBar) found[id] = same;
                    else if ((same?.Picture ?? EngineTools.OpenScreenPicture(its.Picture)) is { } picture) found[id] = new(its.Picture, picture, its.HasLightBar);
                }
                // Whatever it is, only this one screen stays dark. Otherwise the app would close, and again at every start.
                catch (Exception) { }
            }
            return found;
        });
        if (own != look) return;
        kept = now;
        Notify();
    }

#if DEMO
    /// As if this computer had sent our own wallpaper, and said this about its bar.
    public void Pretend(string id, bool hasLightBar)
    {
        kept = new(kept) { [id] = new([], DeviceArt.Copper!.Picture, hasLightBar) };
        Notify();
    }
#endif
}
