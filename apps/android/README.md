# Android app

Opens other devices with your fingerprint, face or device PIN, on phones and tablets with Android 9 or later. It is never controlled. Kotlin and Compose on top of `packages/engine`: network and security come only from there.

```bash
make android            # from the repo root: builds the engine, its Kotlin side and the debug app
cd apps/android
./gradlew test lint     # no device needed
./gradlew connectedDebugAndroidTest   # keys, storage and finding, on a device with a screen lock
adb shell am start -S -n com.biskremer.tiptop/.MainActivity --es demo 1   # every screen without another computer, see Demo.kt
```

It needs Rust from rustup, which gets the version in `rust-toolchain.toml` by itself, a JDK 17, and the Android SDK with the versions in `app/build.gradle.kts`. The device pictures come from `apps/mac/Resources/Devices` and the version from `apps/mac/project.yml`, so neither has a copy here. Build products go to `~/Library/Caches/Tiptop/android`.

In `gradle.properties` or with `-P`: `tiptop.server` is the account server's address, `tiptop.google.client` the web client id for Google sign-in (the same Google project also needs an "Android" client with this package name and the SHA-1 of the signing key), `tiptop.apple=YES` adds Apple, `tiptop.build` the `versionCode`. `tiptop.firebase.app`, `.key`, `.project` and `.number` are the four values of the Firebase project for notifications; without them the app has none. `make android-release` stops when one is missing or has the wrong shape, and `make android-values` only looks.

Apple asks in the person's own browser. Its answer goes to our server, whose page leads back to `https://<server>/v1/apple/app`. Android gives that address to the app only when the server has `TIPTOP_APPLE_SERVICES_ID` and, in `TIPTOP_ANDROID_FINGERPRINTS`, the SHA-256 of the key that signed this copy. To see what Android thinks: `adb shell pm get-app-links com.biskremer.tiptop`.

`make android-trial` builds a copy for your own phone that signs in to this Mac's `make server`, with the web client id from `google.local.mk`.

`make android-release SERVER=https://…` builds the copy for people, only from `main` as it is at GitHub: no demo, smaller, and not signed. With `ANDROID_APPLE=YES` it has Apple too. `make android-sign KEY=<file>` signs it with the owner's key and asks for the password itself. The copy gets its name, `dist/Tiptop-android.apk`, only when it really was our key. A debug build, another app or a copy without its own build number is refused before the key is used. The same build also makes the bundle for Google Play, and `make android-sign-bundle KEY=<file>` signs and checks that one in the same way, as `dist/Tiptop-android.aab`. The key and its password are never in this repo, in Gradle or in a setting. A copy from Google Play will have Google's signature, so Android sees it as another app.

## Where things are

| Path | What |
|---|---|
| `ViewerService.kt` | Which computers there are, and opening one |
| `WeeklyReport.kt` | The weekly report: the question, counting, and when it goes, by `packages/protocol/NOTE.md`. What is in it is in `WeeklyNote.kt`, and the engine sends it |
| `RealWallpapers.kt` | What is on the screens of the computers in their pictures, and the switches for it. The engine fetches the wallpapers, keeps them and draws them |
| `security/` | The two Keystore keys, the system's prompt, sealed storage, and the app's lock: its rules in `AppLock.kt`, carried out by `LockKeeper.kt` |
| `screen/` | The open computer: decoder, touch, keyboard, clipboard, files |
| `ui/` | What you see. No Material: the look is the Mac app's |
| `account/` | What the account screens need, and signing in with Apple and Google |
| `src/debug` | The demo. The release build has an empty one |

## Keep these true

- `ViewerKey` asks for every signature, with no time window. On Android 9 and 10 the chip can't take the device PIN for this, so there it is the fingerprint or the app's PIN.
- Any app can send the link that ends Apple's sign-in. `AppleInBrowser` ignores every one without the random value of the sign-in that waits, also a no, and goes on waiting.
- `WeeklyReport` only hears about an opening. Nothing waits for it, and a fault in it ends in it, without a line in the log. There is one for the whole app, it sends nothing while the app is away, and debug copies never send.
- `PinField` is not a text field, so nothing can pre-fill it.
- When the app leaves the screen, the open computer closes. Android's list of files is another app, so picking files closes it too: coming back asks for the fingerprint again, and then sends them.
- `EngineComputer` takes a picture only when the decoder has room. Don't add a queue.
- The engine writes received files straight into Downloads. Up to Android 10 that needs a permission, asked for at the first save.
- The app itself is locked too, exactly when it closes the open computer. Coming back asks for the fingerprint, face, screen lock or our PIN. That never answers the question for opening a computer.
- Some versions ask for the screen lock on a page of its own, and its yes can arrive before the app is visible. That one yes is kept for 3 seconds. Every other yes in the background does nothing. When its answer never comes, a button shows after 3 seconds, and a tap starts a new question.
- Other computers are asked for their wallpaper only while the app is in front and unlocked: `LockKeeper.used`. While a computer is open nobody is asked, so every `Session` needs its `leave()`.
- Nobody is asked, and the switches don't show, unless the pictures in `apps/mac/Resources/Devices` have black screens: `DeviceArt.hasScreens`.
- After the pictures change, run `design/devices/edges.py` for `edges.txt`. The shadow comes from `floor.json` beside the pictures: its middle is 0.02 under the computer's lower edge at each step of the turn, or at 0.895 without the list.
- The lock is a window of its own (`ui/LockWindow.kt`) over everything, and nothing of the app is made before it is there. What needs the owner waits for `untilUnlocked`.
- `FLAG_SECURE` is on while a remote picture, a code or a PIN shows, and while the app is locked. Up to Android 12 it is always on, because only that keeps the app out of the list of recent apps.
- A swipe up covers the app before it gets smaller. Android 10 only says so once the finger lets go, so until then the app can still be seen there.
