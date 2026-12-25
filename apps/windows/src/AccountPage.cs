using System.Globalization;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.UI.Xaml.Shapes;
using Tiptop.Engine;
using Windows.Storage.Pickers;

namespace Tiptop;

/// You, your devices, and leaving. The first page of Settings.
sealed class AccountPage(AccountModel account, Viewer viewer, WallpaperModel wallpapers, MainWindow window, Action closed)
{
    public UIElement Make()
    {
        var (state, problem) = (account.State, Words.For(account.State.Problem));
        if (!account.IsActive)
        {
            // The card in front says what went wrong.
            var words = Ui.Column(6, Avatar(null, null, 72).With(new Thickness(0, 0, 0, 8)), Ui.Text("Not signed in", 20, null, FontWeights.SemiBold),
                Ui.Text((window.IsSigningIn ? null : problem) ?? "Sign in on each of your devices.\nThey find each other by themselves.", 15, Theme.Soft), Ui.Primary("Sign in", () => { window.SignIn(); closed(); }).With(new Thickness(0, 12, 0, 0)));
            return Ui.Panel("", words.With(new Thickness(0, 30, 0, 30)));
        }
        var trouble = account.Trouble ?? problem ?? (state.IsConnected ? null : Offline(state.LastChecked));
        var leave = Ui.Across(8, Ui.Quiet("Sign out", account.IsOnlyDevice ? AskDelete : AskSignOut), Ui.Quiet("Delete account…", AskDelete)).With(across: HorizontalAlignment.Center);
        return Ui.Column(22, Person(state), Ui.Problem(trouble), Ui.Panel("Your devices", [.. state.Devices.Select(Row)]), leave);
    }

    void AskDelete() => window.Confirm("Delete your Tiptop account?", account.IsOnlyDevice ? "This is your only device, so signing out deletes your account." : "Your devices will no longer find each other. This can’t be undone.",
        "Delete account", async () => await account.Delete());
    void AskSignOut() => window.Confirm("Sign out of Tiptop on this PC?", "This PC and your other devices stop finding each other.", "Sign out", async () => await account.SignOut());

    /// A server that goes quiet could be hiding that a device was removed, so this says since when.
    static string Offline(long? lastChecked) => lastChecked is { } time ? $"Offline. Your devices were last checked {Words.Ago(time)}." : "Offline. Your devices still work on this network.";

    // MARK: You

    StackPanel Person(AccountState state)
    {
        var camera = new Border
        {
            Width = 30, Height = 30, CornerRadius = new CornerRadius(15), Background = Theme.Button, BorderBrush = Theme.Base, BorderThickness = new Thickness(2),
            HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Bottom, Child = Ui.Glyph("\uE722", 12, Theme.ButtonText), IsHitTestVisible = false,
        };
        Button? photo = null;
        photo = Ui.Bare(Avatar(state.Photo, state.Name, 88), () =>
        {
            if (state.Photo == null) Choose();
            else Ui.Menu(photo!, [("Choose a photo…", Choose, false), ("Remove photo", async () => await account.SetPhoto(null), true)]);
        }, 44).Named("Your photo");
        // On top of the button, whose round shape would cut it off.
        var both = new Grid { HorizontalAlignment = HorizontalAlignment.Center, Children = { photo, camera } };
        var name = new NameField(state.Name ?? "", "Change your name", 24, async typed => await account.SetName(typed), closed, "Add your name").With(new Thickness(0, 10, 0, 0));
        return Ui.Column(2, both, name, state.Person == null ? null : Ui.Text(state.Person, 13, Theme.Soft));
    }

    async void Choose()
    {
        try
        {
            var picker = new FileOpenPicker { ViewMode = PickerViewMode.Thumbnail, SuggestedStartLocation = PickerLocationId.PicturesLibrary };
            foreach (var kind in (string[])[".jpg", ".jpeg", ".png", ".heic", ".webp", ".bmp", ".gif", ".tif", ".tiff"]) picker.FileTypeFilter.Add(kind);
            WinRT.Interop.InitializeWithWindow.Initialize(picker, window.Handle);
            if (await picker.PickSingleFileAsync() is not { } file) return;
            using var picture = await file.OpenReadAsync();
            await account.Use(await ProfilePhoto.Make(picture));
        }
        catch (Exception) { await account.Use(null); }
    }

    static (byte[] Photo, WriteableBitmap? Picture)? last;

    /// The picture, or the first letters of the name.
    static Grid Avatar(byte[]? photo, string? name, double size)
    {
        UIElement inside = LettersOf(name) is { } letters ? Ui.Text(letters, size * 0.36, Theme.Accent, FontWeights.Medium).With(down: VerticalAlignment.Center) : Ui.Glyph("\uE77B", size * 0.42);
        var circle = new Grid { Width = size, Height = size, Children = { new Ellipse { Fill = Theme.Fill, Stroke = Theme.Line, StrokeThickness = 1 }, inside } };
        // The button around it says what this is.
        AutomationProperties.SetAccessibilityView(inside, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
        if (photo != null) Show(photo);
        return circle;

        async void Show(byte[] now)
        {
            // The page is made again with every change, and the picture shouldn't blink.
            if (last is not { } known || !known.Photo.AsSpan().SequenceEqual(now)) last = known = (now, await ProfilePhoto.Read(now));
            if (known.Picture == null) return;
            circle.Children.Clear();
            circle.Children.Add(new Ellipse { Fill = new ImageBrush { ImageSource = known.Picture, Stretch = Stretch.UniformToFill }, Stroke = Theme.Line, StrokeThickness = 1 });
        }
    }

    /// Of the first word and the last.
    public static string? LettersOf(string? name)
    {
        var words = (name ?? "").Split(' ', StringSplitOptions.RemoveEmptyEntries);
        if (words.Length == 0) return null;
        static string First(string word) => StringInfo.GetNextTextElement(word).ToUpper(CultureInfo.CurrentCulture);
        return words.Length == 1 ? First(words[0]) : First(words[0]) + First(words[^1]);
    }

    // MARK: A device

    UIElement Row(AccountDevice device)
    {
        FrameworkElement picture;
        if (device.Platform is DevicePlatform.Ios or DevicePlatform.Android) picture = Ui.Glyph("\uE8EA", 24);
        else
        {
            var image = new Image { Stretch = Stretch.Uniform };
            picture = image;
            HostSystem? system = device.Platform switch { DevicePlatform.Mac => HostSystem.Mac, DevicePlatform.Windows => HostSystem.Windows, DevicePlatform.Linux => HostSystem.Linux, _ => null };
            Fill(image, viewer.LookOf(device), wallpapers.On(device.Id, system));
        }
        AutomationProperties.SetAccessibilityView(picture, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
        var name = new NameField(device.Name, $"Rename {device.Name}", 15, async typed => await account.RenameDevice(device.Id, typed), closed);
        var dot = device is { IsOnline: true, IsThis: false } ? new Ellipse { Width = 7, Height = 7, Fill = Theme.Online, VerticalAlignment = VerticalAlignment.Center } : null;
        var seen = device.IsThis ? "This PC" : device.IsOnline ? "Online" : device.LastSeen is { } time ? Words.Seen(time) : "Signed out";
        var words = Ui.Column(2, name, Ui.Across(6, dot, Ui.Line(seen, 13, Theme.Soft))).With(down: VerticalAlignment.Center);
        // Its own name too, which is signed. A wrong one here could make someone remove the wrong device.
        var full = device.Name == device.OwnName ? device.Name : $"{device.Name} ({device.OwnName})";
        void AskRemove() => window.Confirm($"Remove {full}?", "It stops working with your other devices right away.", "Remove", async () => await account.Remove(device.Id));
        Button? more = null;
        more = Ui.Bare(Ui.Glyph("\uE712", 15), () =>
        {
            if (device.IsThis) Ui.Menu(more!, [("Rename", name.Edit, false)], atEnd: true);
            else Ui.Menu(more!, [("Rename", name.Edit, false), ("Remove…", AskRemove, true)], atEnd: true);
        }, 16).Named($"More for {device.Name}");
        (more.Width, more.Height, more.VerticalAlignment) = (32, 32, VerticalAlignment.Center);

        var row = new Grid { MinHeight = 70, ColumnSpacing = 14 };
        foreach (var width in (GridLength[])[new(56), new(1, GridUnitType.Star), GridLength.Auto]) row.ColumnDefinitions.Add(new ColumnDefinition { Width = width });
        foreach (var part in (FrameworkElement[])[new Grid { Height = 45, VerticalAlignment = VerticalAlignment.Center, Children = { picture } }, words, more])
        {
            Grid.SetColumn(part, row.Children.Count);
            row.Children.Add(part);
        }
        return row;
    }

    static async void Fill(Image image, DeviceLook look, Lit? lit) => image.Source = await DeviceArt.Thumbnail(look, lit);
}
