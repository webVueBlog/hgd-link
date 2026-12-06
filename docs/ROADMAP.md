# Roadmap

No dates; open source progress depends on contributors and hardware access.
Priorities are ordered by user impact and risk.

## Now (community + macOS hardening)

- [ ] Stable code signing + notarization so TCC survives rebuilds
  ([issue](https://github.com/webVueBlog/hgd-link/issues))
- [ ] Two-Mac test matrix: Intel/Apple Silicon, macOS 14–26, Wi-Fi/wired,
  multi-display, audio devices, reconnect, permission flows
- [x] English README (site/UI still Chinese)
- [ ] English UI/site
- [x] Unit-test target: protocol framing, auth, video/audio headers, input,
  clipboard; expand to file/reassembly/geometry
- [ ] CI: macOS build (prepared) + protocol tests; no TCC-dependent self-test
- [ ] Issue triage and good-first-issue grooming

## Next (architecture + performance)

- [ ] Split `HostService`/`ClientService` into Session / Video / Audio / File /
  Input coordinators; keep behavior identical
- [x] Extract shared `PointerEventDispatcher` used by `InputCaptureView` and
  `SelfControlController`; remove duplicated throttling/mapping
- [ ] Split the remaining pointer mapping/geometry duplication
- [ ] Video reassembly buffer pool; avoid per-frame `[Data?]` allocation
- [ ] UDP FEC/selective retransmission + adaptive bitrate from loss/RTT
- [ ] Transport encryption (Noise/TLS or a reviewed AEAD) behind a protocol
  version bump
- [ ] Localization (English UI) and accessibility pass
- [ ] Packaging: signed DMG, Sparkle-style updates (optional), crash reporting
  opt-in only

## Windows — full host + client parity

Windows is a separate implementation, not a compile target. The plan and API
mapping are in [WINDOWS.md](WINDOWS.md). It needs a Windows 10/11 machine/VM
with Visual Studio + Windows SDK. Milestones:

- [ ] Protocol client skeleton (TCP framing/auth/control)
- [ ] UDP video reassembly + Media Foundation decode + D3D11 render
- [ ] Input capture + SendInput verification against macOS host
- [ ] Audio playback + WASAPI loopback; clipboard; files
- [ ] DXGI capture + Media Foundation encode (Windows host)
- [ ] Multi-monitor/DPI, UAC limitations, installer, Authenticode
- [ ] Two-end test matrix and a real Windows download

Until these are checked on Windows, the site must say “待构建” and must not link
a placeholder installer.

## Community

- [ ] Windows client/host contributors with test hardware
- [ ] Security review (input injection, file paths, clipboard, auth)
- [ ] Design: social card, screenshots/GIFs, docs illustrations
- [ ] Translations and tutorials
- [ ] Performance reports from different Macs/GPUs/network setups

Pick an issue labeled **good first issue** or **help wanted**, or open a
discussion with your hardware/OS and what you can test.
