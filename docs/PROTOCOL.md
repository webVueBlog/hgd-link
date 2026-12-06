# Protocol

This is the cross-platform contract for HGD Link. The macOS implementation is
the reference; `app/Sources/RemoteCore/Protocol.swift` is authoritative. A
Windows implementation should reproduce these frames exactly.

## Ports

| Port | Transport | Purpose |
| --- | --- | --- |
| 17999 | TCP | control/auth/input/display/stats |
| 18000 | UDP | video |
| 18001 | TCP | file transfer + clipboard text/PNG |
| 18002 | UDP | audio (48 kHz stereo PCM) |

## TCP framing

Control and file TCP use:

```
u32 BE payloadLength
u8    messageType
bytes payload
```

`payloadLength` excludes the 5-byte header. Max frame is 16 MiB.
All multi-byte integers in payloads are big-endian.

## Message types

| Type | Value | Direction | Payload |
| --- | --- | --- | --- |
| hello | 0x01 | client → host | u16 version, string name, u16 videoPort, u16 audioPort |
| authChallenge | 0x02 | host → client | blob salt, string host name, u16 version |
| authResponse | 0x03 | client → host | 32-byte HMAC-SHA256(password, salt) |
| authResult | 0x04 | host → client | ok, legacy token, name, audio/clipboard flags, display list, v2 tokens + host proof |
| ping | 0x05 | client → host | timestamp |
| pong | 0x06 | host → client | timestamp |
| input | 0x10 | client → host | `RemoteInputEvent` |
| selectDisplay | 0x11 | client → host | u32 displayID |
| requestIDR | 0x12 | client → host | empty |
| clipboard | 0x20 | both | `ClipboardPayload` (now sent on file TCP) |
| fileHello | 0x21 | client → host | u64 token |
| fileBegin | 0x22 | sender → receiver | id, name, size |
| fileChunk | 0x23 | sender → receiver | id, bytes |
| fileEnd | 0x24 | sender → receiver | id |
| fileCancel | 0x25 | both | id |
| fileReady | 0x26 | host → client | ack for file channel |
| videoFormat | 0x30 | host → client | codec/width/height/parameter sets |
| videoReady | 0x31 | client → host | empty |
| audioConfig | 0x32 | host → client | enabled |
| displayList | 0x40 | host → client | list of displays |
| activeDisplay | 0x41 | host → client | u32 displayID |
| log | 0x50 | both | UTF-8 string |
| notice | 0x51 | both | UTF-8 string |
| kicked | 0x52 | host → client | reason |

## Authentication (v2)

Wire order:

1. Client connects to 17999 and immediately sends `hello`:
   `u16 version = 2`, UTF-8 `string name`, `u16 videoPort`, `u16 audioPort`.
2. Host sends `authChallenge`:
   `blob salt` (32 random bytes), `string hostName`, `u16 version` (echo 1 or 2).
3. Client sends `authResponse`: exactly 32 raw bytes,
   `HMAC-SHA256(key: password.utf8, message: salt)`.
4. Host compares in constant time, rate-limits failures, and enforces a
   10-second auth timeout.
5. On success, host sends `authResult`:
   - `u8 ok = 1`
   - `u64` legacy session token
   - `string` host name
   - `u8` audio enabled
   - `u8` clipboard enabled
   - `blob` display list
   - v2 only: `u64 videoToken`, `u64 audioToken`, `u64 fileToken`
   - v2 only: `blob` host proof (32 bytes)
   On failure: `u8 ok = 0`, `string` reason.
6. Video/audio UDP packets carry their own token. File TCP sends
   `fileHello(fileToken)` and waits for `fileReady`.

Host proof is:

```
HMAC-SHA256(password.utf8,
  salt || BE64(legacyToken) || BE64(videoToken) || BE64(audioToken) ||
  BE64(fileToken) || "HGD-HOST-PROOF-v2")
```

The client must reject an `authResult` that arrives before a challenge, and must
reject a v1 challenge after sending a v2 hello. This prevents a rogue host from
skipping the proof. The host still accepts v1 clients (single legacy token, no
host proof) for compatibility; a v2 client never silently downgrades.

The connection code is a **125-bit, 29-character grouped code** for new installs.
Legacy 6-digit codes are rotated when v1.2.3 first starts. The protocol is **not
encrypted**; use only on trusted networks/VPN.

## Input events

`RemoteInputEvent` is a 1-byte type followed by fields:

| Type | Event | Fields |
| --- | --- | --- |
| 0 | mouseMove | f64 x, f64 y (0…1 normalized) |
| 1 | mouseMoveRelative | f64 dx, f64 dy (remote pixels) |
| 2 | mouseButton | u8 button (0 left,1 right,2 middle), bool down, u8 clickCount |
| 3 | scroll | f64 dx, f64 dy |
| 4 | key | u16 keyCode, bool down, u8 flags |
| 5 | flags | u8 flags |

Flags bits: shift=0, control=1, option=2, command=3, capsLock=4, function=5.

The host injects absolute moves into the active display bounds, clamps to the
display, applies accumulated scroll deltas, tracks pressed buttons/keys, and
releases everything on session teardown.

## Video UDP

30-byte header, all big-endian:

```
u32 magic      "HGDV" = 0x48474456
u8  version    = 1
u8  flags      bit0 = keyframe
u32 frameID
u64 ptsMicros
u16 chunkIndex
u16 chunkCount
u64 token
```

Payload follows, max 1400 bytes per packet. The client reassembles by frameID,
discards frames older than the last delivered frame, drops incomplete frames,
and requests a fresh IDR (throttled 0.4 s). The host caches the last IDR and
can resend it for static screens.

## Audio UDP

26-byte header:

```
u32 magic      "HGDA" = 0x48474441
u8  version    = 1
u8  flags      = 0
u32 seq
u32 frames     (PCM frames per packet)
u16 chunkIndex
u16 chunkCount
u64 token
```

Payload is 48 kHz stereo float32 little-endian, **planar**: all left-channel
samples first, then all right-channel samples. Payload length is
`frames * 2 * 4`; a chunk may split mid-sample. The client prebuffers 3 packets,
caps the queue at 200 ms, and drops rather than growing latency.

## File / clipboard channel

The client opens a second TCP connection to 18001 after control auth:

1. Client sends `fileHello` with the v2 `fileToken` (legacy token for v1).
2. Host validates and replies `fileReady`.
3. File transfers use `fileBegin` (id, sanitized name, size),
   `fileChunk` (128 KiB), `fileEnd`, `fileCancel`.
4. Clipboard text/PNG is sent as `clipboard` frames on this same TCP, so large
   images cannot block input on the control connection.

The receiver enforces an 8 GB/file cap, at most 8 concurrent incoming files, and
`received == declared size`. Files are created with `O_EXCL` (no symlink
follow), permission 0600, and a `com.apple.quarantine` xattr. There is no
SHA-256 field on the wire yet; a truncated/overlong transfer is rejected. The
file channel has backpressure (`pendingBytes`), retries the first message, and
cancels/cleans partial files on disconnect. The host can reject all file
receives with its `allowIncomingFiles` setting.

## Video format

`videoFormat` carries codec, width, height, and parameter sets (VPS/SPS/PPS or
SPS/PPS). The client builds a `CMVideoFormatDescription` and signals
`videoReady`; the host then sends frames. A cached IDR is flushed on ready or
on a forced fresh IDR for a static screen.

## Display switching

Host sends `displayList` and `activeDisplay`. Client can send `selectDisplay`;
host restarts the capture/encode pipeline with the new display and updates the
active display. Input injection uses the selected display's bounds.

## Compatibility

- TCP `hello`/`authChallenge` carry a version; v2 requires host proof and
  per-channel tokens. v2 clients reject v1 hosts instead of silently
  downgrading; v2 hosts still accept v1 clients with one legacy token.
- UDP headers carry version 1; reject mismatches.
- Unknown TCP message types are ignored.
- Tokens are per-session; re-auth on reconnect.
- `kicked` is an empty payload; the notice arrives separately.
- This document describes protocol v2 (HGD Link 1.2.3).
