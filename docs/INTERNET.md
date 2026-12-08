# Internet / WAN and Windows

Status: **not implemented.** HGD Link 1.2.3 is a **LAN-first** macOS app. There
is **no Windows client/host**, **no relay**, **no NAT traversal**, **no account
system**, and **no transport encryption**. Do not tell users they can control a
Mac from Windows or over the public internet with HGD Link today.

## What works today

- macOS host ↔ macOS client on the same LAN.
- macOS host ↔ macOS client over a **VPN/overlay network** such as Tailscale,
  ZeroTier or WireGuard: put both Macs in the same private network and connect
  to the host's VPN address. The app still speaks its normal LAN protocol; the
  VPN provides encryption and routing. This is not a built-in HGD Link feature.
- Same-Mac mouse self-control (keyboard goes to the frontmost app), for testing
  only.

## What does not work

- Windows → macOS, macOS → Windows, Windows ↔ Windows.
- Public-internet direct connection without a VPN.
- “Everyone can use it” without accounts/device identity, relay, abuse control
  and a Windows build.

## Temporary workarounds (not HGD Link)

- **Windows → macOS**: enable macOS **System Settings → General → Sharing →
  Screen Sharing** and connect from Windows with a VNC client over Tailscale/
  WireGuard. This is a different product/protocol; it is not HGD Link and has
  its own security model.
- **Mac → Windows**: Windows Pro RDP + a Mac RDP client, or another remote
  desktop product.
- Do not expose HGD Link's ports directly to the internet; 1.2.3 is unencrypted
  and has no host approval.

## What “everyone, not just LAN” requires

1. **Windows client and host** (not a Swift compile flag):
   - DXGI Desktop Duplication, Media Foundation H.264/HEVC, WASAPI loopback,
     SendInput, DPI/multi-monitor, UAC/session limits, installer/Authenticode.
2. **Control plane**:
   - device IDs, optional accounts, short-lived session tokens, host approval,
     trusted-device list, revocation, rate limits, abuse reporting.
3. **NAT traversal and relay**:
   - STUN, hole punching, TURN/relay fallback; relay bandwidth/cost; regional
     servers; privacy policy; no relay of content without explicit consent.
4. **Encryption and authentication**:
   - TLS 1.3/Noise or a reviewed PAKE; mutual authentication; per-channel keys;
     forward secrecy; host-key pinning; file consent/SHA-256; replay windows.
5. **Protocol v3**:
   - host proof binds host name/flags/display list; per-channel tickets; stream
     generation IDs; relay/session metadata.
6. **Operations**:
   - monitoring, incident response, abuse policy, privacy, data retention,
     security review, Windows code signing, notarization for macOS.

This is a multi-month, multi-person effort, not a page change or a single build.

## Milestones

| Gate | Deliverable | Evidence |
| --- | --- | --- |
| W0 | Protocol v3 + TLS/Noise transcript + fixtures | macOS test suite + reference client |
| W1 | Windows client control plane | connects to macOS host; auth/approval/reconnect |
| W2 | Windows client video/input/audio/files | 1080p60, H.264 first; real Windows test |
| W3 | Windows host DXGI/MF/WASAPI/SendInput | macOS client sees/controls Windows |
| W4 | Relay/signaling + NAT traversal | two networks, TURN fallback, abuse limits |
| W5 | Accounts/device trust/revocation | host approval + audit |
| W6 | Packaging | Authenticode Windows installer; macOS notarization |

No Windows installer is published until W1–W3 pass on real Windows 10/11
hardware. No “everyone” claim until W4–W6 are real.

## How to help now

- Windows: start with protocol fixtures (`docs/PROTOCOL.md`, issue #15); no
  Windows hardware required for the first step. Run `windows/diagnose.ps1`
  and paste its read-only output when asking for build help.
- Security: TLS/Noise/PAKE design review, host proof v3, relay threat model.
- macOS: second-Mac/4K/dual-display testing, CaptureEngine ownership,
  reassembly tests, file quotas.
- Infrastructure: relay/TURN design and cost model.

Tracking issue: https://github.com/webVueBlog/hgd-link/issues/17
