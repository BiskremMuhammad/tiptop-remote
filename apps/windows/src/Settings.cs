using System.Diagnostics;
using System.Text.Json;
using System.Text.Json.Serialization;
using Microsoft.Win32;
using Tiptop.Engine;
using Windows.ApplicationModel;

namespace Tiptop;

/// What the person chose on this PC. Nothing secret: keys and the PIN are the engine's, sealed by the security chip.
sealed class Settings
{
    public string Appearance { get; set; } = "auto";
    /// The home screen shows the computers as a list. Only its button changes this.
    public bool HomeIsList { get; set; }
    public bool ShareClipboard { get; set; } = true;
    public bool AltIsCommand { get; set; }
    /// The key for shortcuts in an open computer. Nothing: nobody chose, and the keyboard in use decides.
    [JsonConverter(typeof(JsonStringEnumConverter<OwnKey>))] public OwnKey? ShortcutKey { get; set; }
    /// One round button instead of the bar over an open computer, and where it stands: 0 at the left end of the top edge, 1 at the right one.
    public bool SmallControls { get; set; }
    public double SmallControlsPlace { get; set; } = 0.5;
    /// A finger on another computer's picture moves a pointer, instead of being on what it means.
    public bool TouchIsMouse { get; set; }
    /// Closed these tips once. Until then they come over the first picture, those about fingers with the first finger.
    public bool SawZoomTips { get; set; }
    public bool SawTouchTips { get; set; }
    public bool SawMouseTips { get; set; }
    /// Minutes, or 0 for never.
    [JsonPropertyName("CloseAfter")] public int IdleMinutes { get; set; }
    /// The name it had when 15 was the default. That one was saved for everybody, so it isn't anybody's choice. Only read, never written.
    [JsonPropertyName("IdleMinutes"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public int? OldIdleMinutes { get => null; set { if (value is { } chosen and not 15) IdleMinutes = chosen; } }
    public bool StaysAwake { get; set; } = true;
    public bool HostEnabled { get; set; }
    /// What was answered on the pages of the first start. Only about which one to show: they turn nothing on. See `FirstStart`.
    public bool SkippedWelcome { get; set; }
    public bool WasAsked { get; set; }
    /// For this PC's picture on the owner's other devices.
    public bool ShareWallpaper { get; set; } = true;
    /// When it notified in the last ten minutes. See `NoticeLimit`.
    public long[] NotifiedAt { get; set; } = [];
    /// Puts new versions in by itself. Only for a copy that no store brings new ones to.
    public bool UpdatesItself { get; set; } = true;
    public UpdateNotes Updates { get; set; } = new();
    /// The style the person chose for a computer, by its id.
    public Dictionary<string, string> Looks { get; set; } = [];

    public const string NotSaved = "Couldn’t save this. Try again.", CouldOpen = "Couldn’t save this. A restart could open this PC again.",
        CouldShare = "Couldn’t save this. A restart could turn it on again.";
    /// Whether the file says the same as this.
    [JsonIgnore] public bool IsSaved { get; private set; } = true;

    string? file;
    /// Whether the file may say that this PC can be opened.
    bool opens;

    public static Settings Read(string file)
    {
        Settings? found = null;
        try { found = JsonSerializer.Deserialize<Settings>(File.ReadAllBytes(file)); }
        catch (Exception error) when (error is IOException or JsonException or UnauthorizedAccessException) { }
        // One that couldn't be read may say so.
        var opens = found?.HostEnabled ?? File.Exists(file);
        found ??= new();
        (found.file, found.opens) = (file, opens);
        return found;
    }

    /// Whether it worked. Without a file, as with the pretend computers, there is nothing to do.
    public bool Save()
    {
        if (file == null) return true;
        try
        {
            // Whole or not at all, also when the power fails: first the new file is on the disk, then it takes the old one's place.
            using (var made = new FileStream(file + ".new", FileMode.Create, FileAccess.Write)) Write(made);
            if (!Native.Replace(file + ".new", file)) return IsSaved = false;
            opens = HostEnabled;
            return IsSaved = true;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return IsSaved = false; }
    }

    void Write(FileStream to)
    {
        to.Write(JsonSerializer.SerializeToUtf8Bytes(this));
        to.Flush(true);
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
    public bool TryUpdatesItself(bool on) => Try(UpdatesItself, on, now => UpdatesItself = now);
    public bool TryIdleMinutes(int minutes) => Try(IdleMinutes, minutes, now => IdleMinutes = now);
    public bool TryTurnHostingOn() => Try(HostEnabled, true, now => HostEnabled = now);

    /// Off in any case, for as long as the app runs. See `IsSaved` for whether to save again.
    public void TurnClipboardOff() { ShareClipboard = false; SaveAgain(); }

    /// Off in any case, for as long as the app runs. Returns whether it also stays off after a restart. See `IsSaved` for whether to save again.
    public bool TurnHostingOff() { HostEnabled = false; return SaveAgain(); }

    /// Returns false if a restart could open this PC although its owner turned that off.
    public bool SaveAgain()
    {
        if (Save() || HostEnabled || !opens) return true;
        // The disk may be full. There is room where the old settings are. Emptied first: whatever is there until the last byte is written counts as off.
        try
        {
            using var old = new FileStream(file!, FileMode.Open, FileAccess.Write, FileShare.None);
            old.SetLength(0);
            old.Flush(true);
            opens = false;
            Write(old);
            return IsSaved = true;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
        if (!opens) return true;
        // Without its file nothing can be opened after a restart, as on a Mac. Everything else in it is still here.
        try { File.Delete(file!); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return false; }
        opens = false;
        Save();
        return true;
    }
}

/// A PC that restarted can only be opened if Tiptop is running. It starts with its window closed, when its owner signs in to Windows.
/// In a package Windows doesn't look at the registry: the package has an entry of its own (`AppxManifest.xml`).
static class LoginItem
{
    const string Key = @"Software\Microsoft\Windows\CurrentVersion\Run", Approved = @"Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run", Name = "Tiptop Remote";
    public const string Quietly = "--in-background";
    static string Command => $"\"{Environment.ProcessPath}\" {Quietly}";

    /// Null in a plain copy, or when Windows doesn't say. What was turned off in Windows itself can only be turned on again there.
    public static StartupTaskState? Packaged => Native.IsPackaged ? Ask(own => Task.FromResult(own.State)) : null;

    /// Not on the window's own thread, which would wait for itself.
    static StartupTaskState? Ask(Func<StartupTask, Task<StartupTaskState>> what)
    {
        try { return Task.Run(async () => await what(await StartupTask.GetAsync("Start"))).GetAwaiter().GetResult(); }
        catch (Exception) { return null; }
    }

    public static void OpenWindowsSettings()
    {
        try { Process.Start(new ProcessStartInfo("ms-settings:startupapps") { UseShellExecute = true })?.Dispose(); }
        catch (Exception) { }
    }

    public static bool IsOn
    {
        get
        {
            if (Native.IsPackaged) return Packaged is StartupTaskState.Enabled or StartupTaskState.EnabledByPolicy;
            return Registered() == Command;
        }
    }

    /// What starts with Windows from the registry under this app's name, if it isn't turned off.
    static string? Registered()
    {
        using var run = Registry.CurrentUser.OpenSubKey(Key);
        using var approved = Registry.CurrentUser.OpenSubKey(Approved);
        // Task Manager and Windows' own settings turn it off here: an odd first byte.
        return approved?.GetValue(Name) is byte[] { Length: > 0 } state && state[0] % 2 == 1 ? null : run?.GetValue(Name) as string;
    }

    /// In a package, for a PC that can be opened: if the plain copy before it started with Windows, this one does from now on. Only once, so that
    /// whoever turns it off later is heard. The plain copy's own entry can only be deleted by that one.
    public static void TakeOver()
    {
        const string took = "start";
        try
        {
            var notes = Windows.Storage.ApplicationData.Current.LocalSettings.Values;
            if (!notes.TryAdd(took, true) || Registered() == null) return;
            if (Packaged == StartupTaskState.Disabled) Set(true);
        }
        catch (Exception) { }
    }

    public static void Set(bool on)
    {
        if (Native.IsPackaged)
        {
            Ask(async own =>
            {
                if (on) return await own.RequestEnableAsync();
                own.Disable();
                return own.State;
            });
            return;
        }
        using var run = Registry.CurrentUser.CreateSubKey(Key);
        using var approved = Registry.CurrentUser.CreateSubKey(Approved);
        approved.DeleteValue(Name, false);
        if (on) run.SetValue(Name, Command); else run.DeleteValue(Name, false);
    }
}
