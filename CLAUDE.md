# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

Monorepo for Tiptop Remote (code still uses the old working name, RemoteDesk). In the owner's workspace, `../CLAUDE.md` holds the owner's rules and wins over everything here, and `../TIPTOP_PLAN.md` holds the plan.

## Commands

```bash
make test      # RemoteKit tests: security, video round trip, protocol vectors. No permissions needed.
make mac       # generate the Xcode project and build the Mac app
make run       # build and open it
make install   # build and copy to ~/Applications
make package   # dist/RemoteDesk-mac.zip, to copy to another Mac
cd packages/RemoteKit && swift test --scratch-path ~/Library/Caches/RemoteDesk/swiftpm --filter AuthenticationTests
```

- First time: copy `apps/mac/Config/Signing.example.xcconfig` to `Signing.local.xcconfig` and set your team. Keep the same team: macOS ties the screen and control permissions to the signature.
- The `.xcodeproj` is generated from `apps/mac/project.yml`. Edit the yml, never the project.
- Build products go to `~/Library/Caches/RemoteDesk`, not here: this folder is under Desktop, and iCloud sync breaks code signing.
- `make mac` may print "failed with exit code 0 but produced no further output". It is Xcode noise; trust make's exit status.
- Logs: `log stream --predicate 'subsystem == "app.remotedesk.mac"'`

## Layout

| Path | What |
|---|---|
| `packages/protocol` | `PROTOCOL.md` and test vectors. The contract between platforms; change it first. |
| `packages/RemoteKit` | Swift package shared by Mac and iPhone: encrypted channel, authentication, keys, video, key codes. |
| `apps/mac` | One app that opens other devices and can be opened. |
| `apps/windows`, `apps/ios`, `apps/android` | Not started. Each README says what goes there. |

## How opening a device works

`ViewerService` → `ViewerAuthenticator` ⇄ `HostAuthenticator` ← `HostService`, over a `SecureChannel`.

1. `SecureChannel` gives an encrypted pipe to an unknown party.
2. The host proves its identity. The viewer checks it against the stored key *before* asking for Touch ID.
3. The viewer signs this connection's transcript with an `EnclaveKey(.userPresence)`. The Secure Enclave shows the prompt.
4. Only when the host verifies that does `HostAuthenticator.authenticate` return, and only then does `HostSession` start capturing.

Keep these true:

- `HostAuthenticator.authenticate` is the only way to a `HostSession`.
- `EnclaveKey.sign` makes a new `LAContext` every time. Reusing one would skip the prompt.
- Every signature has its own purpose label (`Proof`) and covers the transcript.
- Everything received is hostile until step 4, and still bounded after it.

`VideoSender` keeps at most three unconfirmed frames and only the newest picture. A slow network costs frame rate, not delay. Don't add a queue.
