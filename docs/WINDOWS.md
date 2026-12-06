# Windows port — host + client full parity

Status: **planned / not built, not tested, no installer.** This document is the
implementation contract for contributors. Do not publish a Windows download
until it builds and passes the test matrix on a real Windows 10/11 machine.

## Goal

A Windows implementation with the same capabilities and protocol as the macOS
app:

- Windows **client**: connect to a macOS or Windows host; decode/render video;
  send mouse/keyboard; audio playback; files; clipboard; multi-display.
- Windows **host**: capture the Windows desktop; hardware encode; send video;
  system audio; inject input; files; clipboard; multi-display; session/auth.

Both roles must interoperate with the macOS implementation. The wire protocol
is defined in [PROTOCOL.md](PROTOCOL.md); the macOS source is the reference.

## Non-goals for the first Windows release

- Linux host/client
- Internet relay/NAT traversal
- UAC secure-desktop input injection (Windows blocks synthetic input into the
  secure desktop; this is a platform limitation)
- Mobile clients

**Do not treat the current unencrypted protocol as the Windows security model.**
Protocol v2 adds a 125-bit pairing code, host proof, and per-channel tokens, but
it is still plaintext. Transport encryption and host approval are prerequisites
for a public Windows build, not optional future work; see SECURITY.md.

## Required environment

- Windows 10/11 x64 or ARM64
- Visual Studio 2022 (Desktop C++ or .NET desktop workload) + Windows SDK
- A second machine for two-end testing (macOS host ↔ Windows client and
  Windows host ↔ macOS client)
- Optional: a code-signing certificate for release (Authenticode); unsigned
  builds will trigger SmartScreen

The current project maintainer does not have a Windows machine/VM; this is why
the Windows tab on the site says “待构建”. Contributors with Windows hardware
are the critical path.

## Recommended stack

Pick one and keep it consistent:

1. **C++20 + Win32/WinUI 3 (C++/WinRT)** — lowest-level control, direct
   DXGI/Media Foundation/WASAPI; best for the host.
2. **C#/.NET 8 + WinUI 3 or WPF** — faster UI iteration; P/Invoke for
   DXGI/MF/WASAPI/SendInput; good for the client.
3. **Rust + windows-rs + a UI toolkit** — memory safety; more work for media.

A mixed approach is acceptable: C++ media core + C# UI via a C ABI, but avoid
an unnecessary IPC layer in the hot path.

## Host API mapping (macOS → Windows)

| macOS | Windows |
| --- | --- |
| ScreenCaptureKit | DXGI Desktop Duplication API (or Windows.Graphics.Capture) |
| VideoToolbox HEVC/H.264 encode | Media Foundation hardware H.264/HEVC MFT (`MF_READWRITE_ENABLE_HARDWARE_TRANSFORMS`), or NVENC/AMF/QSV with a fallback |
| VideoToolbox decode | Media Foundation decoder + D3D11 texture |
| AVSampleBufferDisplayLayer | D3D11 swap chain / Media Foundation EVR / WinUI `SwapChainPanel` |
| CoreAudio/AVAudioEngine loopback | WASAPI loopback capture (48 kHz stereo float) |
| CGEvent injection | `SendInput` (mouse/keyboard); low-level hooks for capture |
| NSPasteboard | Win32 Clipboard API (`CF_HDROP`/`CF_DIB`/PNG) |
| `CGDisplay` enumeration | `EnumDisplayMonitors`, `DXGI_OUTPUT_DESC`, per-monitor DPI |
| NSScreen coordinate flip | Windows uses top-left physical pixels; convert DPI/logical coordinates carefully |

### Capture

- Use DXGI Desktop Duplication per output. Handle `DXGI_ERROR_ACCESS_LOST`
  (display mode change, secure desktop, GPU reset) by reinitializing.
- Exclude the app's own windows from the capture where possible (Windows 10
  2004+ `SetWindowDisplayAffinity(WDA_EXCLUDEFROMCAPTURE)` on the overlay, or
  crop the app window).
- Support HDR/10-bit by converting to 8-bit NV12/BGRA for the encoder; keep
  the first release SDR.
- Frame pacing: capture at the requested FPS; drop rather than queue.

### Encoding

- Media Foundation hardware MFT for H.264/HEVC; configure low-latency:
  no B-frames, realtime, CBR/VBR with a bitrate cap, GOP ~2 s.
- Convert BGRA to NV12 on GPU where possible (Video Processor MFT).
- Fall back to software encoder if hardware is unavailable; surface it in the
  UI.
- Match the macOS quality presets and bitrate table (8/16/30/60 Mbps base,
  scaled by FPS).

### Audio

- WASAPI loopback on the default render device; 48 kHz stereo float.
- Handle device changes (`IMMNotificationClient`) by rebuilding the capture.
- Send the same 26-byte audio header and PCM payload; the macOS client already
  plays it.

### Input injection

- `SendInput` for absolute/relative mouse, buttons, wheel, keyboard.
- Absolute coordinates: normalize to the selected monitor's virtual-screen
  rectangle; account for per-monitor DPI and multi-monitor origins.
- UIPI: a non-elevated process cannot inject into elevated windows. Document
  this; do not silently fail. Offer “run as administrator” for the host if the
  user needs elevated targets.
- Secure desktop (UAC/login) cannot be controlled by SendInput; document.
- Track pressed buttons/keys and release on disconnect/focus loss.
- Scroll: accumulate fractional deltas; use `MOUSEEVENTF_WHEEL/HWHEEL`.

## Client API mapping

| macOS | Windows |
| --- | --- |
| VideoToolbox decode | Media Foundation H.264/HEVC decoder |
| AVSampleBufferDisplayLayer | D3D11 swap chain / WinUI SwapChainPanel |
| AVAudioEngine player | WASAPI render (48 kHz stereo float), prebuffer 3 packets, cap 200 ms |
| NSEvent capture | Low-level mouse/keyboard hooks or Raw Input; capture only when the client window is focused |
| CGWarpMouseCursorPosition | `SetCursorPos`/`ClipCursor` for relative mode; hide cursor over video |
| NSPasteboard | Win32 Clipboard |
| FileManager | Win32 file APIs; sanitize names; unique names; cleanup |

## Threading

- Capture/encode on a dedicated media thread; never block the UI.
- A serialized input injection queue on the host.
- Separate UDP receive threads for video/audio; a control TCP thread.
- Use bounded queues; drop old video frames rather than growing latency.
- Decode/render on a dedicated thread; present on the UI/render thread.

## Milestones

1. **Protocol client skeleton** — TCP framing, auth, message types, control
   heartbeat, display list; connect to macOS host; log messages.
2. **Video receive/decode/render** — UDP reassembly, MF decode, D3D11 render,
   window; 1080p60 first.
3. **Input client** — mouse/keyboard capture, normalized coordinates, buttons,
   wheel, modifiers; verify against macOS host.
4. **Audio + clipboard + files** — WASAPI playback, clipboard text/PNG, file
   send/receive on the file channel.
5. **Windows host capture/encode** — DXGI duplication, MF encode, UDP send;
   verify with the macOS client.
6. **Windows host input/audio/files** — SendInput, WASAPI loopback, clipboard,
   file receiver.
7. **Full parity and polish** — multi-monitor, DPI, reconnect, takeover,
   permission UX, installer, signing, performance.
8. **Test matrix** — Windows 10/11 x64/ARM64, NVIDIA/AMD/Intel/Qualcomm,
   macOS 14–26, wired/Wi-Fi, multi-monitor, audio devices, elevated targets.

## Test matrix

| Test | Windows client | Windows host |
| --- | --- | --- |
| Auth success/failure/rate limit | required | required |
| 1080p60 / 1440p60 / 4K60 | required | required |
| 120 fps (if display supports) | best effort | best effort |
| Mouse absolute/relative/buttons/drag/wheel | required | required |
| Keyboard/modifiers/Caps Lock | required | required |
| Focus loss releases input | required | required |
| File upload/download/cancel/reconnect | required | required |
| Clipboard text/PNG | required | required |
| Audio playback/capture/device change | required | required |
| Multi-monitor + DPI | required | required |
| UAC/elevated target limitation | documented | documented |
| Reconnect/takeover/heartbeat | required | required |

## Packaging and signing

- Installer: MSIX or Inno Setup; include x64 and ARM64 builds (or separate).
- Authenticode sign the installer and binaries for release; unsigned builds
  will warn.
- Do not bundle codecs with unclear licensing; prefer OS Media Foundation
  codecs and document hardware requirements.
- Publish only after the test matrix passes and a real Windows download exists.
  The site's Windows card must not link a placeholder.

## How to contribute

- Open/claim the Windows tracking issue; state your Windows version, GPU, and
  whether you can test both directions.
- Start with milestone 1 (protocol client) or the DXGI capture spike; both are
  independently testable.
- Keep the wire format identical; add protocol tests against the macOS host.
- Windows-specific code goes in a separate `windows/` folder with its own
  README/build instructions; do not mix it into the Swift package.
- Report blockers honestly; “builds on my machine” is not “parity tested”.

## Current status

- No Windows code in this repository yet.
- No Windows build, no installer, no download.
- The site and README mark Windows as planned; this document is the invitation
  for contributors with Windows hardware.
