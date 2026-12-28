using System.Diagnostics;
using Microsoft.Windows.AppNotifications;

namespace Tiptop;

/// Carries out what `Notices` decides, with Windows' own notifications: no server of Microsoft's has a part in it. There is only one kind, always the
/// same, and nothing in it is ever read. Windows keeps this app's name, icon and place in the person's part of the registry, so that it can show them
/// and start the app after a click.
sealed class SystemNotices : INoticeSystem, IDisposable
{
    const string Words = "A new device wants to join your account. Is it yours?", Tag = "request";
    readonly MainWindow window;
    readonly Func<Settings> settings;
    /// Null when Windows shows none for this app at all, as when it was started as an administrator.
    readonly AppNotificationManager? own;

    public SystemNotices(MainWindow window, Func<Settings> settings, Action clicked)
    {
        (this.window, this.settings) = (window, settings);
        try
        {
            if (AppNotificationManager.IsSupported())
            {
                var made = AppNotificationManager.Default;
                // Before Windows knows the app, or a click would start another copy. Whatever the notification says or carries, a click only opens the window.
                made.NotificationInvoked += (_, _) => window.DispatcherQueue.TryEnqueue(() => clicked());
                made.Register();
                own = made;
            }
        }
        // Without notifications everything else still works, and the request is in the window.
#if DEMO
        catch (Exception error) { Demo.Note("notifications: " + error); }
#else
        catch (Exception) { }
#endif
        // One that a crash left behind.
        Clear();
#if DEMO
        Last = this;
#endif
    }

    public bool IsAllowed
    {
        get
        {
            try { return own?.Setting == AppNotificationSetting.Enabled; }
            catch (Exception) { return false; }
        }
    }

    public bool IsInFront => window.Front.Is;
    public long[] Rang { get => settings().NotifiedAt; set { settings().NotifiedAt = value; settings().Save(); } }
    public void OpenWindow() => window.ComeForward();

    public void Show()
    {
        // The words are ours, so nothing in them has to be made safe for XML.
        try { own?.Show(new AppNotification($"<toast><visual><binding template=\"ToastGeneric\"><text>{Words}</text></binding></visual></toast>") { Tag = Tag, ExpiresOnReboot = true }); }
        catch (Exception) { }
    }

    public void Clear() => _ = Cleared();

    async Task Cleared()
    {
        try { if (own != null) await own.RemoveAllAsync(); }
        catch (Exception) { }
    }

    public void OpenSettings()
    {
        const string page = "ms-settings:notifications";
#if DEMO
        Asked = page;
#else
        try { Process.Start(new ProcessStartInfo(page) { UseShellExecute = true })?.Dispose(); }
        catch (Exception) { }
#endif
    }

    /// The app ends. A notification that stays would lead to nothing.
    public void Dispose()
    {
        try
        {
            Task.Run(Cleared).Wait(1000);
            own?.Unregister();
        }
        catch (Exception) { }
    }

#if DEMO
    /// The demo opens nothing. This is what it would have opened.
    public static string? Asked;
    public static SystemNotices? Last;
    public string Says => own == null ? "none for an administrator" : own.Setting.ToString();
    /// How many Windows has for this app now.
    public async Task<int> Count() => own == null ? 0 : (await own.GetAllAsync()).Count;
#endif
}
