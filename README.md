<img src="design/icon/icon-1024.png" width="112" alt="">

# Tiptop Remote

**Your desktops at your fingertips**

A small, open source remote desktop that does one job well: use your computers from any of your other devices, with **a biometric check every single time you open one**.

[Website](https://tiptop.biskremer.com) · [Download for Mac](https://tiptop.biskremer.com/mac) · [Support](https://tiptop.biskremer.com/support) · [Privacy](https://tiptop.biskremer.com/privacy)

## Get it

| | Status | Needs |
|---|---|---|
| Mac | [Download](https://tiptop.biskremer.com/mac) | macOS 14 or later |
| Windows | Soon | Windows 11, version 24H2 or later |
| iPhone and iPad | Soon. Opens your computers, is never controlled | iOS or iPadOS 17 or later |
| Android | Soon. Opens your computers, is never controlled | Android 9 or later |

This is the first version. It has not had an outside security review yet. What it protects and what it doesn't is in [the threat model](packages/protocol/THREATS.md).

## What it does

- Screen, mouse and keyboard, with key mapping (Alt as Command)
- Two-way clipboard and files
- Face ID, Touch ID, Windows Hello or fingerprint on every open, with your own PIN as fallback
- On the same network without an account, or from anywhere with Google or Apple sign-in

Planned: helping someone else with a one-time password that disappears when the session ends, and Linux.

And nothing else. No chat, no meetings.

## Build it yourself

The Mac app needs Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

1. Copy `apps/mac/Config/Signing.example.xcconfig` to `Signing.local.xcconfig` and set your team ID, certificate and provisioning profile. The file says which.
2. `make run`

The other apps say in their own README how to build them: [`apps/ios`](apps/ios/README.md), [`apps/android`](apps/android/README.md), [`apps/windows`](apps/windows/README.md).

`make test` runs the tests. The wire format is in [`packages/protocol/PROTOCOL.md`](packages/protocol/PROTOCOL.md).

## Security

Please report problems privately. See [SECURITY.md](SECURITY.md).

## Licence

Code: [Apache 2.0](LICENSE). The licence does not cover the Tiptop Remote name or logo.
