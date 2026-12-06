# Architecture

HGD Link is a macOS remote-desktop app with a low-latency, LAN-first design.
The same app can act as a **host** (capture/encode/input injection) and a
**client** (decode/render/input capture). Windows will be a separate
implementation using the same protocol; see [WINDOWS.md](WINDOWS.md).

## Process model

One macOS app process contains:

- `HostViewModel` + `HostService` (host role)
- `ClientViewModel` + `ClientService` (client role)
- AppKit/SwiftUI UI
- Optional `SelfControlController` (same-Mac bridge)

The two roles can run at the same time in one process (e.g. same-Mac testing),
or in two app instances.

## Data flow

```
HOST
  ScreenCaptureKit ──video frames──▶ VideoEncoder (VideoToolbox)
                                         │ encoded frames
                                         ▼
                                   UDP fragmenter (1400 B)
                                         │
                                   UDP :18000
                                         │
  AudioCaptureEncoder ──PCM────────▶ UDP :18002
  InputInjector ◀── TCP control :17999 ── RemoteInputEvent
  FileReceiver  ◀── TCP file :18001 ───── file chunks
  ClipboardSync ◀── TCP file :18001 ───── clipboard text/PNG

CLIENT
  UDP :18000 ──▶ frame reassembly ──▶ VideoDecoder (VideoToolbox)
                                         │ CVPixelBuffer
                                         ▼
                              AVSampleBufferDisplayLayer
  UDP :18002 ──▶ AudioPlayer (AVAudioEngine)
  TCP control ──▶ auth/input/display/stats
  TCP file ─────▶ FileSender/Receiver + clipboard images
```

## Queues / concurrency

| Queue | Owner | Work |
| --- | --- | --- |
| `hgd.capture.video` | CaptureEngine | SCStream screen samples |
| `hgd.capture.audio` | CaptureEngine | SCStream audio samples |
| `hgd.host.video` | HostService | encode callbacks, fragmentation |
| `hgd.host.control` | HostService | auth, input, file, clipboard, stats |
| `hgd.client.control` | ClientService | auth, control messages, file |
| `hgd.client.video` | ClientService | UDP reassembly, decode |
| `hgd.client.audio` | ClientService | UDP audio, player |
| `hgd.input.injector` | InputInjector | serialized CGEvent injection |
| main | UI | video layer enqueue, SwiftUI state |

The UI is updated from the main thread; network/decode work stays off it.
`VideoFrameSink` bridges decoded frames to `AVSampleBufferDisplayLayer`.

## Modules

### RemoteCore

- `Protocol.swift` — message types, framing, auth, clipboard payloads,
  `VideoPacketHeader` (30 B), `AudioPacketHeader` (26 B), display info,
  quality presets, input events.
- `ByteIO.swift` — big-endian `ByteReader`/`ByteWriter`.
- `Sockets.swift` — `TCPConnection`, `TCPServer`, `UDPChannel`, `TCPClient`,
  display enumeration, friendly network errors.
- `CaptureEngine.swift` — ScreenCaptureKit capture, own-window exclusion,
  permission helpers.
- `VideoEncoder.swift` — VideoToolbox HEVC/H.264 hardware encoder, realtime,
  no B-frames, bitrate limits, keyframe forcing.
- `VideoDecoder.swift` — hardware decode, format description caching,
  `CMSampleBuffer` creation for display.
- `AudioPipeline.swift` — 48 kHz stereo converter/encoder, player with
  prebuffer, queue cap, volume/mute, device-change recovery.
- `FileTransfer.swift` — 128 KB chunks, backpressure, cancel, path sanitize,
  unique names, cleanup.
- `ClipboardSync.swift` — text/PNG polling, echo suppression, size limits.
- `InputInjector.swift` — CGEvent injection, absolute/relative pointer,
  buttons, drag, scroll accumulation, flags, pressed-key release, event tag.

### HGDRemote (macOS app)

- `AppDelegate` — window, menu bar, persistence.
- `Models` — `HostViewModel`, `ClientViewModel`, permission polling, state.
- `Views/HostPane`, `ClientPane`, `VideoStage`, `Components` — UI.
- `VideoStage` — `DisplayLayerView`, `VideoFrameSink`, `InputCaptureView`
  (pointer mapping, click/drag/scroll/key events, local cursor, focus handling).
- `SelfControl` — same-Mac bridge: hides the client window, installs a
  CGEvent tap, forwards physical mouse through the host, lets tagged injected
  events pass, `⌃⌘Q` exit.
- `SelfTest` — end-to-end harness (`--self-test`).
- `EncoderBench` — hardware encoder throughput (`--encoder-bench`).

## Protocol summary

See [PROTOCOL.md](PROTOCOL.md) for the cross-platform details.

- Control/file TCP framing: `u32 BE payload length`, `u8 type`, payload.
  Max frame 16 MiB.
- Auth: host sends `authChallenge` with salt/name; client returns
  `authResponse` = HMAC-SHA256(password, salt) (32 bytes); host replies
  `authResult` with UDP/file token, host name, capabilities, display list.
- Video: UDP, `VideoPacketHeader` 30 B (magic `HGDV`, version, keyframe flag,
  frameID, pts µs, chunk index/count, token), payload chunks of 1400 B.
- Audio: UDP, `AudioPacketHeader` 26 B (magic `HGDA`, version, seq, frames,
  chunk index/count, token), PCM chunks.
- Input: `RemoteInputEvent` type byte + fields (mouse move normalized,
  relative move, button, scroll, key, flags). See Protocol.swift.
- File: separate TCP, `fileHello` + token, then `fileBegin/Chunk/End/Cancel`,
  `fileReady` ack. Clipboard text/PNG is also sent on this channel so a 12 MiB
  image cannot block input.
- Heartbeats: ping/pong; host evicts sessions after 12 s of inactivity.

## Key design decisions

- **UDP video, TCP control/file**: loss of a video frame must not block input.
- **No B-frames, realtime encoder**: low latency over compression efficiency.
- **IDR recovery**: incomplete frames are dropped; client requests IDR
  (throttled 0.4 s); host caches the last IDR for static screens.
- **Frame drop rather than queue growth**: only the newest frames matter.
- **Separate file channel**: file transfer and large clipboard payloads do not
  sit in front of input on the control stream.
- **Event tagging**: host-injected events carry a marker so a co-located
  client can distinguish them from physical input and avoid feedback loops.
- **TCC-aware permission UX**: no automatic system prompts; preflight/poll,
  show the current app path, offer relaunch.
- **Ad-hoc signing**: convenient for contributors, but every rebuild changes
  the CDHash and resets TCC; a stable signing identity is a roadmap item.

## Known technical debt

- `HostService` (~1.37k lines) and `ClientService` (~1.19k lines) are monoliths;
  split into session/video/audio/file/input coordinators.
- `InputCaptureView` and `SelfControlController` share the dispatcher but still
  duplicate pointer mapping; extract a shared mapper.
- Video reassembly allocates `[Data?]` per frame and copies chunks; use a
  preallocated buffer pool.
- UDP has no FEC/retransmission or adaptive bitrate; packet loss triggers IDR.
- 21 unit tests cover protocol/file/clipboard/encode-credit; reassembly,
  injector release, and handshake transcripts are still missing.
- UDP/control are not encrypted; HMAC + v2 host proof + per-channel tokens only.
  Trusted LAN only.
- No host approval/trusted-device flow; takeover is not host-confirmed.
- `DisplayInfo` does not carry display origin; self-control is limited to the
  main display.
- Ad-hoc signing/TCC; stable signing + notarization are not done.

## Testing

- `--self-test`: host + client in one process, loopback; video, audio, files,
  display switch, input (mouse/double/drag/right/middle/scroll/modifiers/
  keyboard), reconnect, clipboard, auth throttling.
- `--encoder-bench`: hardware encode/decode throughput at 1080p/1440p/4.7 MP.
- CI: the prepared workflow runs `swift test` + `swift build -c release`; it is
  not enabled, and hosted runners cannot grant TCC for the self-test.
- Manual: two Macs, Intel/Apple Silicon, multi-display, audio devices,
  permission flows, network loss.

## Code map

```
app/Sources/RemoteCore/    cross-cutting protocol, transport, media, input
app/Sources/HGDRemote/     macOS app + UI + self-test
app/Tools/                 icon generation, screen churn
app/build.sh               release build + .app assembly + ad-hoc sign
app/install.sh             /Applications install + LaunchServices/Spotlight
index.html, styles.css     public site / acceptance dashboard
docs/                      architecture, protocol, acceptance, Windows, roadmap
```
