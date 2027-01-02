# Windows app

Opens your other computers with Windows Hello, and can be opened by them. Windows 11 on a 64-bit Intel or AMD PC with a security chip (TPM 2.0) and Windows Hello set up.

## Build

`apps\windows\build.ps1` needs Rust, the .NET SDK of the version in `global.json` and the C++ build tools. It makes a folder that runs anywhere: no store, no certificate, nothing to install first. `-Demo` adds pretend computers: start it with `--demo`. GitHub builds both on every push (`.github/workflows/windows.yml`), and `look.ps1` takes a picture of every screen there.

Accounts need `$env:TiptopServer`, the account server's address, set before the build. Google sign-in also needs `$env:TiptopGoogleClient` and `$env:TiptopGoogleSecret`, from a Google OAuth client of the type "Desktop app". `$env:TiptopAppleSignIn = 'YES'` adds Apple, for a server with `TIPTOP_APPLE_SERVICES_ID`. Both open in the person's own browser. `dotnet run --project apps\windows\tests` tries that with a pretend Google and a pretend browser.

**How people get it:** one `Tiptop-Setup.exe` from our website. `installer.ps1` makes it from the folder (`installer.iss`, Inno Setup). Nobody sees a window of Inno Setup: `setup/` is ours, a small WPF program that runs on the .NET every Windows has. It shows itself first, then starts the same file once more without a window and gets its real progress. Removing opens it too. It installs for one person, without administrator rights, into `%LOCALAPPDATA%\Programs\Tiptop Remote`, and puts it in the Start menu. It closes an open Tiptop, puts the old version aside as a whole, and puts it back if the new one doesn't get in. It never goes back to a lower build. Removing it leaves the lists in `%LOCALAPPDATA%\Tiptop Remote` and the keys. Nobody signs it yet: `installer.ps1 -Sign <command>` is ready for that, and then signs our own programs inside too. `release.yml` builds it, with GitHub's proof. `look-installer.ps1` installs, updates and removes one with pretend computers on GitHub's machine.

**It updates itself.** `NewVersions.cs` says when: it looks about once an hour, and puts a new one in when nobody is connected and nobody touched this PC for ten minutes. `updates.rs` in the engine says what it takes: a list at `https://updates.tiptop.biskremer.com/windows.txt` that our update key signed, the same key as for the Mac, and only the file with the size and the SHA-256 from that list.

**Some PCs have a package from the Microsoft Store**, which that Store updates. `apps\windows\package.ps1` puts the folder into one (`AppxManifest.xml`, `Logos/`). **Don't install that one by hand:** the first start in it takes over the lists of a plain copy (`moving.rs`). GitHub installs one with pretend computers and a name of its own, and `look-package.ps1` looks at what a package does differently: the start with Windows, notifications, the firewall and a new version.

The package is only for Windows 11 24H2 and newer: older ones would close Tiptop for a new version, whoever is connected. A new version waits while Tiptop runs. Tiptop restarts itself for it when nobody is connected, nothing is in the middle and nobody touched this PC for ten minutes (`Updates.cs`). `AppModel.IsBusy` says what counts: whatever is new and mustn't be interrupted goes in there.

## What is where

- `src/`: the screens, in C# with WinUI 3 and without XAML files. Nothing here knows the network or the security rules.
- `packages/engine/src/windows`: what C# does badly, in Rust: the keys, the screen, video, input, the keyboard and mDNS.
- `packages/engine`: everything that is the same on every system.
- `obj/engine/tiptop.cs`: the engine in C#, made by the build and never committed.

**The weekly report.** `WeeklyReport.cs` asks once, counts and says when it goes, by `packages/protocol/NOTE.md`. `WeeklyNote.cs` has what is in it, and the engine sends it. Only a released build sends (`OwnReport.cs`). Without a yes there is nothing but `report.json` beside the lists; after one, the folder `Report`, which goes as a whole when it is switched off. Minimised, closed to the icon near the clock or with this PC locked, the app counts as in the background (`Front.IsOpen`).

## Who asks for Windows Hello

Windows Hello can't make the kind of key the protocol needs (P-256; it answers "not supported"). So there are two:

1. The key that opens computers is made inside the security chip. It can't be copied, and the chip refuses to sign without a 32 byte secret.
2. That secret is encrypted with a key of Windows Hello whose cache is off, so Windows gives it back only after a face, a fingerprint or the Windows PIN, each time.

So it is Windows and the chip that ask, not the app. What this doesn't stop: a program that already runs as you and reads Tiptop's memory in the moment of signing could keep the secret and use the key on this PC without asking. The key itself still can't leave the PC. If the protocol accepted RSA keys from Windows, the key of Windows Hello could sign by itself, and this gap would close.

The first key is made when somebody first signs in, opens a computer or sets the PIN, not when the app starts. Is the key gone, such as after Windows Hello was set up again, then the app doesn't know the account until somebody signs in, and until then this PC doesn't listen if any device of the account is saved. With a new key it has to be added again, and until then it listens only if a device was paired without an account. `FirstStart.cs` says which page the first start shows.

Adding a device has one page for each step (`AccountCards.cs`, `StepPage.cs`). While a page or a card asks something, `Cover.cs` keeps the keyboard and screen readers away from what is behind it.

When another device asks to be added and nobody has the window in front of them, Windows shows "Are you trying to sign in on a new device?" (`Notices.cs` decides, `SystemNotices.cs` asks Windows). It is Windows' own notification, made on this PC: nothing goes through a server of Microsoft's, and it comes only while Tiptop runs. It says no more than that, and a click only opens the window. For it, Windows keeps a plain copy's name, icon and place under `HKEY_CURRENT_USER\Software\Classes`; a package has them in `AppxManifest.xml`. Started as an administrator, the app gets no notifications.

Setting or changing the PIN uses the key that opens computers, so Windows Hello asks for it in the same way. Then there are five minutes to type the new one.

Turning on "Let my devices open this PC" and adding a device ask with Windows' `UserConsentVerifier`. That is a question by the app, not a lock on a key, like `LAContext` on the Mac.

## Known limits

- Windows shows its lock screen, its administrator questions and Ctrl+Alt+Del only to itself. A viewer sees nothing there and can't click it. That needs a Windows service.
- Windows Hello's window can't be closed by the app. To use the Tiptop PIN, close that window.
- The very first opening on a PC makes the key, and Windows Hello asks for that too. The engine doesn't say so, and the page says "Connecting…" meanwhile. Setting the PIN makes it too, if that comes first.
- While the PIN is typed, other programs of the same person could read the keyboard. Windows has nothing like macOS' secure keyboard entry.
- The first picture tells whether a PC can really make or show HEVC. Where that fails, both sides go on with H.264.
- The "N" editions of Windows need Microsoft's free Media Feature Pack.
- One screen is shared: the main one, and only when it isn't rotated.
- While a computer is open, every key goes there. The exceptions are Ctrl+Alt+Shift+T, which opens Controls, and the key for shortcuts: right Alt, or right Ctrl where the keyboard writes characters with right Alt. The engine holds it back until it is clear what it is for (`own_key.rs`). Nobody has tried it with Sticky Keys or Narrator yet. Windows keeps Ctrl+Alt+Del.
- Two things zoom here instead of scrolling there: the wheel with only the Windows key held, and a pinch on the touchpad. The engine holds that key back until something follows it, so a zoom opens no Start menu (`keyboard.rs`); held alone, the other computer hears of it only when it is let go. In a zoomed picture, dragging with the wheel pressed moves the picture. Windows reports a pinch as a wheel with Ctrl, and Tiptop's keyboard hook knows that nobody holds one (`Zooming.cs`). Nobody has tried a real touchpad yet. If it reports something else, that goes to the other computer as scrolling.
- Files can be picked in Controls, dropped on the picture or copied. Whole folders only by dropping. Received ones carry Windows' mark for downloads, so it asks before it starts a program among them.
- In a plain copy Windows Firewall asks once, the first time this PC is made openable. The package brings its own rule, for private networks.
- The wallpaper it shares is the copy Windows keeps, looked at every 30 seconds. It never opens the original, which may be on another computer. Windows offers its Start sign to programs in no documented way, so none is sent. Whether the taskbar is light or dark is sent, as chosen under Settings, Personalisation, Colours.
- The devices' pictures have black screens. On them goes the wallpaper that each computer really has, with the bar of its system (`bar-*.webp`), for a Windows PC the light or the dark one, as it says. A Mac without a wallpaper gets our copper one (`wall-mac.webp`). Any other screen stays dark. The engine asks the other computers by itself, but only while the window is in front and this PC isn't locked (`Front.cs`). Asking uses the PC's own key, never the one behind Windows Hello, and opens nothing. Nobody has seen this between two real computers yet.
- Signing in with Apple isn't there yet: outside Apple's own systems it needs a page on our server.
