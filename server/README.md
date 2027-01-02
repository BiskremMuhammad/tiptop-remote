# Account server

Keeps each account's signed list of devices, tells devices when something changed, and passes encrypted bytes between two devices that can't reach each other. It can't add a device, open one, or read a screen. The contract is [`ACCOUNT.md`](../packages/protocol/ACCOUNT.md).

One program, one SQLite file, one process.

## Try it

```bash
TIPTOP_HOST=127.0.0.1,localhost TIPTOP_DATABASE=/tmp/tiptop-test.db cargo run -p tiptop-server -- --test-provider
```

It listens on `http://127.0.0.1:8080`. With `--test-provider` anyone can sign in as anyone, so the server refuses to start with it on a public address, behind a proxy, or together with Google or Apple. To reach it from a phone, use the Mac's own address, in both places: `TIPTOP_HOST=192.168.1.20 TIPTOP_LISTEN=192.168.1.20:8080`.

To try accounts on your own Macs: `make server` on one Mac and leave it running, `make trial`, then copy `dist/Tiptop-mac-trial.zip` to each Mac and sign in there. With Google's client ids in `google.local.mk` (see the `Makefile`) that is real Google sign-in; without them it is a test account. The copy knows this Mac by its address, so build it again when that changes. Only for a network you trust.

`cargo test -p tiptop-server` runs a real server and talks to it over HTTP and WebSocket.

## Run it for real

**The server speaks plain HTTP. Put a proxy with TLS in front**, and let nothing else reach it. With Caddy that is the whole configuration:

```
api.example.com {
    reverse_proxy 127.0.0.1:8080
}
```

| Setting | |
|---|---|
| `TIPTOP_HOST` | Required. The name apps use, such as `api.example.com`, without a port. Signatures must name it. More than one: separate with commas |
| `TIPTOP_GOOGLE_CLIENT_IDS`, `TIPTOP_APPLE_CLIENT_IDS` | Whose ID tokens to accept, separated with commas. For an Apple app that is its bundle id. Google gives one id to each kind of app: "iOS" for Mac and iPhone, "Web application" for Android, "Desktop app" for Windows, all in the same Google project. At least one of the two |
| `TIPTOP_APPLE_SERVICES_ID` | Turns on Apple's sign-in in a browser, for Mac, Windows, Linux and Android. One Services ID, such as `com.example.app.web`, with `https://<host>/v1/apple/return` as its return URL at Apple. With more than one `TIPTOP_HOST`, Android comes back to the first. No secret key from Apple is needed. Don't repeat it in `TIPTOP_APPLE_CLIENT_IDS` |
| `TIPTOP_ANDROID_FINGERPRINTS` | SHA-256 fingerprints of the certificates that sign the Android app, `AB:CD:…`, separated with commas. The server then answers `/.well-known/assetlinks.json`, so that Android gives the way back from Apple to the app and not to the browser |
| `TIPTOP_NO_NEW_ACCOUNTS` | Set to `1` to refuse people who have no account here yet. Everyone else goes on as before: they sign in again, add devices and use their recovery code. Whoever deletes their account counts as new |
| `TIPTOP_WEEKLY_NOTE` | Set to `1` to take the weekly note, by which people who said yes tell how well Tiptop works for them: [`NOTE.md`](../packages/protocol/NOTE.md). Unless set, `/v1/note` doesn't exist. Turning it off deletes the sums of the running week |
| `TIPTOP_ADDRESS_KEY` | 32 random bytes in base64, from `openssl rand -base64 32`. With it, Apple and Google open the same account for the same confirmed Gmail address. It counts whether new accounts are taken or not; `THREATS.md` says what is left over. Without it, or with another one than the database was used with, everybody signs in as before, nothing is matched, and the log says so. Keep a copy somewhere else, never next to the database or its copies |
| `TIPTOP_PUSH_TEAM_ID`, `TIPTOP_PUSH_KEY_ID`, `TIPTOP_PUSH_KEY` | For notifications on iPhone and Mac when a new device asks to be added: the team's id, the key's id, and the key from Apple's `.p8` file in one line, without its first and last line. Take a key that is only for this app and only for production. Without one, or with a broken one, the server runs and nobody is notified, and the log says so. The app is always `com.biskremer.tiptop` |
| `TIPTOP_PUSH_SANDBOX_KEY_ID`, `TIPTOP_PUSH_SANDBOX_KEY` | The same for apps that Xcode installed. Without them such apps get no notifications |
| `TIPTOP_GOOGLE_PUSH_PROJECT`, `TIPTOP_GOOGLE_PUSH_ACCOUNT`, `TIPTOP_GOOGLE_PUSH_KEY_ID`, `TIPTOP_GOOGLE_PUSH_KEY` | The same for Android, through Firebase Cloud Messaging: the project's id, a service account of that project, and from its file the `private_key_id` and the `private_key` in one line, without its first and last one. Give the account only the right `cloudmessaging.messages.create`. Without them Android gets no notifications |
| `TIPTOP_BEHIND_PROXY` | Set to `1` behind a proxy, so that rate limits count callers and not the proxy. Never without one: callers could then invent their address |
| `TIPTOP_RELAY_GB_PER_DAY` | The most the relay passes on in a day, for everyone together. No limit unless set |
| `TIPTOP_LISTEN` | `127.0.0.1:8080` unless set |
| `TIPTOP_DATABASE` | `tiptop.db` unless set |

With Docker, from the root of the repository:

```bash
docker build -f server/Dockerfile -t tiptop-server .
docker run -d --restart unless-stopped -p 127.0.0.1:8080:8080 -v tiptop:/data \
  -e TIPTOP_HOST=api.example.com -e TIPTOP_BEHIND_PROXY=1 -e TIPTOP_APPLE_CLIENT_IDS=com.example.app tiptop-server
```

The relay can use a lot of traffic: a screen is some megabits per second. Each account gets at most 25 GB a day, and 20 megabits per second each way for everything it has open. Someone who deletes the account and starts again goes on with the same share. The count is only in memory, so a restart begins a new day.

`GET /v1/health` answers when the server and its database work. Our own server, with updates and backups, is in [`deploy`](deploy/README.md).

A proxy that passes on only `/v1/` needs one more address for Android. In nginx, with the port the server listens on:

```
location = /.well-known/assetlinks.json { proxy_pass http://127.0.0.1:8080; proxy_set_header Host $host; proxy_set_header X-Forwarded-For $remote_addr; }
```

Keep the proxy from logging bodies and query strings: pickup codes pass there.

## Back it up

```bash
tiptop-server --backup /somewhere/tiptop-2026-01-31.db
```

Run it with the server's `TIPTOP_DATABASE`. It is safe while the server runs; copying the file yourself is only safe while it is stopped. With Docker: `docker exec <container> /tiptop-server --backup /data/copy.db`.

Restore by putting the copy in place of `TIPTOP_DATABASE` with the server stopped. Use the newest one: devices remember every change they have seen, and a device that saw one the copy doesn't have can't change the list any more.

The file holds public keys, device names, each person's id at Apple or Google, and the name and picture they chose. It holds no private keys, no email addresses and no usable tokens. For devices that take notifications it holds Apple's or Google's address, which is of no use without our key from Apple or Google. Of a confirmed Gmail address it holds a fingerprint. Whoever has `TIPTOP_ADDRESS_KEY` too can try addresses against it.

If that key is lost: put a new one in the settings, run `tiptop-server --forget-addresses` with the server's `TIPTOP_DATABASE`, which clears all fingerprints, and start the server again with the new key straight away. If it starts with the old key in between, it takes that one again and refuses the new one. Every sign-in that belongs to an account stays, and an address is noted again when its account adds a device. A copy from before the change needs the same command after it was put back.
