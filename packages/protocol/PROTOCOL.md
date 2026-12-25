# Tiptop protocol, version 1

TCP, port 47110. Integers are big endian. `|` joins bytes. Text labels are UTF-8 with no terminator. **Viewer**: the device in your hands. **Host**: the computer being opened.

`vectors/handshake-v1.json` pins the handshake and first frames. An implementation must reproduce it exactly.

## Discovery

TXT `look` is a drawing hint, `kind-shape`, such as `laptop-pro`. Ignore it if unknown.

Hosts advertise `_tiptop._tcp` over Bonjour. TXT `id` is the first 16 bytes of SHA-256(host key), lowercase hex. It is a hint for matching a list entry, never proof.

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
| 1 hostAuth | host | `name`, `key`, optional `look`, `signature` over `"tiptop host v1"` `\|` transcript |
| 2 pairRequest | viewer | `name`, `key` |
| 3 pairConfirm | viewer | optional `deviceKey`, `pin`; `signature` over `"tiptop pair v1"` `\|` transcript `\|` host key |
| 4 unlock | viewer | `key`, optional `deviceKey`, `pin`; `signature` over `"tiptop unlock v1"` `\|` transcript `\|` host key |
| 5 accepted | host | optional `pin`, only after `unlock` or `pairConfirm` |
| 6 denied | host | `reason`: `unknownDevice`, `pairingClosed`, `declined`, `badSignature`, `pinNotSet`, `pinLocked` |
| 7 pinRequest | viewer | `key` (the viewer key), `signature` by the device key over `"tiptop pin request v1"` `\|` transcript `\|` host key |
| 8 pinChallenge | host | `salt` (16), `rounds` |
| 9 pinProof | viewer | `proof` = signature by the PIN key over `"tiptop pin v1"` `\|` transcript `\|` host key |
| 10 pinWrong | host | `left`, tries left, never 0: the last wrong try gets `denied`. The viewer may send another `pinProof`, or `unlock` |

Names from the other side lose control and format characters and are cut to 48 characters before anyone sees them.

1. The host sends `hostAuth`. The viewer verifies it, and that the key is the one it stored, **before prompting the user**.
2. Known host: the viewer sends `unlock`. New host: `pairRequest`, both screens show the code, the viewer sends `pairConfirm` once its user says it matches, and the host's user allows it.
3. The host sends `accepted`. Nothing about the screen may be captured or sent earlier.

**Viewer key rule:** it must live in hardware that demands biometrics, or the device passcode as fallback, for every signature. Secure Enclave with user presence; Windows Hello; Android Keystore with per-use authentication. No caching.

### The PIN

The fallback when the biometric prompt is dismissed or can't be used. Six digits, the same on all of the owner's devices. Typed every time, never saved or pre-filled.

- PIN key = a P-256 private key, whose 32 bytes are PBKDF2-HMAC-SHA256(PIN, `salt`, `rounds`). New PINs use a random salt and 600,000 rounds.
- `pin` in the messages above is `salt`, `rounds`, `publicKey`, `changed`. `changed` is a number: seconds since 2001-01-01 00:00 UTC, with a fraction. Read and write it without losing a digit, because the newest wins. A record is ignored unless `salt` is 16 bytes and `rounds` is 1,000 to 5,000,000. It can check a PIN but not replace one. Six digits can still be guessed from it with enough computing, so it travels only inside the encrypted channel, only between paired devices, and only next to a biometric signature. Opening by PIN never carries it. The newest `changed` wins; more than 5 minutes in the future is refused, and a new PIN is always dated after the one it replaces.
- When pairing, the viewer refuses `accepted` until its user has confirmed the code.
- When pairing, the host's answer counts only for the code its user compared, not for whoever asks by the time it is given.
- The viewer sends a proof only if the challenge matches its own `salt` and `rounds`. Otherwise it stops and tells its user to open once with the biometric, which also matches the PINs.
- The PIN is never enough alone. `pinRequest` must be signed by the device key learned when that device paired or last used the biometric.
- The host counts a try **on disk before checking it**. After 5 wrong tries the PIN is off there until a biometric unlock or a newer PIN arrives.
- Stored encrypted with a key bound to the device's own hardware.
- **The lock of the phone apps** checks the PIN on the phone alone: a signature by the PIN key over `"tiptop app lock v1"` and 32 fresh random bytes, checked against the phone's own record. Nothing is sent. The phone counts the tries itself, also on disk first, and the biometric or the phone's passcode clears them. This opens only the app. Opening a computer asks again, and there the computer counts.

**Why not a PAKE:** the viewer proves who the host is, and that it holds this same PIN's record, before sending a proof. So a proof only reaches a computer that could already check guesses. A PAKE would hide the PIN from strangers, and strangers never get that far. An outside reviewer should confirm this before release.

**Known limit:** other software running as the same user on a trusted computer can read what this app stores, use the device key, and guess the six digits from the record. That is slow, but possible, and it must be closed before release. Phones keep apps apart by themselves. On computers:

- **Mac:** the keys are in the data-protection keychain, under the app's own access group. Older versions kept them in files; the first start after the update moves them. A signed test program with keys of its own does this correctly in the real keychain (`make test-keychain`); the app itself has not yet done it with real keys, so the limit stands until then. Even after that, a copy of the old files, made before the update or in a backup, keeps working on that Mac.
- **Windows:** not closed.

**The lists on a Mac.** The devices, the computers, the account, the PIN and whether the Mac can be opened at all stay files, but one keychain item holds a fingerprint of each: SHA-256 over `tiptop list v1|`, the file's name, `|` and its contents. A file that doesn't fit is refused, whether it was changed, made up, swapped, older or is missing. Then the app doesn't start: nobody can open the Mac, and only its owner, with their biometric or password, can set the refused lists up again. They start empty, and when the account was one of them, the devices it brought go too.

A change is written to a second file first, and counts from the moment the keychain item is replaced. Cut off before that, the old list counts; after it, the new one. If a removal can't be written to the disk, the fingerprint changes all the same, so the old list is refused rather than used.

What this doesn't do:

- The first start writes down the fingerprints of all files it finds, keys and lists, before anything else, and takes them for those of an older version. Later only those files count, also when that start is cut off. What other software changed before that moment stays, in two ways, and nothing shows it.
  - On a Mac with an older version, it can change the lists before the update. Look through the list of devices after updating.
  - On a Mac that never ran Tiptop, it can put a whole older version there: keys it made itself in this Mac's chip, lists, an account and a PIN. Then the attacker has chosen this Mac's own identity and keeps a copy of its device key, so it can pretend to be this Mac, for good. It has also chosen who may open the Mac, and can have turned hosting on. The key that opens other computers still asks for a person each time.

  Only the owner's own Macs have files of an older version. The code that moves them is one file, `OldFiles.swift`, and has to be deleted before the first public release. This limit goes with it.
- Other software can still damage or delete the files. That opens nothing, but the owner has to set the lists up again. For the one that says whether the Mac can be opened, there is nothing to set up: hosting is simply off until the owner turns it on. If the app is closed before turning it off could be saved, an exact copy of the file put back before the next start turns hosting on again.
- When a removal can't be written to a file, because the disk is full or somebody locked it, the keychain keeps that whole list until its next change. When the keychain fails too, the removal counts while the app runs. The app tries again every 10 seconds and shows that until it works. If the app or the Mac stops before that, the removed device is trusted again, unless the account's server tells this Mac once more.
- Two copies running at once could save over each other's lists, so a copy that finds another one running, also an older version, doesn't start. It tries again by itself until the other one is gone. This was not tried with two real copies.
- Until a key of an older version has moved, its file goes to the chip. Damaged key data has crashed a whole Mac, and the app can't tell a changed byte from a good key. It refuses what clearly isn't a key, and writes down which key the chip is about to get. That note stays until the app has run for 30 seconds with all keys, because the Mac can go down a moment after the chip's answer. If the Mac restarts before that, or the chip gives an answer the app doesn't know, the key isn't handed over again until a person says so. While the chip only says that the Mac is locked, it gets the key three times at most, and not again after a restart. So one damaged file should crash the Mac once, not at every start. A crash later than those 30 seconds isn't recognised. Other software can delete the note, or crash the chip by itself without Tiptop. This was only tested with a pretend chip.
- When the keychain doesn't answer, the app doesn't start, and nobody can open the Mac until it does. It changes nothing meanwhile, and never uses files instead. It tries again by itself: after 2, 5, 15 and 30 seconds, then every minute, and when the Mac wakes or is unlocked. A refused list is never tried again by itself.
- If the power fails just after a change, macOS may lose the keychain's part of it. Then the list from before the change counts again. This is untested.

Adding a device, turning on hosting, and setting the PIN each need the owner's biometric or system password on that computer.

## Session

| Type | From | Payload |
|---|---|---|
| 16 videoConfig | host | `codec` (`hevc` or `h264`), `width`, `height`, `parameterSets` (VPS, SPS, PPS; without the VPS for `h264`). Sent before every keyframe |
| 17 videoFrame | host | binary: `sequence u32 \| flags u8` (bit 0 keyframe) `\|` NAL units, each with a u32 length |
| 18 videoAck | viewer | `sequence`. The host keeps at most 3 unconfirmed |
| 19 keyframeRequest | viewer | empty. The host answers even if its screen is still |
| 20 videoRequest | viewer | `codecs`: what the viewer can show, best first. See below |
| 21 noPicture | host | `reason`: `notAllowed` (the system there doesn't let Tiptop see the screen) or `failed`. An unknown one counts as `failed`. The host then closes the connection, and the viewer says why |
| 32 pointer | viewer | `x`, `y` from 0 to 1, top left origin |
| 33 button | viewer | `x`, `y`, `button` (0 left, 1 right, 2 middle), `down`, `clicks`, `modifiers` |
| 34 scroll | viewer | `dx`, `dy`, `precise` (pixels, else lines), `modifiers` |
| 35 key | viewer | `usage` (USB HID page 7), `down`, `isRepeat`, `modifiers` |
| 36 releaseAll | viewer | empty. Release every held key and button |
| 37 clipboard | both | `text`, at most 1,000,000 bytes. Never sent for items marked concealed by password managers |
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

**Never waiting for ever.** After opening, a viewer that has got nothing of a picture for 15 seconds ends the session, also when its pings are answered. Pieces of a large message that are still arriving count, for at most 2 minutes. These 15 seconds end with the first picture that arrives in a codec the viewer asked for, whether or not its decoder can then show it. So an app also ends the session when it can't show any picture for 15 seconds after that. There too, pieces that are still arriving count, because the next picture may be the one that works. The 2 minutes are for both together. When it then asks for another codec, both start once more, only once in a session. After a failure of its decoder a viewer needs a keyframe, and the one it asked for may never come. It asks again when nothing large arrived for 2 seconds, but only if it heard something at least a second after its last request, because on a silent line they would pile up. When a keyframe it asked for has been missing for 15 seconds, it ends the session, because the old picture looks live. Time in which the host is silent doesn't count for that, and it starts anew with each piece of a large message. During opening it gives the host 15 seconds for each answer that needs no person. A host tries a picture again that its encoder dropped, unless there is a newer one: after 0.1 seconds, at most 20 times and for about 5 seconds in all.

**Choosing the codec.** Every host can make `h264` and every viewer can show it. `hevc` looks better at the same size, so a host sends it unless told otherwise. A viewer that can't show `hevc`, such as a Windows PC without Microsoft's HEVC extension, sends `videoRequest` as its first message after opening. The host then uses the first codec on the list that it can make, starting with a new videoConfig and a keyframe, and ends the session if there is none. Pictures sent before that are still `hevc`: the viewer confirms them without showing them. Hosts up to 0.26.1223 ignore the message and keep sending `hevc`, so a viewer that still gets it after 5 seconds says that Tiptop on that computer needs an update.

H.264 pictures are at most 4096 x 2304. Hosts scale bigger screens down for it.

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
