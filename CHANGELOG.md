# Changelog

## v1.0.0 — 2026-12-06 (macOS)

First public macOS release.

### Added

- ScreenCaptureKit capture with own-window exclusion
- VideoToolbox HEVC / H.264 hardware encode/decode, automatic HEVC fallback
- UDP video with fragmentation, frame reassembly, IDR recovery
- 48 kHz stereo system audio forwarding with prebuffer and queue cap
- Absolute + relative mouse, click/double-click/right/middle/drag/scroll,
  modifiers, Caps Lock, keyboard, focus-loss release
- Same-Mac “本机自控” bridge with tagged injected events
- Bidirectional file transfer with backpressure, progress, cancel, cleanup
- Text + PNG clipboard sync (12 MB) on a dedicated file channel
- Display discovery/switching, hot-plug handling
- HMAC auth, persistent code, throttling, timeout, takeover, auto-reconnect
- Permission polling, current app path, restart-to-apply; no automatic TCC prompt
- Menu bar, full screen, stats, window persistence, keep-awake
- End-to-end self-test and encoder benchmark

### Known limitations

- Ad-hoc signing: every rebuild/install changes the CDHash and resets TCC.
- Double-click launch may need one System Settings –/+ registration after a
  reinstall; the running instance can be authorized from a trusted terminal.
- Two-Mac physical testing is not yet part of CI (no second machine).
- 120 fps end-to-end requires a 120 Hz display; 4.7 MP encoding is ~76 fps on
  M1 Pro.
- UDP has no FEC/retransmission; loss triggers IDR recovery.
- No transport encryption; trusted LAN only.
- Windows host/client are not included in v1.0.0; see docs/WINDOWS.md.

### Fixed in the run-up to 1.0.0

- Local cursor invisible (`NSCursor.arrow.image` empty on current macOS)
- Click position lag/throttle final point
- Drag/right/middle/scroll/modifier injection
- Stuck mouse/keys on focus loss or app deactivation
- Background window still forwarding input
- Relative mouse first-warp jump
- Stale cursor rect after video resize
- 12 MB clipboard blocking the control/input channel
- Duplicate app copies and permission identity mismatch
