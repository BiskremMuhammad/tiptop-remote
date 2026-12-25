using System.Text.Json;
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
            return true;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return false; }
    }

    /// When it can't be saved it stays as it was: otherwise it would look turned off, and be on again after a restart.
    public bool TryShareWallpaper(bool on)
    {
        var before = ShareWallpaper;
        ShareWallpaper = on;
        if (Save()) return true;
        ShareWallpaper = before;
        return false;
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
