# Tiptop protocol, version 1

TCP, port 47110. Integers are big endian. `|` joins bytes. Text labels are UTF-8 with no terminator. **Viewer**: the device in your hands. **Host**: the computer being opened.

`vectors/handshake-v1.json` pins the handshake and first frames. An implementation must reproduce it exactly.

## Discovery

TXT `look` is a drawing hint, `kind-shape`, such as `laptop-pro`. Ignore it if unknown.

Hosts advertise `_tiptop._tcp` over Bonjour. TXT `id` is the first 16 bytes of SHA-256(host key), lowercase hex. It is a hint for matching a list entry, never proof, but a host picked as new must fit it, see [Opening](#opening).

## Handshake

| | From | Bytes |
|---|---|---|
| 1 `hello` | viewer | `"TTOP"` `\|` `01` `\|` SHA-256(`"tiptop commit v1"` `\|` `reveal`) |
| 2 `answer` | host | `"TTOP"` `\|` `01` `\|` X25519 public key (32) `\|` nonce (32) |
| 3 `reveal` | viewer | X25519 public key (32) `\|` nonce (32) |

The host must check `reveal` against the commitment. Keys and nonces are fresh for every connection. Refuse an X25519 shared secret that is all zeros.

- `transcript` = SHA-256(`"tiptop handshake v1"` `|` hello `|` answer `|` reveal)
- Keys: HKDF-SHA256, input = X25519 shared secret, salt = `transcript`, 32 bytes, info = `"tiptop viewer-to-host v1"` or `"tiptop host-to-viewer v1"`
- Pairing code: the same HKDF, info `"tiptop code v1"`, 8 bytes as an integer mod 1,000,000, shown as six digits

The commitment is why six digits are enough: someone in the middle must choose keys before knowing the other side's, so they get one blind guess in a million.

## Frames

`length u32 | ChaCha20-Poly1305(type u8 | payload)`. `length` counts ciphertext plus the 16-byte tag and is the associated data. The nonce is four zero bytes `|` a u64 counter starting at 0 in each direction. Any failure closes the connection. The limit on `length` is 64 KiB before `accepted`, 32 MiB after. Whoever finds that more than 32 MiB of what it sent haven't left yet closes the connection, because the other end isn't reading. Unknown types are ignored, but more than 64 in a row before `accepted` close the connection. A known type at the wrong moment, or a payload that doesn't fit its type, closes the connection.

Payloads are JSON unless noted. Bytes in JSON are standard base64 with padding. Optional fields are left out when empty, and unknown fields are ignored.

## Opening

Keys are P-256, X9.63 uncompressed (65 bytes). Signatures are ECDSA over SHA-256, raw `r|s` (64 bytes).

| Type | From | Payload |
|---|---|---|
| 1 hostAuth | host | `name`, `key`, optional `look`, optional `wallpaper` (true when this host answers visits, see [Wallpaper](#wallpaper)), optional `system` (`mac`, `windows` or `linux`), `signature` over `"tiptop host v1"` `\|` transcript |
| 2 pairRequest | viewer | `name`, `key` |
| 3 pairConfirm | viewer | optional `deviceKey`, `pin`; `signature` over `"tiptop pair v1"` `\|` transcript `\|` host key |
| 4 unlock | viewer | `key`, optional `deviceKey`, `pin`; `signature` over `"tiptop unlock v1"` `\|` transcript `\|` host key |
| 5 accepted | host | optional `pin`, only after `unlock` or `pairConfirm` |
| 6 denied | host | `reason`: `unknownDevice`, `pairingClosed`, `declined`, `badSignature`, `pinNotSet`, `pinLocked` |
| 7 pinRequest | viewer | `key` (the viewer key), `signature` by the device key over `"tiptop pin request v1"` `\|` transcript `\|` host key |
| 8 pinChallenge | host | `salt` (16), `rounds` |
| 9 pinProof | viewer | `proof` = signature by the PIN key over `"tiptop pin v1"` `\|` transcript `\|` host key |
| 10 pinWrong | host | `left`, tries left, never 0: the last wrong try gets `denied`. The viewer may send another `pinProof`, or `unlock` |

Names from the other side lose control and format characters and are cut to 48 characters before anyone sees them. The owner can give a device that was paired by hand another name in their own list. It keeps the name it has there when it pairs again, but not after it was removed. A name never decides who is trusted.

`system` is exactly `mac`, `windows` or `linux`, and any other value counts as missing; once the signature and the key are checked, the viewer notes what the host says, or that it says nothing, at every opening and every visit, but for a device of the account the `platform` in the account's list wins. It only decides how the computer is drawn, never anything about trust or rights, and without it the drawn screen stays dark and has no bar.

1. The host sends `hostAuth`. The viewer verifies it, and that the key is the one it stored, **before prompting the user**.
   A viewer that found a known computer on its own network calls it there, and has 3 seconds, from the call until the stored key is proved. If it isn't by then, for whatever reason, and the account's relay can reach that computer, the viewer closes the connection and takes the relay. That starts from the beginning: new handshake, same check of the key. Without the relay it waits 10 seconds for the connection and 15 for the proof, and then says that the computer couldn't prove who it is. The one exception is a computer with another protocol version: the viewer says that both need an update. That is never a reason to offer removing or pairing it again. Once the key is proved the viewer never changes the way: a no, a wrong PIN or a dismissed prompt is final.
2. The viewer goes by what its user picked, and settles this before any question. A host picked as known is never paired: if its key is no longer on the list, the viewer stops. A host picked as new is never unlocked: if its key is on the list, the viewer stops, and also if the TXT `id` it announced is missing, malformed or doesn't fit its key (compared in lowercase). Questions about a known host use the name on the list, not the one in `hostAuth`. For a new host the questions and the list use the name in `hostAuth`, never the announced one, and if the two differ the app shows both next to the code.
   Known host: the viewer sends `unlock`. New host: `pairRequest`, both screens show the code, the viewer sends `pairConfirm` once its user says it matches, and the host's user allows it.
3. The host sends `accepted`. Nothing about the screen may be captured or sent earlier. The only exception is the wallpaper, see there. It never shows what is on the screen.

**Viewer key rule:** it must live in hardware that demands biometrics, or the device passcode as fallback, for every signature. Secure Enclave with user presence; Windows Hello; Android Keystore with per-use authentication. No caching.

### The PIN

The fallback when the biometric prompt is dismissed or can't be used. Six digits, the same on all of the owner's devices. Typed every time, never saved or pre-filled. Nobody can open a computer by PIN until it has one: set there by its owner, or taken over from another of their devices as described under "Where a PIN comes from". Once set, it can be changed but not taken away. Only a Mac whose lists had to be set up again starts without one.

- PIN key = a P-256 private key, whose 32 bytes are PBKDF2-HMAC-SHA256(PIN, `salt`, `rounds`). New PINs use a random salt and 600,000 rounds.
- `pin` in the messages above, the PIN record, is `salt`, `rounds`, `publicKey`, `changed` and what proves who set it: `signer`, `started`, `changeKey`, `changeSignature`, `signature`. The times are numbers: seconds since 2001-01-01 00:00 UTC, with a fraction. Read and write them without losing a digit, because they are signed and the newest wins.
- The record can check a PIN but not replace one. All million PINs can be tried against it: we estimate hours on an ordinary computer, and perhaps minutes with a strong graphics card. So it travels only inside the encrypted channel, only between paired devices, and only next to a biometric signature. Opening by PIN never carries it.
- **What is signed.** `signer` is the viewer key of the device where the PIN is set, and `changeKey` a new P-256 key for this one change. `|` joins bytes. Every part has a fixed length, checked before use: keys 65 bytes (X9.63), `salt` 16, `rounds` 8 (big-endian), times 8 (the bits of the double, big-endian), signatures 64.

  | Signature | By | Over |
  |---|---|---|
  | `changeSignature` | `signer` | `"tiptop pin change v1"` `\|` `signer` `\|` `changeKey` `\|` `started` |
  | `signature` | `changeKey` | `"tiptop pin record v1"` `\|` `signer` `\|` `changeKey` `\|` `started` `\|` `salt` `\|` `rounds` `\|` `publicKey` `\|` `changed` |

  The account's id is not in there. A PIN may be set before there is an account, and has to go on working after joining one. Nobody gains anything from that, because opening by PIN always needs a device that is on the list now.
- **Setting it.** First the biometric signs the change, under the words "Set your PIN" or "Change your PIN". Then the PIN is typed twice, and `changeKey` signs the record. So there is one question, and it comes before the typing. `started` is now, and `changed` is when the PIN is saved, but each at least 1 second after the `changed` of the record it replaces. `changed` must be from `started` to 5 minutes later. If it isn't, nothing is saved and the person starts again. The private half of `changeKey` is only in memory. It is wiped after saving, on cancel, and after 5 minutes by a clock that can't be set. The old PIN can't change the PIN.
- **When a record counts.** All fields are there in the right form, `rounds` is 1,000 to 5,000,000, both times are finite and above 0, `changed` is within the 5 minutes, and both signatures are good. Anything else counts as no PIN, from another device and from the disk, there also with no wrong tries. It never ends a connection. Records from before the signatures are among them.
- **Where a PIN comes from.** It is set on the device, or a record from another device is taken over, always next to a biometric signature: by the host after `unlock` or `pairConfirm`, by the viewer after `accepted`. It must be newer than the device's own, and at most 5 minutes in the future. And its `signer` must be one of these, looked up in that moment:
  1. a device on the account's verified list, by its viewer key,
  2. this device itself. Its key is only looked up for this, never made,
  3. only on the host, and only while its list has no device from the account: the device paired by hand that is connected.

  Anything else is ignored without an error. Who brings the record doesn't matter, only who signed it. A computer's host key never vouches for a PIN.

  Between devices that are only paired by hand, a PIN goes from the device that opens to the computer, never back, so with several such devices only the one that set its PIN last can open that computer by PIN.
- **When the signer is removed** from the account, a record that is already on a device goes on working there until a newer one comes. No other device takes it over any more.
- When pairing, the viewer refuses `accepted` until its user has confirmed the code.
- When pairing, the host's answer counts only for the code its user compared, not for whoever asks by the time it is given.
- The viewer sends a proof only if the challenge matches its own `salt` and `rounds`. Otherwise it stops and tells its user to open once with the biometric, which also matches the PINs.
- The PIN is never enough alone. `pinRequest` must be signed by the device key that the account's list names, or that was learned when that device paired or last used the biometric. But the device key signs without asking the owner. On a device that was taken over, the PIN is all that is missing.
- The host counts a try **on disk before checking it**. After 5 wrong tries the PIN is off there until a biometric unlock or a newer PIN arrives. This limits tries at that computer, not tries against a stored record.
- Stored encrypted with a key bound to the device's own hardware.
- **The lock of the phone apps** checks the PIN on the phone alone: a signature by the PIN key over `"tiptop app lock v1"` and 32 fresh random bytes, checked against the phone's own record. Nothing is sent. The phone counts the tries itself, also on disk first, and the biometric or the phone's passcode clears them. This opens only the app. Opening a computer asks again, and there the computer counts.
- **Leaving a phone app** locks it. On iPhone and iPad a computer that was open may stay connected behind that lock, for at most 25 seconds from leaving to the unlock. Meanwhile the viewer sends only `ping`, `videoAck`, `keyframeRequest`, `releaseAll` and what belongs to files already on their way, shows no picture and throws away `clipboard`. The biometric or the phone's passcode in that time brings it back without another question. After the PIN, too late, or as soon as the phone is known to be locked, the connection is closed.

**Why not a PAKE:** the viewer proves who the host is, and that it holds this same PIN's record, before sending a proof. So a proof only reaches a computer that could already check guesses. A PAKE would hide the PIN from strangers, and strangers never get that far. No outside reviewer has confirmed this. A PAKE wouldn't help against a stolen record either.

**Known limit, kept on purpose:** whoever controls a trusted device can use its device key, work the PIN out from its record, and then open the owner's other computers that hold that PIN, without the biometric, for as long as they list that device. Opening by biometric isn't affected.

Nobody can bring in a PIN without a biometric on a device on the list, on a computer or on a phone, also where no PIN is set. But when the owner uses the biometric on a device that was taken over, its software can have the chip sign a PIN change instead of what the screen says, also one dated later. That PIN can then go to all of the owner's devices.

`vectors/pin-v1.json` has records that count, with the bytes that are signed, records that count as none, and numbers that must come through JSON unchanged. Every platform is tested against it.

What keeps other software away from the device key and the record: phones keep apps apart by themselves. On computers:

- **Mac:** the keys are in the data-protection keychain, under the app's own access group. Files that look like keys are never believed. A signed test program with keys of its own did this correctly in the real keychain (`make test-keychain`); the app itself has not yet been seen doing it with real keys, so the limit stands until then. Versions from before 24 December 2026 kept the keys in files, and the versions until 0.26.1227 moved them. A copy of those files, for example in a backup, keeps working on that Mac.
- **Windows:** not closed. Any program of the same user can do it.

**The lists on a Mac.** The devices, the computers, the account, the PIN and whether the Mac can be opened at all stay files, but one keychain item holds a fingerprint of each: SHA-256 over `tiptop list v1|`, the file's name, `|` and its contents. A file that doesn't fit is refused, whether it was changed, made up, swapped, older or is missing. Then the app doesn't start: nobody can open the Mac, and only its owner, with their biometric or password, can set the refused lists up again. They start empty, and when the account was one of them, the devices it brought go too. The first start ever writes down that there are no lists, so files that other software put there beforehand are ignored.

A change is written to a second file first, and counts from the moment the keychain item is replaced. Cut off before that, the old list counts; after it, the new one. If a removal can't be written to the disk, the fingerprint changes all the same, so the old list is refused rather than used.

What this doesn't do:

- Other software can still damage or delete the files. That opens nothing, but the owner has to set the lists up again. For the one that says whether the Mac can be opened, there is nothing to set up: hosting is simply off until the owner turns it on. If the app is closed before turning it off could be saved, an exact copy of the file put back before the next start turns hosting on again.
- When a removal can't be written to a file, because the disk is full or somebody locked it, the keychain keeps that whole list until its next change. When the keychain fails too, the removal counts while the app runs. The app tries again every 10 seconds and shows that until it works. If the app or the Mac stops before that, the removed device is trusted again, unless the account's server tells this Mac once more.
- Two copies running at once could save over each other's lists, so a copy that finds another one running, also an older version, doesn't start. It tries again by itself until the other one is gone. This was not tried with two real copies.
- When the keychain doesn't answer, the app doesn't start, and nobody can open the Mac until it does. It changes nothing meanwhile, and never uses files instead. It tries again by itself: after 2, 5, 15 and 30 seconds, then every minute, and when the Mac wakes or is unlocked. A refused list is never tried again by itself.
- If the power fails just after a change, macOS may lose the keychain's part of it. Then the list from before the change counts again. This is untested.

Adding a device, turning on hosting, and setting the PIN each need the owner's biometric or system password on that computer.

## Session

| Type | From | Payload |
|---|---|---|
| 16 videoConfig | host | `codec` (`hevc` or `h264`), `width`, `height`, `parameterSets` (VPS, SPS, PPS; without the VPS for `h264`), and optional `display`: the `id` of the display that the pictures from here on show. Sent before every keyframe |
| 17 videoFrame | host | binary: `sequence u32 \| flags u8` (bit 0 keyframe) `\|` NAL units, each with a u32 length. While the screen stands still the same picture may come again, sharper |
| 18 videoAck | viewer | `sequence`. The host keeps at most 3 unconfirmed |
| 19 keyframeRequest | viewer | empty. The host answers even if its screen is still |
| 20 videoRequest | viewer | `codecs`: what the viewer can show, best first. See below |
| 21 noPicture | host | `reason`: `notAllowed` (the system there doesn't let Tiptop see the screen) or `failed`. An unknown one counts as `failed`. The host then closes the connection, and the viewer says why |
| 22 displays | host | `displays`: 1 to 16, each `id`, `x`, `y`, `width`, `height`. The first is the main one. See "Several displays" |
| 23 showDisplay | viewer | `id` from the last `displays` |
| 24 previewRequest | viewer | `id` from the last `displays`. See "Small pictures of the displays" |
| 25 preview | host | binary: `id u32`, then the picture. Nothing after the `id`: there is none |
| 32 pointer | viewer | `x`, `y` from 0 to 1, top left origin, and optional `display`: the `id` of the display in the picture that the person sees |
| 33 button | viewer | `x`, `y`, `button` (0 left, 1 right, 2 middle), `down`, `clicks`, `modifiers`, and optional `display` as in pointer |
| 34 scroll | viewer | `dx`, `dy`, `precise` (pixels, else lines), `modifiers`, and optional `display` as in pointer |
| 35 key | viewer | `usage` (USB HID page 7), `down`, `isRepeat`, `modifiers` |
| 36 releaseAll | viewer | empty. Release every held key and button |
| 37 clipboard | both | `text`, at most 1,000,000 bytes. Never sent for items marked concealed by password managers. While its screen is locked, the host sends nothing that is newly copied, also not later. That holds for copied files too |
| 38 text | viewer | `text`, at most 4,096 bytes. The host types exactly these characters, whatever its own keyboard language is. See below |
| 48 ping, 49 pong | viewer, host | any bytes, echoed |
| 64 filesCopied | host | `id`, `count`, `name` (of the first). Files were copied on the host. `count` 0: no longer |
| 65 fileRequest | viewer | `id` from the last filesCopied. The host answers with a fileOffer of exactly those files |
| 66 fileOffer | both | `id`, `items`: each `path` (a list of names) and `size`. A folder has no `size` and comes before what is in it. `more` (true: another part follows) and `leftOut` (how many links stay behind, in the last part) are optional |
| 67 fileAck | both | `id`, `bytes` stored so far. With 0, before any data: go ahead |
| 68 fileData | both | binary: `id u32 \| bytes` |
| 69 fileStop | both | `id`, `reason`: `cancelled`, `noSpace`, `changed`, `isApp`, `tooMany` or `failed`. An unknown one counts as `failed` |

`modifiers` is the sum of: 1 shift, 2 control, 4 option/alt, 8 command/Windows, 16 caps lock, 32 fn. The host also releases everything when the connection ends.

**Keys and text.** A `key` is a place on the keyboard: what it types depends on the keyboard language of the host. That is right for a connected keyboard and for shortcuts. An on-screen keyboard has no places, only characters, and may write Arabic, é or emoji. So it sends `text`, and nothing is held down meanwhile. Return, Tab, the space bar, delete, and everything typed while Ctrl, Alt or Command is held still go as `key`. The host leaves out control characters and, on a Mac, U+F700 to U+F8FF, which mean function keys there. Hosts up to 0.26.1223 ignore `text`.

**Locked once, locked after (Mac only).** The host notes whether its screen is locked when somebody opens it, and looks every second while they have it open. If it was locked at any of these moments, it locks again as soon as nobody has it open any more, however that ended and whoever unlocked it. A new session counts as the same stay while an older one is still open, or while the lock isn't back yet. If the screen was never locked, nothing is locked. A host that shows another of its users counts as locked at the beginning, but switching users during a stay isn't locking. The viewer isn't told and can't change it. Locking that fails is tried again, for a few minutes at most, and written to the log. When the app is killed or crashes, nothing is locked. On Windows there is nothing to do: a locked PC can't be seen or unlocked through Tiptop, only by somebody sitting there.

**Never waiting for ever.** After opening, a viewer that has got nothing of a picture for 15 seconds ends the session, also when its pings are answered. Pieces of a large message that are still arriving count, for at most 2 minutes. These 15 seconds end with the first picture that arrives in a codec the viewer asked for, whether or not its decoder can then show it. So an app also ends the session when it can't show any picture for 15 seconds after that. There too, pieces that are still arriving count, because the next picture may be the one that works. The 2 minutes are for both together. When it then asks for another codec, both start once more, only once in a session. After a failure of its decoder a viewer needs a keyframe, and the one it asked for may never come. It asks again when nothing large arrived for 2 seconds, and after 10 seconds in any case, but only if it heard something at least a second after its last request, because on a silent line they would pile up. When a keyframe it asked for has been missing for 15 seconds, it ends the session, because the old picture looks live. Time in which the host is silent doesn't count for that, and it starts anew with each piece of a large message. Such a piece may belong to a file, so after 2 minutes in all it ends too. A keyframe only counts when showing it didn't fail within 2 seconds. During opening it gives the host 15 seconds for each answer that needs no person. A host ends the session when it heard nothing from the viewer for 20 seconds, counted from the start, also when it never got a ping. So a viewer sends a ping every second for as long as the session lasts, also while a menu is open or its window is dragged. A host tries a picture again that its encoder dropped, unless there is a newer one: after 0.1 seconds, at most 20 times and for about 5 seconds in all, and then once a second until it gets through.

**Choosing the codec.** Every host can make `h264` and every viewer can show it. `hevc` looks better at the same size, so a host sends it as soon as it can, unless told otherwise. A viewer that can't show `hevc`, such as a Windows PC without Microsoft's HEVC extension, sends `videoRequest` as its first message after opening. The host then uses the first codec on the list that it can make, starting with a new videoConfig and a keyframe, and ends the session if there is none. Pictures sent before that are still `hevc`: the viewer confirms them without showing them. The codec may also change in the middle of a session, always with a new videoConfig and a keyframe: a host whose `hevc` encoder needs long to start sends `h264` until then, and goes back to it when that encoder fails. So a viewer that can show `hevc` takes both at any time. Hosts up to 0.26.1223 ignore the message and keep sending `hevc`, so a viewer that still gets it after 5 seconds says that Tiptop on that computer needs an update.

H.264 pictures are at most 4096 x 2304. Hosts scale bigger screens down for it.

### Several displays

The host shows one display at a time, at first its main one.

- **The list.** After `accepted` and before the first videoConfig the host sends `displays`, also when there is only one. It sends the whole list again when something in it changes, at most once a second. The main one comes first, then the others from left to right, and from top to bottom where two begin equally far left. The place in the list is the number people see, so every viewer shows the same one. `id` is a whole number from 1 to 4,294,967,295 that the host makes up for this session. The same display keeps it, also when it was away for a while, and another one never gets it. `x`, `y`, `width` and `height` are whole numbers: where the display is on the desk, from the top left corner of the main one, so `x` and `y` can be negative. They all have the same unit on one computer, but not the same on every computer. They are only for drawing the desk. The size of the picture is in videoConfig. Displays that show the same are one. Every display that is on is in the list, also one that the host can't show. With more than 16, the main one and the one that is shown are always among them. `displays` and `showDisplay` are at most 4 KiB, checked before they are read. A viewer ignores the whole list when it can't be read, or has more than 16 displays or none, the same `id` twice, a width or height below 1, or a number beyond a million (`id` excepted). An `id` is never given again: when the host isn't sure that it is the same display, it is a new one.
- **Choosing.** The host acts on `showDisplay` only if `id` is on the last list it sent. Anything else in it, also what can't be read, does nothing and gets no answer. If several come while it still switches, only the last one counts. If the chosen display can't be shown, the old one stays, and the host sends `displays` again. A viewer that waits takes any list as the end of its waiting; if the new picture comes after all, it follows the picture. A viewer that doesn't want to wait any longer asks for the old display, and that ends the switch. Asking for the one that is shown anyway does no harm. The host does one switch at a time. It looks the display up again when it switches. The list after a failed choice also counts for the once a second.
- **Switching.** The host first releases every held key and button. Then it goes on in the same session with a videoConfig that has the new `display`, and a keyframe. The number in videoFrame goes on, and pictures that are still unconfirmed keep counting. After the first picture of the new display none of the old one follows. The viewer changes the size, the place and the `display` it says together with the first new picture it shows, not when it asks. Between asking and that picture it sends no pointer, no scroll and no pressed button. With that picture it first sends where its pointer is, because the host's own is still on the old display.
- **Where clicks land.** `x` and `y` are always parts of the display in the picture. If `display` isn't the one the host shows now, the host ignores a pointer, a scroll and a pressed button, so that a click on the old picture never lands on the new one. A button that is let go is let go in any case, where the pointer is. A button let go that the host doesn't hold does nothing. Without `display` they count for the display that is shown. A viewer that got a list always sends `display`. One that is there but can't be read never counts as missing: the message can't be read, and the session ends as for others. When the host changed the display by itself, it ignores a pointer, a scroll and a pressed button without `display` until that viewer has confirmed the first new picture. A click in the moment between confirming and seeing can still land on the new one.
- **Typing after a change.** Keys go to the window that was used last, and that may be on a display one doesn't see. So after every change of the display, also one that the host made by itself, the host throws away `key` and `text` until it has accepted a pressed left or right button on the display it shows now. This holds for every viewer, also for one that doesn't send `display`. Nothing thrown away is typed later. Going back to the display where the last accepted click was needs none, and before the first click that is the display the session began with. A key that is let go always counts. Shift, Control, Alt and Command for a click are in its `modifiers`. The viewer keeps the same rule, says so to the person, and doesn't send the clipboard for a paste that it throws away. Right after opening, typing goes at once to the window that is active, because on a locked computer one must be able to type.
- **Only one display left.** Then all windows are on it, and typing doesn't wait for a click. After a list with one display the host sends a videoConfig and a keyframe, also when it goes on showing the same display. Typing goes on when the viewer has confirmed that keyframe, or later if the system needs longer to move the windows. If typing wasn't waiting, it isn't stopped by this. The viewer lets it go on when it shows that picture. The host counts every display that is on, also one it can't show. When another one is connected again, nothing changes until the next change of the display.
- **When a display goes away.** If it is the one that is shown and it isn't back after 2 seconds, the host switches to the main one by itself. Until then it throws away every pointer, scroll, pressed button, pressed key and `text`, as long as there is another display. Everything else counts as usual, also `showDisplay` and `releaseAll`. The new list goes out before the videoConfig. When it comes back, the host doesn't switch again. If the main one becomes another, the picture stays where it is. If there is no display at all, everything stays as before: the list isn't sent, and without a picture the session ends in the known way.
- **Older versions.** A host that doesn't know this sends no `displays`. The viewer then offers no choice, and sends neither `showDisplay` nor `display`. A viewer that doesn't know this always gets the main display. If that one goes away, it gets the next main one, with a new videoConfig.

`vectors/displays-v1.json` has lists and choices that count and that are ignored, and the four messages with and without `display`.

### Small pictures of the displays

For the choice only, so that people recognise a display. A host that sent `displays` may know this or not.

- **Asking.** The viewer asks only while the person has the choice open (in Controls or in the list of shortcuts), for one display at a time, and for the next one only after the answer. It asks once for each display when the choice is opened, except for the one it shows, whose live picture it has, and once more when a new list comes meanwhile, but for the same display at most every 2 seconds, and never more than four in a second in all. If nothing comes for 5 seconds, it asks no more until the choice is opened again. An answer it didn't ask for, or that comes after the choice was closed, it throws away.
- **Answering.** An `id` that isn't on the last list, and a request that can't be read, do nothing and get no answer. The host makes one picture at a time, at most four in a second, and one of the same display at most every 2 seconds. A request that comes sooner waits. These limits count for all sessions together. One request may wait for each session; another one takes its place. A change of the display and the live picture come first. The picture is made when it is asked for, never beforehand.
- **The picture** is a JPEG as under "Wallpaper", with the same segments and the same rules, but at most 480 pixels on the longer side and at most 32,768 bytes. It shows the display upright and as it is now, without the pointer. The viewer checks its size before reading it, then takes steps 2, 4 and 5 of "The viewer trusts nothing in the picture", away from the thread that reads the network. In step 2 both sides are 1 to 480, and in step 4 the decoder may use only as much memory as a picture of 480 by 480 needs. The whole message is at most 32,772 bytes. A picture that fails counts as none.
- **On a slow line.** 32,768 bytes are for the direct way. Through the relay the host sends at most 16,384, and at most 8,192 and one picture a second while the live picture is at its smaller step for narrow lines. It makes the picture smaller and plainer until it fits, or answers with none. Live pictures that are on the way meanwhile don't count when the host judges the line, or the live picture would get worse for a while because of it.
- **None** is the answer when the display is asleep or gone, when the system doesn't give a picture, or when it isn't there after 1 second. A Windows PC that is locked, or shows a question of Windows that Tiptop can't show live, answers with none. It looks at that itself, before and after making the picture, and doesn't rely on the copy failing. The viewer then shows the number alone. That says nothing about whether the display can be chosen.
- **Not kept.** The host keeps nothing of it once it is sent. The viewer keeps it in memory only while the choice is open. The viewer also drops them, and asks for no more, when its app is no longer in front or its lock closes. Neither writes it to the disk or into a log.
- `previewRequest` is at most 4 KiB. Neither message exists on a wallpaper visit.
- **Older versions.** A host that doesn't know this doesn't answer. The viewer then shows numbers. A viewer that doesn't know this never asks.

`vectors/previews-v1.json` has requests that count and that are ignored, and answers with a picture, with none, with one that fails, and that are ignored.

### Files

Files go to the other side's Downloads folder. The viewer sends what its owner drops on the picture. The host never offers files by itself: it says that some were copied, and the viewer asks for them.

- The side that offers picks `id`: odd from the viewer, even from the host, never used twice in a session. For filesCopied and fileRequest it is the id the offer will have. One transfer at a time in each direction.
- A long offer is cut into parts of about 64 KiB, never more than 128 KiB, so that it doesn't hold up the keyboard. Each part but the last says `more`. The receiver answers it with a fileAck of 0, and only then comes the next one. The rules below count for all parts together.
- The viewer asks only for the filesCopied its owner saw when pressing Save. If another one came meanwhile, nothing happens. The host's offer has exactly the `count` and first `name` of its filesCopied. The viewer refuses anything else, because its owner agreed to those.
- fileData is the content of all files, one after the other in the order of the offer, at most 64 KiB in a message. The sizes say where one file ends and the next begins.
- The sender keeps at most 4 MiB unconfirmed, and much less when confirmations start to take longer, so files never hold up the picture or the keyboard. The receiver closes the connection when more than 8 MiB wait to be stored, or when it gets more than was offered.
- Everything is stored in a hidden folder first and moved to Downloads when it is complete. Only then does the receiver confirm the last byte, or 0 when there was nothing but folders and empty files. Then the transfer is done.
- Either side may send fileStop at any time, and what was stored is deleted. Messages with an `id` that isn't active are ignored, because they may have crossed with a fileStop. So is a second answer.
- What is sent is what was there when it was offered. The sender remembers which file it was, its size and when it was last written, never opens it through a link, and checks again before the last byte of each file leaves. If anything differs it stops with `changed`.
- filesCopied, fileRequest, fileAck and fileStop are at most 4 KiB. The receiver counts everything that waits for its disk, not only fileData.
- The sender gives up when nothing was confirmed for 60 seconds.
- No first fileAck within 10 seconds means the other computer doesn't know about files yet and needs an update.

The receiver trusts nothing in an offer: at most 10,000 items, 32 names in a path, 255 UTF-16 units in a name and 8 MiB of names (UTF-8, all paths of the offer together), no empty name, `.`, `..`, `/` or zero byte, every folder offered before its content, nothing offered twice. It checks the free space first, makes names safe for its own system (on Windows and Android `\ / : * ? " < > |` become `_`, no dots or spaces at the end, and none of the names Windows keeps for devices; names too long for the disk are cut before the dot), never overwrites ("Photo 2.jpg") and never follows links. Received files and folders are marked as downloaded wherever the system has such a mark. All of them end up in Downloads or none. Links and special files are not sent, and neither are Mac apps, which would arrive broken.

### Wallpaper

A computer's own wallpaper, for its picture on the owner's other devices. A device fetches it on a **visit**: a connection of its own that can carry nothing else and never becomes an opened one. Never sent to the account's server, and never announced on the network.

| Type | From | Payload |
|---|---|---|
| 80 wallpaperRequest | viewer | `key` (the viewer key), `signature` by the device key over `"tiptop wallpaper v1"` `\|` transcript `\|` host key, optional `have`: fingerprint (32 bytes) of the wallpaper it has from this computer |
| 81 wallpaper | host | optional `fingerprint` (32), `size`. Both left out: there is none to show. With a `fingerprint` also optional: `lightBar`. With a `size` also: `sign` |
| 82 wallpaperData | host | binary: exactly 16,384 bytes |
| 83 wallpaperAck | viewer | `pieces` received so far |

**The visit**

1. Same port or relay, same handshake, and the host sends `hostAuth`, as always. The viewer checks the signature, and that the key is the one it stored for this computer. If `wallpaper` isn't true, it closes. A visit never pairs, and of what is stored about the host it changes only `system`.
2. The viewer's first message is `wallpaperRequest`. No biometric, no PIN, no question on either side.
3. The host looks up `key` on its list, takes the **device key it stored** for it, and checks the signature. If the device isn't on the list: `denied` with `unknownDevice`. If it has no device key for it, or the signature is wrong: `denied` with `badSignature`. Then it closes.
4. The host answers with `wallpaper`, sends the pieces if there are any, and closes after the last confirmation.

**What keeps it from ever becoming an opened connection**

- `wallpaperRequest` is only allowed as the viewer's very first message. After it the host accepts `wallpaperAck` and nothing else. Any other known type, such as `unlock`, `pairRequest` or `pinRequest`, closes the connection. And after any of those, a `wallpaperRequest` closes it.
- The host never sends `accepted` on a visit, and the limit on `length` stays at 64 KiB.
- The signature has its own label. It is useless for the PIN, for opening and for another connection.
- A visit reads nothing from the PIN and changes nothing: not its tries, not its record, not the stored keys.
- It doesn't end or disturb an opened connection, doesn't count as use, doesn't keep the computer awake, and shows no window or message.
- The host checks its list once more before each piece. Removing a device ends its visit at once. When the owner stops sharing the wallpaper, all visits end at once.

**Limits**

- The host allows two visits at a time and one per device; the next one is closed. A visit ends after 60 seconds. A device gets at most ten whole pictures in an hour.
- Until the signature is checked, a visit counts like any other caller. After that it gives its place back, so that visits can't push out somebody who is typing a PIN.
- The host makes the picture file by itself, when it starts and when the wallpaper changes. A Mac that can't read the wallpaper's file makes it while one of the owner's devices has it open, because macOS shows a sign for that anyway, and keeps it sealed. It never does that because of a visit, or for anybody else. A visit only reads what is ready, so nobody can make the computer work or look at anything.
- `wallpaper` in `hostAuth` is true in every version that knows visits, also while the picture isn't ready or sharing is off; then the answer says that there is none. If the picture isn't ready when the signature was checked, the host waits up to 10 of the 60 seconds for it and then closes without an answer: a failed visit. The viewer doesn't give up before that: it allows 60 seconds for its whole visit, counted from the start of the connection, and 15 seconds for each answer. The host gives the viewer 15 seconds for each confirmation.

**When a device asks**

- Only while its app is in front, and on a phone only when the app is unlocked. Never in the background.
- When a computer is new on the list or has no picture here yet: as soon as it can be reached, again at most every 15 minutes. If it never answered and never sent a picture: after 1 minute, then 5, then every 15.
- Otherwise once in 24 hours for each computer, when it can be reached.
- Once more after it was open here. The device writes that down as soon as the computer is open, so that it also counts if the app ends meanwhile, and asks when the session is over, without waiting for the 24 hours. So a new wallpaper, or one that isn't shared any more, arrives soon. One that is the same costs one short answer. This first visit doesn't wait for the 15 minutes either, because the computer may have made its picture during that session; if it fails, the next one waits again. All other limits stay: only in front, and the host gives a device ten pictures an hour. Any answer settles it until the next session.
- After a picture that was refused here, or that the app crashed on, always 24 hours. A session changes nothing about that.
- One computer after the other. Never while this device is opening a computer or has one open. If a person taps to open one, the visit ends first.
- Directly on the same network if possible, otherwise through the relay, by the same rule as for [opening](#opening). If the relay has no room, it tries again later.
- Not at all when wallpapers are turned off here, for this computer or for all.

**The picture**

- The fingerprint is SHA-256 of the picture file. If it equals `have`, the answer has no `size` and nothing follows. Without a `fingerprint` in the answer, the viewer deletes the wallpaper it has. Otherwise `size` is there, from 1 to 524,288 bytes, and the picture follows.
- The file is filled up with zeros to a multiple of 65,536 bytes and sent in pieces of 16,384. So somebody on the line learns only its rough size. The host sends the next piece only after the last one was confirmed. If the visit ends first, the viewer drops what it has.
- The picture is a baseline JPEG: 8 bits, sRGB, one or three colour components, at most 1280 pixels on its longer side. It has no other information in it: only the segments SOI, APP0, DQT, DHT, SOF0, DRI, SOS and EOI. The host always makes this file itself and never passes on the original. A plain colour is a small picture of that colour. With several screens it is the wallpaper of the main one, and of a moving one it is a still.
- The host shows only the wallpaper: no windows, icons, file names, widgets or notifications. If it can't get it like that, there is none.
- A Windows PC may add its own Start sign: a second picture of the same plain kind, exactly 96 by 96 pixels and at most 16,384 bytes, directly after the wallpaper in the same file. `sign` is its size in bytes and has to be smaller than `size`, which counts both, and so does the fingerprint. The sign is drawn on the bar's own colour: E8EDF4 when it is light, 202327 when it is dark. So a sign for the other bar is another picture with another fingerprint.
- The viewer splits the file there and checks both pictures in the same five steps. If one fails, it refuses both. It shows the sign only in the drawn bar of a computer that it draws as a Windows PC.
- `lightBar` says whether a Windows PC's bar is light, with or without a `sign`. It is for the drawn bar only, and means nothing for a computer with another system. It comes with every `fingerprint`, also with that of the picture the viewer has, because the bar can change without the picture. The viewer then keeps the picture and changes only the bar. A PC that can't find it out leaves it out. Left out always means light, never "as before".
- The PC draws the sign itself from what Windows has installed. It never takes it from the screen: the bar shows open programs and messages.

The host closes the connection on a `have` that isn't 32 bytes, or a wallpaperAck that doesn't fit what it sent. The viewer accepts only `hostAuth`, `denied`, `wallpaper` and `wallpaperData`, in that order. It closes on anything else, on a second wallpaper, a `fingerprint` that isn't 32 bytes, a `size` that is missing, not expected or outside the limits, a `sign` without a `size` or outside its limits, a `lightBar` without a `fingerprint`, a piece of another length, or one too many.

A picture that arrives whole but fails the checks below doesn't close the connection. The viewer shows the dark screen and remembers the fingerprint, so that it doesn't get the same one again.

The viewer trusts nothing in the picture. In this order, and away from the thread that reads the network:

1. The fingerprint fits the file, and what follows the file is zeros.
2. Our own small reader walks through the segments: only those named above, one SOF0, one SOS, both sides 1 to 1280, nothing after EOI. Anything else is refused before the decoder sees it.
   - No filling between segments. Every length fits the file and what the segment says about itself.
   - APP0 is optional: only directly after SOI, only `JFIF`, without a small picture inside.
   - DQT: 8-bit tables, numbers 0 to 3. DHT: numbers 0 and 1, codes that fit their lengths, and values a baseline picture can have. Tables come before SOS.
   - SOF0: 8 bits, one or three components with different ids, the first sampled 1 or 2 times each way, the others once.
   - SOS: all components in the order of SOF0, whose tables were all there before, and 0, 63, 0 at the end.
   - After SOS: at least one byte. An FF is followed by 00, by the restart marker that is next if DRI gave a distance, or by the D9 of EOI, and those are the last two bytes.
3. It writes down the fingerprint as "being tried". If the app crashes, it finds this at its next start and refuses that picture for good.
4. A decoder gets it as JPEG only: the system's, or one that is built without any unsafe code. It may use only as much memory as a picture of 1280 by 1280 needs. The size that comes out must be the one that was read in step 2. If it fails in any way, the picture is refused.
5. The pixels are drawn into a new picture, and only that one is stored. The file that arrived is never written to the disk.

**Older versions.** An older host doesn't say `wallpaper` in `hostAuth`, so the viewer closes at once, keeps the dark screen and asks again after 24 hours. When it opens that computer and `hostAuth` now says `wallpaper: true`, those 24 hours are over. An older viewer never asks. One that asks but wants a `sign` with every `lightBar` closes, and gets no new wallpaper from a Windows PC until it is updated. An unknown field in `hostAuth` is ignored, as always.

`vectors/wallpaper-v1.json` has a signed request, answers that the viewer must take or refuse, files that step 2 must take, and files it must refuse, with and without a Start sign. Every platform is tested against it.
