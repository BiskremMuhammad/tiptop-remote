# Tiptop accounts, version 1

How devices on one account find and trust each other without pairing. `PROTOCOL.md` still decides how a device is opened: a biometric, or the PIN if the computer has one, every time. An account never opens anything by itself.

**The server is not trusted.** It stores the list of devices and passes messages. It must not be able to add a device, open one, or read a screen. If a rule here seems to depend on the server being honest, that is a bug.

Same conventions as `PROTOCOL.md`: `|` joins bytes, labels are UTF-8 with no terminator, integers are big endian, keys are P-256 X9.63 (65 bytes), signatures are ECDSA over SHA-256 as raw `r|s` (64 bytes), bytes in JSON are standard base64, ids are lowercase hex. `vectors/account-v1.json` pins the formats.

## One strict form

JSON readers differ in what they forgive. An entry that one device takes and another refuses would freeze the account for good, and a device can write one with nothing but its unattended key. So the body of an entry and a device record must have exactly this form, checked on the bytes, the same way everywhere, before any JSON reader sees them:

- valid UTF-8, one object, nothing before or after it, and no spaces or line breaks outside text
- field names are letters `A–Z a–z` only, without escapes, and each is used once
- a value is text, a whole number of at most 18 digits (never `-0`), `true`, `false` or `null`. Never a list or an object
- text has no raw control characters, only the escapes of JSON, and no `\u` escape from `D800` to `DFFF`
- base64 is written the one right way: padded, with no stray bits at the end

`flat.rs` and `FlatJSON.swift` do this. Refuse anything else.

## A device

Each device has the two keys from `PROTOCOL.md`: a **viewer key**, which needs a biometric or the device's passcode for every signature, and a **device key**, which signs unattended. A computer's device key is also its host key.

A **device record** is JSON, at most 1 KiB: `viewerKey`, `deviceKey`, `name` (at most 48 Unicode scalars), `platform` (`mac`, `windows`, `linux`, `ios`, `android`), optional `look` (at most 24). It is passed around as the exact bytes its device wrote and is never re-encoded.

A **device id** is the first 16 bytes of SHA-256(device key): the same id computers advertise on the local network.

## The device list

An append-only log. Every device keeps its own verified copy and works out the list from it.

An **entry** is `body` (JSON bytes), `signer` (public key) and `signature` over `"tiptop account v1"` `|` body. An entry's **hash** is SHA-256(`"tiptop entry v1"` `|` body).

| Body field | |
|---|---|
| `version` | 1 |
| `account` | account id, 16 bytes in hex |
| `sequence` | 0 for the first entry, then one more each time |
| `previous` | hash of the entry before; 32 zero bytes for the first |
| `time` | milliseconds since 1970. For showing only; nothing depends on it |
| `action` | see below |
| `device` | device record bytes, for `start`, `add`, `recover` |
| `deviceId` | for `remove` |
| `recoveryKey` | public key, for `start`, `recovery`, `recover` |

| Action | Who must sign | Effect |
|---|---|---|
| `start` | the new device's own viewer key. Only as entry 0 | first device and first recovery key |
| `add` | viewer key of a device on the list | adds a device |
| `remove` | viewer key of a device on the list, or the removed device's own device key | removes it. It can come back only through a new `add` |
| `recovery` | viewer key of a device on the list | replaces the recovery key |
| `recover` | the current recovery key | the new device becomes the only one, with a new recovery key |

Refuse an entry, and everything after it, when:

- it isn't in the strict form, or `version`, `account`, `sequence` or `previous` is not exactly as expected, or the signature or signer is wrong
- a new record breaks a rule from "A device", or its `platform` is unknown, or its two keys are the same, or either is already on the list in either role
- a new `recoveryKey` is the current one
- a body is over 4 KiB, or there would be more than 32 devices
- a field the action needs is missing, or can't be read. Ignore unknown fields
- the action is unknown. Never skip one: ask the user to update instead

The list may become empty. Then only `recover` can follow.

A device never replaces entries it has already verified. A different history for the same account is an attack or a reset, and is refused. An entry that takes this device off ends the account on it, even when a later one adds it again: to come back it has to ask.

What a device does with the list: every other device's viewer key may ask to open this one, and every other computer's device key is a known host. Removing a device ends its open sessions at once, whichever side opened them, even when the change can't be saved.

A device that is `active` for the server but holds no list itself lost its copy, or never heard that its entry arrived. When it is the only device on that list, it asks `GET /signins` before anything else. It takes the list over only when the sign-in it came with made the account, or when the list's recovery key belongs to a code that was made on this device and that nobody said they saved. The list has to be valid and to have the viewer key that the device has now. It trusts nobody, but the device signs a new recovery key on top of it first: whoever knows the key of a list can replace it, and the server may have made this list up. Otherwise it signs nothing and asks nobody. The list stays as it is, and the app asks for the recovery code. It offers "Start your own" too when the server answered and this sign-in didn't make the account. Without an answer it does nothing either: the sign-in fails and can be tried again, because a lost answer says nothing about whose account it is. A server that doesn't know the question (`404`) counts as a no, but then the app doesn't offer "Start your own". A list whose recovery code was made on this device, and that nobody said they saved, is taken over without that answer. "Ask again" follows the same rule.

When others are on the list, or it can't be believed, the device removes itself with its device key and asks to be added like a new one. It signs that removal right on top of the list it read, so that the server answers `409` when anything changed: the others may have left meanwhile, and an empty list would lock the owner out. Only when it can't believe the list, it signs on top of `GET /head`. (Before there is a version 2 of the list: a list that needs an update must not count as one that can't be believed. The device then leaves nothing and tells its owner to update.)

A device whose viewer key was made anew, for example because Windows Hello was set up again, is still listed with the old one. It counts itself as not on the account, also with a list of its own, and says so. Nothing replaces a key on the list: after a sign-in it removes itself and asks to be added, as above. When it is the only device on the list, it leaves the list as it is and asks for the recovery code, because nobody could add it.

Signing out takes a device off the list, but never the last one, because nothing could open the account again. Before each try the device reads the newest list, and when it is the only one left, it stops and stays, and its owner chooses whether to delete the account.

**Known limit:** the server can hide new entries, so a removed device stays trusted by a device that hasn't heard yet. To open anything it needs its owner's biometric or, on a computer that has one, the PIN, which whoever took the device over can work out (`PROTOCOL.md`). When the app can't reach the server, it says so, and when the list was last checked.

## Adding a device

Signing in with Apple or Google proves the account. It doesn't add the device: one already on the list must approve it. This is the second factor.

Both devices show a six-digit code, made the same way as the pairing code, so that the server can't put itself in the middle.

1. New device: `commit` = SHA-256(`"tiptop join commit v1"` `|` nonce (32) `|` SHA-256(record)).
2. Approving device, only once its user has chosen to look at the request: `answer` = its own nonce (32) and `head`, the hash of the last entry it has verified.
3. New device: reveals nonce and record. The approving device checks them against `commit`.
4. Both show `code` = the first 8 bytes of SHA-256(`"tiptop join code v1"` `|` account id (16) `|` commit `|` answer nonce `|` head `|` new nonce `|` SHA-256(record)) as an integer, mod 1,000,000, as six digits.
5. The approving device's user says the codes match, and it signs `add` with its viewer key (biometric). The comparing is done by the apps. The list itself proves only the signature.
6. The new device's user says the codes match, and the new device makes sure it is its owner (biometric, a signature that stays there): every device on the account will be able to open it. **Both** answers are needed: without this one, a dishonest server could hand the new device a made-up list.
7. The new device accepts the log only if it holds an entry whose hash is `head`, a later one that adds exactly its own record, and nothing after that which removes it or is a `recover`.

One join has one answer. A join lasts 10 minutes, and can be read until then even when it was declined or the device was added. Either side can decline.

## Recovery

For when every device is lost. The code is 25 characters from `0123456789ABCDEFGHJKMNPQRSTVWXYZ` (125 bits), shown once as five groups of five. When typed, ignore case, spaces and dashes, and read `O` as `0`, `I` and `L` as `1`.

The recovery key is the first valid P-256 private key from HKDF-SHA256(input = the 25 characters, no salt, info = `"tiptop recovery key v1"` `|` counter u8, 32 bytes), with the counter starting at 0.

The device signs `recover` on top of `GET /head`, then reads the list, and accepts it only if it is valid and ends with its own entry.

Before that it asks for a new token. If the server then says that it is `active`, another device has added it meanwhile, and nobody on a list can recover it. It takes a list of only itself when the list's recovery key is that of the typed code, or of a code made on this device that nobody said they saved. That is compared before the biometric is asked. Otherwise it compares the list's recovery key with that of the typed code, stops there if they differ, and removes itself first, as after a sign-in. If the server refuses `recover` with `400`, the device asks for its standing once more before it says that the code is wrong.

A "no" or the end of its 10 minutes ends only the request to be added, never the wait: the code still works. However it ended, by a "no" on either side or by the time, the other device may have added this one already. So the new device declines the request, unless it has ended there too, and asks for `/entries`. `403 notOnList` means that it isn't on the list. If it is, it takes itself off with a `remove` signed by its own device key, and nobody else. When it is the only one left on the list, it leaves the list as it is and stops trying: nobody else is there. Without a clear answer it tries again, and until then it must not say that it isn't added. It looks once more whenever the server says that something changed. Asking again makes a new request, without a new sign-in. During a recovery no answer to that request counts, neither a "no" nor an approval. Leaving always ends both.

Recovering needs a sign-in **and** the code. It removes every other device and makes a new code. Neither the code nor its private key is ever stored or sent.

A new code counts as soon as its entry is saved, even when the answer never comes back. So the app keeps a code in memory until the list says which one counts, shows it then, and remembers the public key of a code that nobody said they saved, to offer a new one.

## Name, picture and device names

One small JSON document for the account, the same on all its devices: `name` (at most 48 Unicode scalars), `photo` (a JPEG, at most 64 KiB) and `devices` (device id to the name the owner gave it, at most 48 scalars). At most 128 KiB in all. A device that isn't in `devices` goes by the name in its record.

It is **for showing only**. It isn't signed, so the server could change it, and nothing may depend on it: read it as hostile, clean every name like a device name, and where it matters which device is meant, such as before removing one, show the name in its record too.

Each change makes a new `version`. To change something, make the change on top of the newest one and send all of it. On `409` another device was quicker: get that one and make the change again. A version may go down when the server was restored from a copy, so take whichever the server has.

An account without one gets its first from the sign-in: the name, and Google's picture made small again on the device.

## Server

HTTPS, JSON, under `/v1`. Errors are `{"error": "<code>"}`. `401` always means the token or the sign-in (only `401 signIn` as the answer to `POST /token` means that this device is no longer on the account; any other refusal, such as one from a proxy, must not make it forget anything), `400` a request that breaks a rule, `403` not in this `state`, `409` something else came first, `429` too many tries. `400 nonce` means an old or used challenge: get a new one. A reply with nothing to say is `{}`. `host` in the signatures below is the server's name as the app knows it, without a port, such as `api.example.com`, so that a signature made for one server is useless at another. `state` is `new` (no log yet), `pending` (not on the list, or not any more) or `active`.

**A refusal that an app doesn't know** changes nothing on the device. The account, the list and the keys stay, and opening on the same network goes on. The app says only that the server had a problem. By itself it tries again more and more slowly, up to about once a minute. A try that a hint or the person asked for in between doesn't make that wait longer when it is refused too. New refusals are always `403` with a code of their own, because every other status, and every known code, already means something to apps that are out. `/token` and `/live` never use one for a device on the list: it has to go on hearing that another device was removed. Where an app looks for news, the server goes on answering such a device: `GET` of `/entries`, `/head`, `/devices` and `/profile` as always, never shortened or emptied, and `/joins` at most with an empty list. It also goes on taking an entry that removes a device.

**Which version asks:** `POST /signin` and `POST /token` carry `Tiptop-App: <platform> <version> <build>`, such as `android 0.26.1229 1061`. `platform` is the one in the device record, `version` has only digits and dots, at most 20 characters, and `build` is `0` where the app has none. Without such a version there is no header. It says nothing about the device or its system, and goes to this server only, never to Apple, Google or anyone else. The server neither reads, stores nor logs it today. A missing, unknown or malformed one counts as unknown and is never a reason to refuse. An app can write anything there, so it is never a protection.

| | Who | |
|---|---|---|
| `POST /challenge` | anyone | returns `nonce` (32 bytes), good once, for 10 minutes |
| `POST /signin` | anyone | `provider`, `idToken`, `nonce`, `device` (record), `signature` by the device key over `"tiptop signin v1"` `\|` host `\|` 0 `\|` nonce `\|` record. The ID token's `nonce` claim must be the base64 nonce. Optional: `insteadOf`, see "Not your account?". Returns `account`, `deviceId`, `state`, `token`, and `canStartOwn: true` when `insteadOf` would work. `403 noNewAccounts` when the person has no account here and the server takes no new ones: trying again doesn't help. Never for someone who has one. See "One account, by Apple and by Google" |
| `POST /apple/return` | the browser, sent by Apple | a form of at most 16 KB with `state`, `id_token` and perhaps `user`. Leads the browser back to the app. See "Signing in with Apple in a browser" |
| `POST /apple/collect` | anyone | `code` (from the address), `secret` (32 bytes). Returns `idToken` and, only if Apple told it, `name`. `401 signIn` when there is nothing for this code, or the secret is wrong. Once: any try with the right code uses it up |
| `POST /token` | known device | `deviceId`, `nonce`, `signature` by the device key over `"tiptop token v1"` `\|` host `\|` 0 `\|` nonce. Returns `state`, `token` |
| `GET /entries?after=n` | active | `entries` with `sequence` above `n`, from the first without `after`. They come in pages of about 64 KiB: ask again until one is empty |
| `GET /head` | anyone signed in | `sequence` of the next entry and `previous`, the hash of the last. Enough to sign `recover` without reading the list |
| `POST /entries` | active, or anyone signed in for `start` and `recover` | one entry. The server checks it by the same rules; the error is the `reason` in the vectors. `409` when it isn't the next one. After a lost answer send the same entry again: on `409`, it was saved if `previous` of `GET /head` is its hash |
| `GET /devices` | active | `devices`: `id`, `online`, `hosting`, and `lastSeen` (milliseconds since 1970) unless it is signed out |
| `GET /profile?have=n` | active | `version` (0 when there is none), and `body` unless that is `n` |
| `PUT /profile` | active | `version`, the next one, and `body`. `409` when it isn't the next one |
| `PUT /push` | active | `address` (1 to 200 bytes). From Apple, as it gave it to the app, with `sandbox` (whether it is for Apple's service for development). From Google, the text of the Firebase installation ID with `service: "google"` and without `sandbox`: only letters, digits, `-` and `_`, so no older registration token. `400 address` or `400 service` for others. `404 noPush` when the server can't notify there. Then the app has to tell its owner itself. See "Notifications" |
| `DELETE /push` | active | also when there is none |
| `POST /joins` | pending | `commit`. Returns `id`. Replaces the device's last one |
| `GET /joins` | active: all. pending: its own | `joins`: `id`, `commit`, `platform`, and once they exist `answer` (`nonce`, `head`, `by`), `reveal` (`nonce`, `device`), `declined` |
| `POST /joins/{id}/answer` | active | `nonce`, `head`. `409` if already answered |
| `POST /joins/{id}/reveal` | the pending device | `nonce`, `device`. `409` before there is an answer |
| `POST /joins/{id}/decline` | either side | |
| `DELETE /account` | active | `nonce`, `signature` by the viewer key over `"tiptop delete v1"` `\|` host `\|` 0 `\|` nonce `\|` account id. Forgets everything |
| `GET /signins` | active | `signIns`: `provider` and `made`, which is true for the one that made the account. At most one for each provider |
| `DELETE /signins/{provider}` | active | `nonce`, `signature` by the viewer key over `"tiptop take off v1"` `\|` host `\|` 0 `\|` nonce `\|` account id `\|` provider. Takes a joined sign-in off the account. `403 madeAccount` for the one that made it, `404 noSignIn` when there is none by this provider |
| `GET /live` | signed in | WebSocket, below |
| `GET /relay` | active | WebSocket, below |
| `GET /health` | anyone | `{"build"}`. For whoever runs the server |

A token is 32 random bytes, sent as `Authorization: Bearer`, good for an hour. The server stores only its hash. Removing a device ends its tokens and connections.

**Live** carries hints, never facts. The server sends `{"changed": "entries" | "joins" | "devices" | "profile"}` and the device fetches again. The device sends `{"hosting": true}` after connecting and whenever that changes. Said while the device waits to be added, it counts from the moment it is. Being connected here is what "online" means. A device has one such connection: a newer one ends the older. The server says "connected" a moment before it notes the connection, and a hint in between goes to nobody: so after connecting, an app sends a ping, waits for the answer, and then fetches everything.

**Relay** joins two devices that can't reach each other directly. The viewer opens `/relay?to=<device id>`. The server sends the host `{"call": "<id>"}` on its live connection, and the host opens `/relay?call=<id>`. `/relay?to=` is `404` when that device isn't online and hosting. Binary messages then pass both ways untouched, at most 64 KiB each. Close code 1000 means the other side left, 1008 that a device was removed, 1013 that the host didn't come within 20 seconds, or that today's share of relayed traffic is used up (`/relay?to=` is then `429`). An account has at most four relays at once. Opening the same computer again when all are in use ends the oldest one between the two; for another computer the answer is `404`. Every message, also a ping or an empty one, counts as 64 bytes more than it holds, so send few large ones. Inside runs the whole of `PROTOCOL.md`, so the server sees only encrypted bytes.

Both WebSockets are pinged, and end when nothing comes back.

Limits are counted per device, and per address for sign-ins and for devices that aren't on the list. Never per account: whoever only has the owner's Google or Apple account, or a removed device, could use up what the owner needs to remove a device. The relay is the exception, and only devices on the list can use it: its speed and its share of the day belong to the person, also after they delete the account and start again. At most 16 devices per account can wait to be added; the one unseen for longest makes room. Those that are there only by their address have 4 places of their own and make room only for each other. As many of each kind may be connected at once; one more is closed with 1013 and tries again later. One network address brings six at once, then one every two minutes. The server hangs up on someone who doesn't read its answer for 30 seconds. Apps stop reading an answer after 1 MiB.

The server keeps: the provider's subject id, one for each way to sign in, a fingerprint of the confirmed Gmail address, the log, and for each signed-in device its key, platform and when it was last online. A sign-in that isn't on the list is forgotten after 30 days. If the owner has set them, also their name, picture and device names, which are not encrypted. If a device takes notifications, Apple's or Google's address for it. If the server can notify: for 10 minutes, when a request rang for the account, but not which device had asked or what the answer was. Not the email address itself, nothing about sessions. How much was relayed today is only in memory, next to a hash of the provider and its subject id, for at most a day, also when the account was deleted meanwhile. An account holds 1,000 entries; after that only `remove` works. A sign-in with Apple in a browser waits in memory for at most 2 minutes, with its token, which names the address too, the person's name and Apple's id for them.

`test` is a third provider for development. Its `idToken` is the JSON text `{"sub": "<name>", "nonce": "<base64 nonce>"}`. With `"email": "sam@gmail.com", "email_verified": true` in it as well, it has an address, and `test2` is a second one of the same kind, so that joining can be tried: only in a debug build. Both exist only when the server is started with them, on a private address, and never together with a proxy, Google or Apple.

### One account, by Apple and by Google

Somebody signs in one way for the first time, and an account that was made the other way has the same confirmed address. Then the device waits at that account (`pending`), like any new device. **A sign-in alone opens nothing:** it needs a yes from a device on the list, or the recovery code. When the device gets on the list, the new sign-in belongs to the account for good. The app has nothing to do for this, and shows nothing new.

- The server reads the address only from the ID token that it has just checked. It counts when `email_verified` is true (Apple may send the text `"true"`), it is plain ASCII and ends in `@gmail.com`, and Apple doesn't call it private. Google promises that such an address never gets another owner. For any other address the two ways stay two accounts. An odd address never makes a sign-in fail.
- Capitals and dots before the `@` make no difference. `+something` does.
- A sign-in that belongs to an account always leads there, whatever its address is now. The address is only looked at when the sign-in is new here.
- Only between two providers: a second Apple id, or a second Google account, is never joined.
- The address is noted when a device gets on the list, once, and never replaced. It is noted at one account only. Accounts that exist already are never joined.
- Two such devices can wait at once, or a sign-in gets an account of its own while its device waits. Then the device is added as always, but its sign-in isn't joined.
- What the server keeps is a fingerprint: HMAC-SHA-256 over `tiptop address v1|` and the address, with a key that isn't in the database. Without that key nothing is matched and no new fingerprint is made, and everybody signs in as before. One from a device that already waited can still be noted at its yes. `THREATS.md` says what is left over.

### Notifications

When a waiting device asks to be added (`POST /joins`), the server rings the devices on the list, also when the app is closed: Mac, iPhone and iPad through Apple, Android through Google. Signing in alone rings nothing.

- **What is sent is the same for everybody.** To Apple: `{"aps":{"alert":{"loc-key":"SOMETHING_NEEDS_YOU"},"sound":"default"}}`. To Google, for the text `something_needs_you` and the channel `requests`: `{"collapse_key":"request","notification":{"body_loc_key":"something_needs_you","channel_id":"requests","sound":"default","tag":"request"},"priority":"HIGH","ttl":"…s"}` as `android`, with the seconds that the request has left. The words are in the app. No name, device, account, request or number. A new one takes the place of the last one, and it ends when the request does.
- **The app reads nothing from it.** A tap opens the app, through its lock as always, and the app asks `GET /joins`. A server that lies can write any words there, so nothing may depend on them, and the app never asks for the PIN or the recovery code because of one. On Android the app can and must show its own words in place of those that came.
- The app sends its address at every start, after its owner allowed notifications, and takes it back with `DELETE` when they were turned off. An address belongs to the device that sent it last. The server deletes it when the device leaves the list or the account, and when Apple or Google says that it is gone. Google's word counts only once it has taken a notification since the server started: with the key of a wrong project every address could seem gone.
- **How often:** every new request rings, also from the same device and right after a no. The only limit is 10 rings per account in any 10 minutes, whichever devices ask. A request rings once: while it waits it never rings again by itself. While Apple or Google is slow, at most two requests of an account wait to ring, the newest ones. Over the limit all else is the same, the request is there, and the new device isn't told.

### Not your account? Start your own

An account must not be able to keep a sign-in whose owner doesn't want to be there. So every sign-in can leave the account it leads to, unless it made that account: one that only waits there by its address, and one that was joined to it. Nobody at the other account has to agree, and its list doesn't change.

1. The answer to `/signin` has `canStartOwn: true` next to `pending`. Only then the app offers it. The field is missing otherwise, also from an older server.
2. The person signs in once more, with a new nonce and a new ID token. The app sends `/signin` as always, with `insteadOf`: the account id of the answer before.
3. The answer is that of any sign-in: a new `account`, `state` `new`. The app goes on as with every first device, with `start` and a recovery code. Other devices that waited at the other account by this sign-in are signed out there.

| Answer | What the app does |
|---|---|
| `200` with another `account` | Goes on by its `state`. `pending` means that the person already has an account of their own, so asking again after a lost answer is safe |
| `200` with the same `account` | An older server, which doesn't know the field. Nothing has changed: the app says that it didn't work |
| `403 onList` | This device is on that account's list. It takes itself off with a `remove` signed by its own device key, as after a "no". When it is the only one left there, it leaves the list as it is. Then it forgets both its keys, makes new ones, and signs in with `insteadOf` as a new device. Never again with the old keys, because that account can put them back on its list. It doesn't ask to be added there on the way, because that would show its new record |
| `403 madeAccount` | This sign-in made the account and can't leave it. Nothing has changed |
| `403 noNewAccounts` | The server takes no new accounts. Nothing has changed |

Pairings by hand end with the old keys, so the device takes them off in the same step. If there are any, the app says so first and lets the person stop, because a dishonest server could cause this step. The old keys are gone for good before the new ones are used, also when the app is closed in the middle.

A device on the list never sees `canStartOwn`, because its sign-ins answer `active`. It gets to `onList` when the account added it after the answer with `canStartOwn`, for example while its owner was reading the waiting screen.

When a sign-in finds the device on a list that its owner never agreed to (`active`, "The device list"), it asks `GET /signins` before it leaves. When the server answers, and the sign-in it came with isn't there as the one that made the account, the app offers "Start your own" too, and then goes straight on with new keys: the old ones were on that list already.

The new account starts without a noted address. The sign-in belongs to it from then on, so its address never leads back. While the other account has the address noted, the person's other sign-in isn't matched with the new account. If nobody signs `start` there, the new account goes with its last device, and the next sign-in is a first one again.

**The other way round,** a device on the list can take a joined sign-in off its account, with its owner's biometric: `GET /signins`, then `DELETE /signins/{provider}`. The list doesn't change, so devices that were added by way of it stay. They go on without signing in. If one of them does sign in again by it, and the address doesn't match, it lands in a new, empty account (`new`), or gets `403 noNewAccounts`: to come back, its owner signs in the other way. Devices that still wait by it are signed out. If its address is the noted one, its next sign-in waits at the account again, and joins again only by a new yes or the recovery code. What `/signins` says is only the server's word. No hint is sent when it changes, so the app asks each time it shows it.

**The new keys on a Mac or iPhone.** A key that was there is never replaced, with this one exception (`DeviceKeys.renew`): the person pressed the button after `onList`, or after a sign-in that found this device on such a list. Both new keys are first written down together, on the Mac in the keychain and on the iPhone in the app's own folder. Cut off before that, it is still the old device, with both old keys. Cut off after it, it is the new one: the next start puts both in their places before it uses any key. If they can't be read then, the app doesn't start with keys and deletes nothing.

### Signing in with Apple in a browser

For devices without Apple's own button. Apple gives its answer only to a server, so ours passes it on. A server without this setting answers both calls, and `/apple/app`, like any unknown address.

1. The app asks `GET /apple/app`: `404` means that this server doesn't do this, and the person is told before they sign in at Apple for nothing. It gets a nonce with `/challenge` and makes a random value and a secret, 32 bytes each.
2. It opens `https://appleid.apple.com/auth/authorize` in the person's browser with `client_id` (the Services ID), `redirect_uri` (`https://` host `/v1/apple/return`), `response_type=code id_token`, `response_mode=form_post`, `scope=name email` (with `%20` for the space), `nonce` (the base64 nonce, whose `+`, `/` and `=` must be percent-encoded) and `state`:

   | App | `state` |
   |---|---|
   | Mac | `mac.` random value `.` SHA-256 of the secret |
   | Android | `android.` random value `.` SHA-256 of the secret |
   | Windows, Linux | `windows.` or `linux.`, port `.` random value `.` SHA-256 of the secret |

   Random value and hash are 64 lowercase hex digits each. The port is where the app listens on `127.0.0.1`: 1024 to 65535, without leading zeros.
3. Apple makes the browser post to `/apple/return`. The server checks the token as `/signin` does, but takes only the Services ID as its audience, and the nonce must be one of ours, unused and not expired. It isn't used up yet. Then the server keeps the token and the name under a new pickup code. When the same nonce comes again, the last code counts. At most 5 wait for one person, and the oldest makes room.
4. The browser goes back to the app on the same device, with `code` and `state`, the random value, both as 64 lowercase hex digits:

   | App | Address |
   |---|---|
   | Mac | `com.biskremer.tiptop:/apple?code=…&state=…` |
   | Android | `https://` host `/v1/apple/app?code=…&state=…`, an App Link, behind a button "Back to Tiptop": a browser may not switch apps without a tap |
   | Windows, Linux | `http://127.0.0.1:` port `/?code=…&state=…` |

   When the person says no on Apple's page, the browser goes to the same address with `state` but without `code`. The app then goes back to where it was, without an error. If anything else is wrong, the browser shows "Try again in Tiptop" and goes nowhere, so the app must let the person cancel.
5. The app goes on only if the random value is its own. It sends the code and the secret to `/apple/collect` within 2 minutes, and then signs in with `/signin` as always, with the nonce of step 1.

The secret never passes through the browser, so a pickup code that someone else sees is worth nothing. The random value keeps the app from taking a sign-in that somebody else started. No app may ask the server whether a sign-in is done: then a person could be talked into finishing one that a stranger started on another device.

`name` comes from the browser and isn't signed by Apple. It has at most 48 characters and no control, invisible or direction characters, and is only a suggestion for the name on the account. Apple tells it only the first time.
