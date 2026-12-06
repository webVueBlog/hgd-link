# Acceptance

This is the public acceptance record for v1.2.3 (macOS). The same table is on
the [site](https://webvueblog.github.io/hgd-link/#acceptance). Status is based
on reproducible evidence; blockers are explicit, not hidden.
Reproducible checks and the manual/blocked matrix:
[VERIFICATION.md](VERIFICATION.md).

Environment: Apple M1 Pro / 16 GB / macOS 26.6, display 2704×1756 (60 Hz).
Self-test: host + client in one process over loopback. GUI: two app instances
(host + client) on the same Mac; same-Mac input uses the self-control bridge.

## Summary

| Status | Count | Meaning |
| --- | --- | --- |
| ✅ 通过 | 17 | self-test or real-machine evidence |
| ⚠️ 部分 | 5 | capability exists but hardware/architecture limits |
| ❌ 阻塞 | 3 | requires user action, second Mac, or Windows environment |

## Matrix

| # | Item | Status | Evidence / note |
| --- | --- | --- | --- |
| 01 | 4.7 MP/60 video (highest 4K preset) | ✅ | 2704×1756@60, 49–57 fps, 0 dropped, RTT 0.2–0.9 ms; 4K preset not tested on a 4K display |
| 02 | HEVC / H.264 hardware codec | ✅ | HEVC preferred; H.264 fallback self-test |
| 03 | 1080p/60 video | ✅ | 51–57 fps, RTT <2 ms |
| 04 | 120 fps encode path | ✅ | 1080p120 128 fps; 1440p120 96.5 fps; 4.7 MP 76.7 fps |
| 05 | 120 fps end-to-end | ⚠️ | Display 60 Hz; 4.7 MP encode ~76 fps; UI warns |
| 06 | 48 kHz stereo audio | ✅ | ~50 packets/s, 48000 frames/s rendered |
| 07 | Mouse full operations | ✅ | move/click/double/right/middle/drag/wheel/modifiers |
| 08 | Keyboard / focus release | ✅ | self-test passes when Secure Input is inactive; Secure Input is reported as SKIP, not pass |
| 09 | Same-Mac self-control | ✅ | installed app: window hidden, tagged injection, ⌃⌘Q restore |
| 10 | Bidirectional files / cancel / reconnect | ✅ | self-test; 128 KB chunks + backpressure; truncated transfer is rejected |
| 11 | Clipboard text + PNG | ✅ | 12 MB; dedicated file channel (input not blocked) |
| 12 | Multi-display switching | ⚠️ | single physical display; self-test reports SKIP, not pass; dual-display untested |
| 13 | Auth / throttle / takeover / reconnect | ✅ | v2 host proof; 8 bad codes throttled; new-device takeover |
| 14 | Permission prompt fix | ✅ | no auto TCC prompt; 2 s poll; path; relaunch button |
| 15 | Current running instance permissions | ✅ | Screen Recording + Accessibility green in authorized context |
| 16 | Current macOS package | ✅ | v1.2.3 zip, license included, Apple Silicon, macOS 14+ |
| 17 | Double-click TCC entry | ❌ | old entry tied to old signature; one-time System Settings –/+ needed |
| 18 | Two-Mac physical | ❌ | no second Mac; protocol/input covered by loopback |
| 19 | Windows | ❌ | no Windows environment; not built/tested; no download |
| 20 | Full architecture refactor | ⚠️ | core modular; HostService/ClientService still large |
| 21 | Saved devices / address book | ⚠️ | UI + Keychain implemented; two-Mac use not yet accepted |
| 22 | Unattended / launch at login | ⚠️ | login item + auto-start host implemented; real login/TCC acceptance pending |
| 23 | Continuous reconnect | ✅ | 1/2/4/8 s backoff, keeps retrying; manual disconnect |
| 24 | `.local` hostname | ✅ | shown/copied in host pane; survives DHCP changes |
| 25 | Clipboard privacy | ✅ | Concealed/Transient skipped; client can disable sync |

## How to reproduce

```bash
cd app
./build.sh
HGD_PASSWORD=123456 "./build/HGD远程.app/Contents/MacOS/HGDRemote" --self-test
HGD_TEST_QUALITY=3 HGD_TEST_FPS=60 \
  HGD_PASSWORD=123456 "./build/HGD远程.app/Contents/MacOS/HGDRemote" --self-test
"./build/HGD远程.app/Contents/MacOS/HGDRemote" --encoder-bench
```

The self-test requires the host terminal to have Screen Recording and
Accessibility permissions. The GUI self-control acceptance additionally used a
client/host pair, the toolbar self-control button, a synthetic mouse event, an
event tap checking the `0x48474452` tag, and `⌃⌘Q`.

## Why the three blockers remain

1. **Double-click TCC**: macOS TCC is bound to the code signature/CDHash.
   Rebuilds/installs change it, so the old System Settings switch no longer
   applies. Remove the old entry and add the current `/Applications` app once.
   The app cannot (and must not) bypass TCC itself.
2. **Two Macs**: loopback verifies protocol/input/encode/decode, but not two
   physical machines, real LAN loss/latency, or a second GPU. This needs a
   second Mac or VM.
3. **Windows**: the Windows APIs and toolchain are not available on this Mac.
   Full parity requires a Windows 10/11 machine/VM. The [Windows plan](WINDOWS.md)
   is public; no placeholder installer is published.

## Performance detail

| Scenario | Result |
| --- | --- |
| 4K 2704×1756@60 | 49–57 fps; 0 dropped; RTT 0.2–0.9 ms |
| 1080p 1920×1246@60 | 51–57 fps; RTT <2 ms |
| 1080p120 encode | 128.1 fps |
| 1440p120 encode | 96.5 fps |
| 4.7 MP 120 encode | 76.7 fps |
| Decode | 655–1048 fps |
| Audio | 48 kHz stereo, ~50 packets/s |
| CPU/RSS | ~8–10% average, ~50 MB (1080p60 self-test) |

The numbers are measured, not theoretical. Actual LAN throughput depends on the
router, Wi-Fi, and motion in the captured screen; a static screen uses far less
than the configured bitrate.

## v1.2.3 update (2026-12-06)

- Security: 125-bit grouped connection code; v2 host proof; client rejects a
  silent v1 downgrade; video/audio/file tokens separated; host code moved from
  UserDefaults to the login Keychain; legacy 6-digit codes rotated on upgrade.
- Files: 8 GB/file and 8-concurrent caps; declared-size enforcement; `O_EXCL`
  create; 0600 file mode; quarantine xattr; truncated/overlong transfers fail
  and remove the partial file. Host can disable incoming files.
- Reliability: encode in-flight credit (3), stale IDR cache limit, clipboard
  off/on leak fixed, reconnect toggle wired mid-session, saved-device upsert,
  login-item `.requiresApproval` handling, client keep-awake, display selection
  persistence.
- Secure Input: keyboard injection fails closed and notifies the client.
- Diagnostics: host “复制诊断信息” (redacted, no code/IP) and a client
  diagnostic log sheet; useful for support without exposing the pairing secret.
- Connection UX: host copy code / copy `hgd://` connection info; client paste
  fills host, port and code in one action (bare code still supported).
- Accessibility: `⌃⌘K` releases the keyboard to the local app (Tab can reach the
  toolbar), VoiceOver Control-Option is passed through, form fields expose
  labels, copy/paste labels/hints, toasts announce; `Esc` closes the log sheet.
  A full VoiceOver/contrast audit remains open.
- Acceptance counts are **17 ✅ / 5 ⚠️ / 3 ❌** on the 25-row table. Row 12
  (multi-display) is ⚠️ because the self-test reports **SKIP** on a single
  physical display instead of claiming a pass.
- 22 unit tests (`swift test`) cover framing, HMAC/host proof, pairing codes,
  headers, input events, display lists, quality presets, clipboard privacy,
  pointer dispatcher, encode credit, and file receiver safety.
- Installed v1.2.3 self-test: **PASS, 23.5 s, 55 fps, RTT 0.4 ms, 0 dropped**;
  display switch and Secure Input cases are SKIP when not exercisable; exit
  code is non-zero on failure.
- Remaining security limits: no transport encryption, no host approval/trusted
  devices, silent takeover, no per-file consent/SHA-256. Trusted LAN/VPN only.
- TCC (normal double-click registration), two-Mac physical testing, and Windows
  full parity remain blocked by the user's system/hardware (no fake checks).
