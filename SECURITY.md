# Security Policy

## Supported versions

| Version | Supported |
| --- | --- |
| 1.0.x (macOS) | ✅ |
| main branch | ✅ |
| Windows | Not released |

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
