# Tiptop Remote

Tap a device, touch the sensor, you're in.

A small, open source remote desktop that does one job well: use your own devices from any of your other devices, with **a biometric check every single time you open one**.

> **Early development.** Today there is a working Mac-to-Mac version for the same network. The security design has not had an outside review yet, so don't expose it to the internet. The code still uses its old working name, RemoteDesk.

## What it will do

- Screen, mouse and keyboard, with key mapping (Alt as Command)
- Two-way clipboard and files
- Face ID, Touch ID, Windows Hello or fingerprint on every open, with your own PIN as fallback
- Help someone else with a one-time password that disappears when the session ends

And nothing else. No chat, no meetings, no dashboards.

## Roadmap

| | Milestone | Status |
|---|---|---|
| 0 | Foundations | in progress |
| 1 | Mac to Mac | working prototype |
| 2 | Accounts, internet connections, helping others | planned |
| 3 | iPhone (opens other devices, is never controlled) | planned |
| 4 | Windows | planned |
| 5 | Android | planned |
| 6 | Linux | planned |

## Try it on a Mac

Needs macOS 14 or later, Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

1. Copy `apps/mac/Config/Signing.example.xcconfig` to `Signing.local.xcconfig` and set your team ID.
2. `make run`

`make test` runs the tests. The wire format is in [`packages/protocol/PROTOCOL.md`](packages/protocol/PROTOCOL.md).

## Security

Please report problems privately. See [SECURITY.md](SECURITY.md).

## Licence

Code: [Apache 2.0](LICENSE). The licence does not cover the Tiptop Remote name or logo.
