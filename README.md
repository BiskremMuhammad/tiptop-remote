# Tiptop Remote

Tap a device, touch the sensor, you're in.

A small, open source remote desktop that does one job well: use your own devices from any of your other devices, with **a biometric check every single time you open one**.

> **Early development.** Nothing is released yet, and there is no public server. The security has not had an outside review yet, so don't expose it to the internet.

## What it will do

- Screen, mouse and keyboard, with key mapping (Alt as Command)
- Two-way clipboard and files
- Face ID, Touch ID, Windows Hello or fingerprint on every open, with your own PIN as fallback
- Help someone else with a one-time password that disappears when the session ends

And nothing else. No chat, no meetings, no dashboards.

## Roadmap

| | Milestone | Status |
|---|---|---|
| 1 | Mac to Mac | works, in use |
| 2 | Accounts and internet connections | works in tests, waits for a public server |
| 3 | iPhone and iPad (open other devices, are never controlled) | works in the simulator |
| 4 | Windows | builds and passes its tests, not tried on a real PC yet |
| 5 | Android (opens other devices, is never controlled) | works in the emulator |
| 6 | Files | works in tests on Mac, iPhone, iPad, Android and Windows |
| 7 | Helping someone with a one-time password | planned |
| 8 | Linux | planned |

## Try it on a Mac

Needs macOS 14 or later, Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

1. Copy `apps/mac/Config/Signing.example.xcconfig` to `Signing.local.xcconfig` and set your team ID, certificate and provisioning profile. The file says which.
2. `make run`

The other apps say in their own README how to build them: [`apps/ios`](apps/ios/README.md), [`apps/android`](apps/android/README.md), [`apps/windows`](apps/windows/README.md).

`make test` runs the tests. The wire format is in [`packages/protocol/PROTOCOL.md`](packages/protocol/PROTOCOL.md).

## Security

Please report problems privately. See [SECURITY.md](SECURITY.md).

## Licence

Code: [Apache 2.0](LICENSE). The licence does not cover the Tiptop Remote name or logo.
