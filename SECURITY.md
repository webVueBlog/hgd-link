# Security Policy

## Supported versions

| Version | Supported |
| --- | --- |
| 1.2.x (macOS) | ✅ |
| 1.1.x (macOS) | ⚠️ security fixes only; upgrade to 1.2.x |
| main branch | ✅ |
| Windows | Not released |

## Hardening in v1.2.3

- Video PTS is rejected before `Int64` conversion; pre-auth control messages are
  dropped until the handshake is authenticated.
- 32-byte salt check, 10 s client handshake timeout, forward frame-ID window.
- Video/audio chunk/frame/pending-byte caps and stale-frame eviction.
- File `fileHello` is bound to the control peer IP; chunk cap; partial-file
  cleanup on file-channel close; control/bidi filename stripping.
- Pong only echoes 8-byte payloads; input payload/key/button bounds; RNG falls
  back to the system RNG instead of zero bytes.
- Accessibility: `⌃⌘K` keyboard release and VoiceOver Control-Option pass-through.

Still open: host proof does not bind the host name/flags/display list (v3
transcript), UDP source IP is not checked, there is no cumulative file quota /
PNG pixel cap / strict UTF-8 / display-list fail-closed, and the P0 items below
(no encryption, no host approval/trusted devices, no per-file consent/SHA-256)
remain.

## Critical known limitations (v1.2.3)

These are **not** fixed yet; do not treat HGD Link as secure on a hostile LAN:

- **No transport encryption or post-auth integrity**: control/file TCP and
  UDP video/audio are plaintext; a LAN attacker can read screen/audio/keys/
  clipboard/files and inject traffic.
- **No host approval / trusted devices**: a client with the correct code can
  replace the active session without a host confirmation. Rotating the code
  does not close an active session.
- **Files are accepted when the host toggle is on**: there is no per-file
  consent prompt and no SHA-256 field on the wire. v1.2.3 adds an 8 GB/file
  cap, 8-concurrent cap, declared-size enforcement, exclusive-create, and a
  quarantine xattr; it does not prove content integrity end to end.
- **Secure Input**: synthetic keyboard injection now fails closed (keys are
  released and the client is notified) while Secure Input is active. It does
  not bypass the OS behavior.
- **TCC/ad-hoc**: rebuilds reset Screen Recording/Accessibility. A stable
  Developer ID/notarization is the release fix; no TCC bypass is implemented.

v1.2.3 replaces the legacy 6-digit verifier with a 125-bit grouped code (legacy
codes are rotated on upgrade), adds a v2 host proof, separates video/audio/file
tokens, moves the host code to the Keychain, and caps pending file connections.
A passive observer still sees the session content because the transport is
plaintext.

See the security issue (#8) and roadmap. Use a trusted network or VPN only.

## Design and threat model

HGD Link is designed for **trusted local networks**:

- Authentication: HMAC-SHA256 challenge-response with a 125-bit grouping code,
  v2 host proof (the client rejects a v1 downgrade), rate limiting, and a
  10-second auth timeout.
- Transport: custom TCP control/file and UDP video/audio with separate
  per-channel session tokens. **There is no transport encryption.** Traffic can
  be observed or modified by anyone on the same network path.
- File transfer: received names are sanitized; files go to a dedicated
  directory; 8 GB/file and 8-concurrent caps; declared-size enforcement;
  exclusive create; quarantine xattr; partial files cleaned up.
- Clipboard: text and PNG images are synchronized; the remote can read and
  write your clipboard.
- Input: the host injects real mouse/keyboard events and requires macOS
  Accessibility permission; Secure Input pauses keyboard injection.

**Do not expose the control/file/UDP ports directly to the public internet.**
Use a trusted LAN, a VPN, or a secured tunnel. If you need remote access over
the internet, put it behind WireGuard/Tailscale/SSH and restrict access.

## Reporting a vulnerability

Please **do not open a public issue** for security problems. Use GitHub's
[private security advisory](https://github.com/webVueBlog/hgd-link/security/advisories/new)
for this repository. Include:

- affected version/commit
- macOS version and role (host/client)
- reproduction steps or proof of concept
- impact and any suggested fix

We will acknowledge reports as soon as possible and coordinate disclosure.
There is no bug bounty; this is a community project.

## Hardening checklist for users

- Use only trusted networks; do not port-forward 17999/18000/18001/18002.
- Use a strong/unique connection code and rotate it if shared.
- Keep macOS and the app updated.
- Do not run the host on a machine with untrusted local users.
- Review clipboard/file synchronization before enabling it on sensitive hosts.
- For internet access, use a VPN; assume the protocol itself is not encrypted.
