# RemoteDesk protocol, version 1

TCP, port 47110. Integers are big endian. `|` joins bytes. Text labels are UTF-8 with no terminator. **Viewer**: the device in your hands. **Host**: the computer being opened.

`vectors/handshake-v1.json` pins the handshake and first frames. An implementation must reproduce it exactly.

## Discovery

Hosts advertise `_remotedesk._tcp` over Bonjour. TXT `id` is the first 16 bytes of SHA-256(host key), lowercase hex. It is a hint for matching a list entry, never proof.

## Handshake

| | From | Bytes |
|---|---|---|
| 1 `hello` | viewer | `"RDSK"` `\|` `01` `\|` SHA-256(`"remotedesk commit v1"` `\|` `reveal`) |
| 2 `answer` | host | `"RDSK"` `\|` `01` `\|` X25519 public key (32) `\|` nonce (32) |
| 3 `reveal` | viewer | X25519 public key (32) `\|` nonce (32) |

The host must check `reveal` against the commitment. Keys and nonces are fresh for every connection.

- `transcript` = SHA-256(`"remotedesk handshake v1"` `|` hello `|` answer `|` reveal)
- Keys: HKDF-SHA256, input = X25519 shared secret, salt = `transcript`, 32 bytes, info = `"remotedesk viewer-to-host v1"` or `"remotedesk host-to-viewer v1"`
- Pairing code: the same HKDF, info `"remotedesk code v1"`, 8 bytes as an integer mod 1,000,000, shown as six digits

The commitment is why six digits are enough: someone in the middle must choose keys before knowing the other side's, so they get one blind guess in a million.

## Frames

`length u32 | ChaCha20-Poly1305(type u8 | payload)`. `length` counts ciphertext plus the 16-byte tag and is the associated data. The nonce is four zero bytes `|` a u64 counter starting at 0 in each direction. Any failure closes the connection. The limit is 64 KiB before `accepted`, 32 MiB after. Unknown types are ignored.

Payloads are JSON unless noted. Bytes in JSON are standard base64.

## Opening

Keys are P-256, X9.63 uncompressed (65 bytes). Signatures are ECDSA over SHA-256, raw `r|s` (64 bytes).

| Type | From | Payload |
|---|---|---|
| 1 hostAuth | host | `name`, `key`, `signature` over `"remotedesk host v1"` `\|` transcript |
| 2 pairRequest | viewer | `name`, `key` |
| 3 pairConfirm | viewer | `signature` over `"remotedesk pair v1"` `\|` transcript `\|` host key |
| 4 unlock | viewer | `key`, `signature` over `"remotedesk unlock v1"` `\|` transcript `\|` host key |
| 5 accepted | host | empty |
| 6 denied | host | `reason`: `unknownDevice`, `pairingClosed`, `declined`, `badSignature` |

1. The host sends `hostAuth`. The viewer verifies it, and that the key is the one it stored, **before prompting the user**.
2. Known host: the viewer sends `unlock`. New host: `pairRequest`, both screens show the code, the viewer sends `pairConfirm` once its user says it matches, and the host's user allows it.
3. The host sends `accepted`. Nothing about the screen may be captured or sent earlier.

**Viewer key rule:** it must live in hardware that demands biometrics, or the device passcode as fallback, for every signature. Secure Enclave with user presence; Windows Hello; Android Keystore with per-use authentication. No caching.

## Session

| Type | From | Payload |
|---|---|---|
| 16 videoConfig | host | `codec` (`hevc`), `width`, `height`, `parameterSets` (VPS, SPS, PPS). Sent before every keyframe |
| 17 videoFrame | host | binary: `sequence u32 \| flags u8` (bit 0 keyframe) `\|` NAL units, each with a u32 length |
| 18 videoAck | viewer | `sequence`. The host keeps at most 3 unconfirmed |
| 19 keyframeRequest | viewer | empty |
| 32 pointer | viewer | `x`, `y` from 0 to 1, top left origin |
| 33 button | viewer | `x`, `y`, `button` (0 left, 1 right, 2 middle), `down`, `clicks`, `modifiers` |
| 34 scroll | viewer | `dx`, `dy`, `precise` (pixels, else lines), `modifiers` |
| 35 key | viewer | `usage` (USB HID page 7), `down`, `isRepeat`, `modifiers` |
| 36 releaseAll | viewer | empty. Release every held key and button |
| 48 ping, 49 pong | viewer, host | any bytes, echoed |

`modifiers`: 1 shift, 2 control, 4 option/alt, 8 command/Windows, 16 caps lock, 32 fn. The host also releases everything when the connection ends.
