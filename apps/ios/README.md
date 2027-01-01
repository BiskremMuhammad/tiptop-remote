# iPhone and iPad app

Opens your computers with Face ID or Touch ID; never controlled itself. SwiftUI on `packages/RemoteKit` and `apps/apple`, iOS 17 and later.

- `project.yml` makes the Xcode project: `xcodegen generate`. The device pictures come from `apps/mac/Resources/Devices`.
- Signing and the account server go in `Config/*.local.xcconfig`, which git ignores, as on the Mac.
- `Sources/RemoteScreenView.swift` is the remote screen: touches, mouse and keyboard to messages. `Viewport.swift` in RemoteKit is zoom and position.
- Going to the background locks the app. Coming back asks for Face ID, our PIN or the passcode, and opening a computer asks again. A computer that was open stays connected behind the lock for at most 25 seconds: nothing is shown, typed or copied meanwhile. Face ID or the passcode in time brings it back, our PIN doesn't, and otherwise it closes. The rules are in RemoteKit's `AppLock` and `BehindLock`, the window that covers everything is `LockKeeper.swift`, its look `LockPage.swift`. In the app switcher only the icon shows.
- The keys are files in the app's own folder, not in the keychain as on the Mac. No other app can read them there, they stay out of backups, and they go when the app is deleted. Things in the keychain would stay. The lists of devices are plain files there for the same reason.
- The clipboard is only read when the person pastes (⌘V or the paste button), because iOS asks otherwise.

## For TestFlight and the App Store

`make testflight SERVER=…` builds the app from `main`, signs it for the store and checks the finished package. Notifications have to be in it (`TIPTOP_PUSH = YES`). It sends nothing. `make testflight-upload SERVER=…` sends the same build, signed once more by Xcode, and asks first. That one build serves TestFlight and the App Store: people outside the team get it only when somebody chooses that in App Store Connect. The build number comes from App Store Connect.

## Seeing it in the simulator

Debug builds take these from the environment (in `xcrun simctl launch`, put `SIMCTL_CHILD_` in front):

| | |
|---|---|
| `TIPTOP_DEMO=1` | three pretend computers with software keys; `pin` goes straight to the PIN (246810); `empty` has none |
| `TIPTOP_ANNOUNCED=<name>` | with the demo: the new computer announces itself under this name, so the card with the code shows both |
| `TIPTOP_ACCOUNT=signin` | an account screen: `signin`, `waiting`, `code`, `request`, `approve`, `recovery`, `devices` |
| `TIPTOP_NOTICES=ask` | with an account screen: what notifications show: `ask`, `allowed`, `refused`, and after a tap `moment`, `nothing`, `offline`. `system` asks the system and takes real ones from `xcrun simctl push` |
| `TIPTOP_LOCK=cancel` | locks the demo too, which it otherwise isn't. How the owner answers: `yes`, `cancel`, `error`, `nopasscode`, or `real` to ask the system |
| `TIPTOP_STAYS=3` | with `TIPTOP_LOCK`: an open computer stays connected behind the lock for 3 seconds instead of 25 |
| `TIPTOP_WALLPAPERS=1` | with the demo: a Mac and a Windows PC that send their wallpapers. Nothing shows without pictures with black screens |
| `TIPTOP_DEVICES=<folder>` | takes the pictures of the devices from there, to try new ones |
| `TIPTOP_COPY=name` | the real app with software keys, for accounts with a development server in `TIPTOP_SERVER` |

`UITests` opens the demo, types the PIN and checks that leaving the app closes the computer.
