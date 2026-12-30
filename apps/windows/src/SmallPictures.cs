using System.Runtime.InteropServices.WindowsRuntime;
using Microsoft.UI.Xaml.Media.Imaging;
using Tiptop.Engine;

namespace Tiptop;

/// Small still pictures of the displays, for the choice between them. Only in memory, and only while that is open. On the window's thread. `ask`:
/// whether the engine brings those of the others. `own`: the one of the display on the screen, which nobody asks the other computer for.
sealed class SmallPictures
{
    readonly SeenDisplays displays;
    readonly Action<bool> ask;
    readonly Func<Task<StillPicture?>> own;
    readonly Dictionary<uint, WriteableBitmap> all = [];
    bool isOpen;
    /// How often it was opened or closed: what was begun before doesn't count.
    int round;
    uint? making;

    public SmallPictures(SeenDisplays displays, Action<bool> ask, Func<Task<StillPicture?>> own)
    {
        (this.displays, this.ask, this.own) = (displays, ask, own);
        displays.Changed += Look;
    }

    public event Action? Changed;
    /// Null: only its number.
    public WriteableBitmap? Of(uint display) => all.GetValueOrDefault(display);

    /// Whether the choice is open and the app in front. When not, they are gone.
    public void Show(bool on)
    {
        if (isOpen == on) return;
        (isOpen, making) = (on, null);
        round++;
        ask(on);
        if (on) { Look(); return; }
        if (all.Count == 0) return;
        all.Clear();
        Changed?.Invoke();
    }

    /// Null: there is none, also no older one.
    public void Arrived(uint display, SmallPicture? picture)
    {
        if (!isOpen || !IsThere(display)) return;
        if (picture == null) { if (!all.Remove(display)) return; } else all[display] = Bitmap(picture);
        Changed?.Invoke();
    }

    bool IsThere(uint display) => displays.List.Any(one => one.Id == display);

    /// What is unplugged goes, and the display that is on the screen needs its own.
    async void Look()
    {
        if (!isOpen) return;
        var gone = all.Keys.Where(display => !IsThere(display)).ToArray();
        foreach (var display in gone) all.Remove(display);
        if (gone.Length > 0) Changed?.Invoke();
        if (displays.Shown is not { } shown || !IsThere(shown) || all.ContainsKey(shown) || making == shown) return;
        making = shown;
        var now = round;
        var still = await own();
        if (now != round) return;
        making = null;
        // While it changes, the screen may already show the next one.
        if (displays.Shown == shown && still is { } made && made.Display == shown) Arrived(shown, made.Picture);
    }

    static WriteableBitmap Bitmap(SmallPicture picture)
    {
        var pixels = picture.Rgba;
        // Windows has blue first.
        for (var i = 0; i + 3 < pixels.Length; i += 4) (pixels[i], pixels[i + 2]) = (pixels[i + 2], pixels[i]);
        var bitmap = new WriteableBitmap((int)picture.Width, (int)picture.Height);
        pixels.CopyTo(bitmap.PixelBuffer);
        bitmap.Invalidate();
        return bitmap;
    }
}
