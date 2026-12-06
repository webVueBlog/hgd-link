# Changelog

## v1.2.3 — 2026-12-06 (macOS)

### Security / robustness

- Reject out-of-range video PTS before `Int64` conversion (remote crash fix).
- Gate client control messages on the authenticated handshake; a rogue host
  cannot spoof notices/display/video state before the v2 host proof.
- Require a 32-byte auth salt; 10 s client handshake timeout.
- Video: 1400-byte chunk cap, 16 MiB frame cap, 32 MiB pending cap, forward
  frame-ID window; audio: 1400-byte/384 KiB/4 MiB caps, 0.5 s age trim,
  exact `frames * 8` payload check.
- File: peer-IP binding for `fileHello`, 128 KiB chunk cap, partial cleanup on
  file-channel close, bounded cancel set, control/bidi/newline filename strip.
- Pong only echoes 8-byte payloads; input payload/key/button bounds.
- `SecRandomCopyBytes` failure falls back to the system RNG instead of zeros.

### Accessibility

- Keyboard capture escape hatch **⌃⌘K**: release keyboard to the local app
  (Tab can reach the toolbar), press again to resume; VoiceOver Control-Option
  chords are never swallowed.
- Form fields expose their visible labels; copy/paste connection controls have
  labels/hints; toasts post accessibility announcements; log sheet closes with
  Escape.

### License / packaging

- `build.sh` now fails closed if LICENSE or `THIRD_PARTY_NOTICES.txt` is missing
  or empty, and verifies both are inside the bundle before signing.
- Added `THIRD_PARTY_NOTICES.txt` (Apple frameworks, VideoToolbox codecs,
  assets, Contributor Covenant attribution; not legal advice) to the repo,
  app bundle and zip.
- Added an app-local LICENSE; copyright string aligned to
  “HGD Link contributors”.
- Withdrew the v1.0.0/v1.1.0 public assets that did not include LICENSE; their
  release notes remain historical and point to v1.2.3.

### Verification

- `swift test`: 22/22.
- Installed v1.2.3 self-test: PASS, 23.5 s, 55 fps, RTT 0.4 ms, 0 dropped;
  display switch SKIP on a single physical display.
- Zip contains LICENSE + THIRD_PARTY_NOTICES; SHA-256 published.

## v1.2.2 — 2026-12-06 (macOS)

### Added

- Host: explicit **copy connection code** button and **copy connection info**
  (`hgd://host:port?code=...`) using the `.local` hostname.
- Client: **paste** button in the connection-code field. Pasting the full
  `hgd://` string fills host, port and code at once; pasting a bare code fills
  only the code.
- Copy remains marked concealed so clipboard sync does not forward the secret.

### Verification

- `swift test`: 21/21.
- Installed v1.2.2 self-test: PASS, 23.8 s, 44 fps, RTT 0.0 ms, 0 dropped;
  display switch SKIP on a single physical display; exit code 0.

## v1.2.1 — 2026-12-06 (macOS)

### Added

- Host “复制诊断信息”: redacted version/OS/permissions/state/ports/display count,
  no pairing code or raw IP/hostname.
- Client diagnostic log sheet with copy; warns that logs may contain a host
  address and should be redacted before sharing.
- Site: two-platform download hub with macOS download, Windows development
  status, feature matrix, Windows test/contribution CTAs, install troubleshooting.

### Fixed

- The site no longer implies Windows is downloadable or that a placeholder
  installer exists; Windows remains planned/not built.
- README/CONTRIBUTING/site now funnel contributors to hardware-free good first
  issues and the Start here discussion.

### Verification

- `swift test`: 21/21.
- Installed v1.2.1 self-test: PASS, 23.8 s, 56 fps, RTT 0.3 ms, 0 dropped;
  display switch SKIP on a single physical display; exit code 0.
- v1.2.1 zip contains LICENSE; SHA-256 published.

## v1.2.0 — 2026-12-06 (macOS)

### Security

- 125-bit grouped pairing code; legacy 6-digit codes rotate on first launch
- Protocol v2 host proof; the client rejects a silent v1 downgrade
- Separate video/audio/file session tokens
- Host pairing code moved from UserDefaults to the login Keychain
- Pending file connections capped; file receive can be disabled by the host
- Files: 8 GB/file, 8 concurrent, declared-size enforcement, `O_EXCL` create,
  0600 mode, quarantine xattr, truncated/overlong transfer cleanup
- Secure Input pauses keyboard injection and releases held keys; client notified
- Self-test exits non-zero on failure; Secure Input/dual-display cases are SKIP

### Fixed

- Clipboard content copied while sync was off is no longer sent on enable
- Reconnect toggle now applies mid-session and can cancel a retry
- Saved devices upsert by host/port instead of duplicating; Keychain errors surfaced
- Login-item `requiresApproval` handling and auto-start retry
- Client keep-awake during a connected session
- Host display selection persists across relaunch
- Capture→encode in-flight credit (3) bounds memory/latency at 4.7 MP/120
- Stale cached IDR is no longer re-sent on every IDR request
- Right-side modifier keys are released on disconnect/display switch
- Audio sequence stays monotonic across pipeline restarts
- `MessageChannel` recovers after an oversized frame
- Host code, requestIDR, file and clipboard paths documented/updated

### Tests / docs

- 21 unit tests (auth proof, pairing code, file receiver safety, clipboard privacy,
  encode credit, framing recovery, existing protocol tests)
- Protocol v2 schema, planar audio, acceptance 17 ✅ / 5 ⚠️ / 3 ❌, 4.7 MP wording,
  Open Anyway install path, LICENSE in the app/zip, SHA-256 release checksum

### Known limitations

- Transport remains unencrypted; no host approval/trusted devices; takeover is
  not host-confirmed; no per-file consent or SHA-256 wire field. Trusted LAN/VPN.
- Two-Mac physical, 4K display, Windows parity, and Developer ID/notarization
  remain blocked by hardware/environment.

## v1.1.0 — 2026-12-06 (macOS)

### Added

- Saved devices / address book; connection code stored in the login Keychain
- Unattended access: launch at login (SMAppService), auto-start host, keep-awake while waiting, wake on connect
- Continuous reconnect with capped backoff (1/2/4/8 s) until manual disconnect
- `.local` hostname shown/copyable on the host; survives DHCP address changes
- Clipboard privacy: skip Concealed/Transient/AutoGenerated pasteboard types; client-side sync toggle; connection-code copy marked concealed
- Host settings persistence (quality/FPS/codec/audio/clipboard)
- 13 unit tests: framing, HMAC vector, video/audio headers, input events, display list, quality presets, clipboard, pointer dispatcher
- Host `.local` name; saved device UI; folder-drop clear message

### Fixed

- `InputInjector.releaseAll` weak-self deallocation (stuck mouse/keys on disconnect/display switch)
- Serialized injector reset on display switch; Fn modifier release
- Client audio enable cross-queue race; audio duplicate-sequence rejection
- IDR request throttle now serialized on the control queue
- Decoded-video backpressure via `isReadyForMoreMediaData`
- Whole-frame gap detection + timer-driven pending-frame trim
- Display switch `preferredDisplayID` consistency; host default prefers main display
- Self-control no longer swallows mouse events when the shared display changes
- Keyboard keyDown/keyUp updates pointer flag dedupe; Fn in modifier table
- Capture error retry (up to 3) with client notice
- Cached keyframe cleared on pipeline stop; stale pending frame cleared on attach

### Notes / known limitations

- Security: 6-digit code is offline-crackable from an observed HMAC; transport is
  unencrypted; one token is reused across UDP/file; the client does not
  authenticate the host; takeover is silent; received files are auto-accepted.
  Use only a trusted LAN/VPN. See SECURITY.md and issue #8.
- Secure Input (password fields) blocks synthetic keyboard events system-wide;
  the self-test reports a skip instead of a false pass.
- Two-Mac physical testing and Windows full parity remain blocked by hardware/
  environment; no fake check marks or Windows installer.
- macOS TCC must be re-registered after ad-hoc rebuilds.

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
