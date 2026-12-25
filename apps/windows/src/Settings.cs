using System.Text.Json;
using System.Text.Json.Serialization;
using Microsoft.Win32;

namespace Tiptop;

/// What the person chose on this PC. Nothing secret: keys and the PIN are the engine's, sealed by the security chip.
sealed class Settings
{
    public string Appearance { get; set; } = "auto";
    public bool ShareClipboard { get; set; } = true;
    public bool AltIsCommand { get; set; }
    /// Minutes, or 0 for never.
    public int IdleMinutes { get; set; } = 15;
    public bool StaysAwake { get; set; } = true;
    public bool HostEnabled { get; set; }
    /// For this PC's picture on the owner's other devices.
    public bool ShareWallpaper { get; set; } = true;
    /// The style the person chose for a computer, by its id.
    public Dictionary<string, string> Looks { get; set; } = [];

    public const string NotSaved = "Couldn’t save this. Try again.";
    /// Whether the file says the same as this.
    [JsonIgnore] public bool IsSaved { get; private set; } = true;

    string? file;

    public static Settings Read(string file)
    {
        Settings? found = null;
        try { found = JsonSerializer.Deserialize<Settings>(File.ReadAllBytes(file)); }
        catch (Exception error) when (error is IOException or JsonException or UnauthorizedAccessException) { }
        found ??= new();
        found.file = file;
        return found;
    }

    /// Whether it worked. Without a file, as with the pretend computers, there is nothing to do.
    public bool Save()
    {
        if (file == null) return true;
        try
        {
            // Whole or not at all.
            File.WriteAllBytes(file + ".new", JsonSerializer.SerializeToUtf8Bytes(this));
            File.Move(file + ".new", file, true);
            return IsSaved = true;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return IsSaved = false; }
    }

    /// When it can't be saved it stays as it was: otherwise it would look turned off, and be on again after a restart.
    bool Try<T>(T before, T now, Action<T> set)
    {
        var wasSaved = IsSaved;
        set(now);
        if (Save()) return true;
        set(before);
        IsSaved = wasSaved;
        return false;
    }

    public bool TryShareWallpaper(bool on) => Try(ShareWallpaper, on, now => ShareWallpaper = now);
    public bool TryShareClipboard(bool on) => Try(ShareClipboard, on, now => ShareClipboard = now);
    public bool TryIdleMinutes(int minutes) => Try(IdleMinutes, minutes, now => IdleMinutes = now);
    public bool TryTurnHostingOn() => Try(HostEnabled, true, now => HostEnabled = now);

    /// Off in any case, for as long as the app runs. Returns whether it also stays off after a restart. See `IsSaved` for whether to save again.
    public bool TurnHostingOff()
    {
        HostEnabled = false;
        if (Save()) return true;
        // The disk may be full. Without its file nothing can be opened after a restart, as on a Mac. Everything else in it is still here, and
        // there is room for it now.
        try { File.Delete(file!); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return false; }
        Save();
        return true;
    }
}

/// A PC that restarted can only be opened if Tiptop is running. It starts with its window closed, when its owner signs in to Windows.
static class LoginItem
{
    const string Key = @"Software\Microsoft\Windows\CurrentVersion\Run", Approved = @"Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApps", Name = "Tiptop Remote";
    public const string Quietly = "--in-background";
    static string Command => $"\"{Environment.ProcessPath}\" {Quietly}";

    public static bool IsOn
    {
        get
        {
            using var run = Registry.CurrentUser.OpenSubKey(Key);
            using var approved = Registry.CurrentUser.OpenSubKey(Approved);
            // Task Manager and Windows' own settings turn it off here: an odd first byte.
            return run?.GetValue(Name) as string == Command && !(approved?.GetValue(Name) is byte[] { Length: > 0 } state && state[0] % 2 == 1);
        }
    }

    public static void Set(bool on)
    {
        using var run = Registry.CurrentUser.CreateSubKey(Key);
        using var approved = Registry.CurrentUser.CreateSubKey(Approved);
        approved.DeleteValue(Name, false);
        if (on) run.SetValue(Name, Command); else run.DeleteValue(Name, false);
    }
}
