# Security Policy

## Supported versions

| Version | Supported |
| --- | --- |
| 1.0.x (macOS) | ✅ |
| main branch | ✅ |
| Windows | Not released |

## Critical known limitations (v1.1.0)

These are **not** fixed yet; do not treat HGD Link as secure on a hostile LAN:

- **6-digit code**: the host sends a salt to any pre-auth peer and the client
  returns HMAC-SHA256(password, salt). An observed transcript allows an offline
  brute force of the 6-digit code. The online throttle does not help.
- **No transport encryption or post-auth integrity**: control/file TCP and
  UDP video/audio are plaintext; a LAN attacker can read screen/audio/keys/
  clipboard/files and inject traffic.
- **Token reuse**: the same session token is used for video, audio, and the
  file channel; a sniffed video packet can authenticate the file channel.
- **No host authentication**: the client sends the verifier to whoever answers;
  a rogue host can harvest it and push files/clipboard.
- **Silent takeover**: a client with the correct code can replace the active
  session without host approval. Rotating the code does not close an active
  session; the UI text was corrected.
- **File auto-accept**: received files are written automatically; no first-use
  consent, quota, or hash verification. Do not run unattended on a sensitive
  machine unless you accept this.
- **Secure Input**: macOS blocks synthetic keyboard events while a secure input
  field is focused; this is an OS security behavior.
- **TCC/ad-hoc**: rebuilds reset Screen Recording/Accessibility. A stable
  Developer ID/notarization is the release fix; no TCC bypass is implemented.

See the security issue (#8) and roadmap. Use a trusted network or VPN only.

## Design and threat model

HGD Link is designed for **trusted local networks**:

- Authentication: HMAC-SHA256 challenge-response; persistent 6-digit code;
  rate limiting and a 10-second auth timeout.
- Transport: custom TCP control/file and UDP video/audio with random session
  tokens. **There is no transport encryption.** Traffic can be observed or
  modified by anyone on the same network path.
- File transfer: received names are sanitized; files go to a dedicated
  directory; partial files are cleaned up.
- Clipboard: text and PNG images are synchronized; the remote can read and
  write your clipboard.
- Input: the host injects real mouse/keyboard events and requires macOS
  Accessibility permission.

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
