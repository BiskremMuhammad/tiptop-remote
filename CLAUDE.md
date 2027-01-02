# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

Monorepo for Tiptop Remote.

## Commands

```bash
make test      # RemoteKit tests: security, video round trip, protocol vectors. No permissions needed.
make server    # a development account server for this network; make test-accounts tests the apps' account code against one
make trial     # dist/Tiptop-mac-trial.zip: a copy that signs in to this Mac's make server, for trying accounts at home
make android-trial   # the same for your own Android phone or tablet: dist/Tiptop-android-trial.apk
make mac       # generate the Xcode project and build the Mac app
make run       # build and open it
make demo      # the real app with pretend computers, to see every screen on one Mac (DEMO=pin for the PIN; it is 246810)
make ios       # check that the iPhone and iPad app builds, unsigned
make android   # build the Android app; apps/android/README.md says what it needs. Windows is built on GitHub, see apps/windows/README.md
cargo test --workspace   # server, account list and engine
make install   # build and copy to ~/Applications
make test-keychain   # move keys and lists of its own into the real keychain, signed like the app. Run it before a changed key storage or signature meets real keys
make package   # dist/Tiptop-mac.zip, to copy to another Mac. Not scanned by Apple
make release   # dist/Tiptop-mac-release.zip, for people: Developer ID, scanned by Apple, opens without a warning. Only from main as it is at GitHub
make test-updates # a changed, foreign or older Mac update is refused. Run it after changing Updates.swift or Sparkle
make test-closing # closing the window closes the open computer, and opening it again asks. Run it after changing MainView.swift or ViewerService.swift
make feed      # after make release: what brings it to every Mac. Uploads nothing; read VERSIONING.md
make version   # stamp today's date as the version, only for a Mac release by hand. A merge ships no app: "How we ship" in VERSIONING.md. A changed server goes live by itself after a merge, so that merge needs the owner's yes before it
cd packages/RemoteKit && swift test --scratch-path ~/Library/Caches/Tiptop/swiftpm --filter AuthenticationTests
```

- First time: copy `apps/mac/Config/Signing.example.xcconfig` to `Signing.local.xcconfig` and set your team, certificate and provisioning profile. `make mac` and everything built on it need the profile, because the app's place in the keychain does. `make test`, `make demo` and `make ios` don't. Keep the same team: macOS ties the keys, and the screen and control permissions, to the signature.
- Debug copies are a device of their own: their keys are software keys (`SoftwareChip`) in files in `~/Library/Application Support/Tiptop Debug` and never touch the real app's keys.
- The `.xcodeproj` is generated from `apps/mac/project.yml`. Edit the yml, never the project.
- An update quits the Mac app. `AppModel.isBusy` says when that would cut somebody off: whatever is new and mustn't be interrupted goes in there.
- Build products go to `~/Library/Caches/Tiptop`, not here: this folder is under Desktop, and iCloud sync breaks code signing.
- `make mac` may print "failed with exit code 0 but produced no further output". It is Xcode noise; trust make's exit status.
- Logs: `log stream --predicate 'subsystem == "com.biskremer.tiptop"'`

## Layout

| Path | What |
|---|---|
| `packages/protocol` | `PROTOCOL.md` and test vectors. The contract between platforms; change it first. |
| `packages/RemoteKit` | Swift package shared by Mac and iPhone: encrypted channel, authentication, keys, video, key codes. |
| `packages/account` | Rust: the signed list of an account's devices. The server and the engine use it; RemoteKit has the same in Swift. |
| `packages/engine` | Rust: what RemoteKit does, for Android (Kotlin) and Windows (C#). Same protocol, same rules, same test vectors. |
| `server` | Rust: the account server and the relay. It is not trusted: it can't add a device or read what passes. |
| `design/devices` | `render.py` (Blender) makes the 75 device styles, `pack.py` turns them into `apps/mac/Resources/Devices`, `bars.py` draws the docks and taskbars on their screens. |
| `design/other-computer` | The globe in front of a PC, for "Another computer": `render.py` and `pack.py` make the pictures, `still.mjs` the one that stands still, `globe.js` shows how it moves. All apps use these files. |
| `design/second-pointer` | The pointer that comes to your own computer, for "Let someone connect": `render.py` and `pack.py` make the pictures, `pointer.js` shows how it moves, `index.html` tries it in front of every computer. All apps use these files. |
| `design/icon` | The app icon. `icon-small.svg` is for 64 px and below. |
| `apps/apple` | Swift the Mac and iPhone apps share: looks, theme, account screens, settings rows, finding and opening devices, the open session. |
| `apps/mac` | One app that opens other devices and can be opened. |
| `apps/ios` | iPhone and iPad. Opens other devices, is never controlled. Its README says how to see it in the simulator. |
| `apps/android` | Opens other devices from Android phones and tablets. Kotlin on top of `packages/engine`. |
| `apps/windows` | The Windows app: C# and WinUI 3. Its Rust part is `packages/engine/src/windows`. |

## How opening a device works

`ViewerService` → `ViewerAuthenticator` ⇄ `HostAuthenticator` ← `HostService`, over a `SecureChannel`.

1. `SecureChannel` gives an encrypted pipe to an unknown party.
2. The host proves its identity. The viewer checks it against the stored key *before* asking for Touch ID.
3. The viewer signs this connection's transcript with an `EnclaveKey(.userPresence)`. The Secure Enclave shows the prompt.
4. Only when the host verifies that does `HostAuthenticator.authenticate` return, and only then does `HostSession` start capturing.

The fallback: when the prompt is dismissed, `ViewerAuthenticator` asks for the owner's PIN (`PINStore`, `PINRecord`). `PINField` is not a text field, so nothing can pre-fill it. Read "The PIN" in `PROTOCOL.md` before touching this.

Keep these true:

- **Never give the real Secure Enclave damaged, shortened, foreign or made-up key data**, not in a test, a script or a copy started by hand: it has crashed a whole Mac, twice. Use `PretendChip`. Tests reach the real one only through `FreshKeysOnly`.
- `HostAuthenticator.authenticate` is the only way to a `HostSession`.
- `EnclaveKey.sign` makes a new `LAContext` every time. Reusing one would skip the prompt.
- The real Mac app keeps its keys in the keychain (`KeychainStorage`) and never writes one to a file. When the keychain fails, the app doesn't start; it never uses files instead. Key files and lists that were there before its first start are ignored, whoever put them there. A key that was there and is gone is an error, never a reason to make a new one: the owner's other devices would no longer know this Mac.
- What decides who is trusted is read and written through `Lists`, never as a file directly. On the Mac a list that doesn't fit its fingerprint in the keychain is refused; it never turns into an empty one without the owner. A new list goes into `ListName.all`.
- The biometric prompt always comes first. The PIN is asked every time, needs the trusted device's key too, and turns off after 5 wrong tries.
- A PIN record is only sent or accepted next to a biometric signature.
- A wallpaper visit (`WallpaperVisit.swift`) ends inside `HostAuthenticator.authenticate` and never becomes a session. The device that asks uses its device key, never the one that asks for a fingerprint.
- On a phone the app itself is locked too (`AppLock`), each time it is left. That lock never answers the question for opening a computer. On iPhone and iPad, one that was open when the app was left comes back with Face ID, Touch ID or the passcode within 25 seconds (`BehindLock`), never with our PIN.
- Every signature has its own purpose label (`Proof`) and covers the transcript.
- Everything received is hostile until step 4, and still bounded after it.

`VideoSender` keeps at most three unconfirmed frames and only the newest picture. A slow network costs frame rate, not delay. Don't add a queue.
