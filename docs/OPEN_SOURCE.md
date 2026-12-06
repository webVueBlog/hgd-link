# Open-source readiness

This is a maintainer self-assessment of HGD Link v1.2.3, reviewed with the
project's read-only agents. It is not a certification, a security audit, or a
legal opinion. The goal is to answer one question honestly:

> **Is this project worth open-sourcing, and what must be added before it is
> worth recommending to other people?**

**Verdict: yes, as a transparent LAN-first alpha. Not yet as a
production/internet remote desktop.**

The code is real: a working ScreenCaptureKit → VideoToolbox → UDP → decode
pipeline, input injection, files, clipboard, audio, multi-display, a headless
self-test, unit tests, docs, and review agents. The project is honest about its
blockers. That is already more than many “remote desktop” repos.

It is **not** yet safe to recommend on an untrusted network, and it is not a
finished cross-platform product. The security model, CI, stable signing, English
UI, Windows port, and two-Mac/4K validation are incomplete. Those are the work
items below, not footnotes.

## Scorecard

Scores are 0–5. “Evidence” means something that exists in the repo or was
measured; “gap” means it is not done.

| Category | Score | Evidence | Gap |
| --- | ---: | --- | --- |
| License / legal | 3.5 | MIT source; LICENSE + THIRD_PARTY_NOTICES in repo/app/zip; no SPM dependencies | Codec/patent, Apple distribution, export and copyright need human/legal review |
| README / docs | 4 | Chinese README, English README, architecture, protocol, build, FAQ, acceptance, Windows plan, roadmap | No app screenshots/GIF; English UI still missing |
| Tests | 4 | 22 unit tests + headless self-test + encoder bench; non-zero exit on failure | No CI gate, no coverage target, no two-Mac/4K matrix |
| CI / release automation | 1.5 | Prepared macOS workflow in `docs/ci/`; local test/build logs | Workflow is **not enabled**; no notarized release; no automated site link check |
| Security | 3 | 125-bit code, v2 host proof, per-channel tokens, Keychain host code, file caps/quarantine; v1.2.3 PTS/pre-auth/caps/timeout/file-peer/RNG hardening | No encryption, no host approval/trusted devices, silent takeover, no per-file consent/SHA-256, no fuzzing |
| Performance | 4 | Measured 4.7 MP/60 at 49–57 fps; 120 fps encode path; low RTT; encode credit; IDR age limit | No FEC/adaptive bitrate, 4K preset unproven, file/clipboard still on control queue |
| Architecture | 2.5 | `RemoteCore`/`HGDRemote` split, shared pointer dispatcher, protocol types | `HostService`/`ClientService` monoliths, duplicated geometry/handshake/reassembly, compiler warnings |
| Product / UX | 3.5 | Saved devices, unattended login/auto-start, continuous reconnect, `.local` hostname, clipboard privacy | No discovery, host approval/trusted devices, file consent, Wake-on-LAN; one-Mac limitations |
| Community | 4.5 | License, CoC, contributing, issue/PR templates, 8 issues, discussions, promotion kit, agents | One maintainer; needs testers/reviewers/Windows contributors |
| Packaging | 2 | SwiftPM release build, ad-hoc zip, LICENSE in app/zip, SHA-256, install script | Ad-hoc signature; TCC reset every build; no Developer ID/notarization/DMG/update channel |
| Portability | 1 | macOS 14+ Apple Silicon reference | No Windows build; Intel untested |
| Accessibility / i18n | 1.5 | Chinese UI; English README now | No VoiceOver/keyboard/contrast audit; UI strings hard-coded Chinese |
| Privacy | 2.5 | Clipboard filter; client can disable sync; codes concealed | Host code in UserDefaults, auto-accepted files, no encryption, terminal-authorized runs inherit TCC |

**Overall: ~3.1 / 5.** A credible open-source alpha with unusually good docs,
tests, and review agents for a solo project; not a production remote-access
product.

## Is each part worth publishing?

| Part | Worth open-sourcing? | Why |
| --- | --- | --- |
| `RemoteCore` protocol / byte I/O / TCP-UDP transport | **Yes, 4/5** | Small, dependency-free, readable; useful reference for Swift networking |
| ScreenCaptureKit + VideoToolbox pipeline | **Yes, 4/5** | Real hardware path, HEVC/H.264, 120 fps configuration, measured numbers |
| UDP video fragmentation/reassembly | **Yes, 3.5/5** | Working and tested at packet level; allocation and FEC are known debt |
| Input injection / same-Mac self-control | **Yes, 3.5/5** | Hard-won CGEvent details, tag-based loop prevention, modifier release; requires TCC and is not a security boundary |
| File transfer / clipboard | **Yes, 3/5** | Works, sanitizes paths, cleans partial files; needs consent/quota/hash and queue isolation |
| Auth / security layer | **No, 2/5 as a reference** | v2 host proof/per-channel tokens are better, but the transport is still plaintext and there is no host approval; use a reviewed PAKE/TLS design for a production remote-access layer |
| `HostService` / `ClientService` | **Yes, 2.5/5** | Working but too large; publish as an example, not as the target architecture |
| UI (SwiftUI/AppKit) | **Yes, 2.5/5** | Functional; Chinese-only and not accessibility-audited |
| Tests / self-test | **Yes, 3.5/5** | 22 tests + a headless self-test with real SKIP semantics; needs CI and reassembly/injector tests |
| Docs / agents | **Yes, 4.5/5** | Strongest part of the project; honest limitations and repeatable review roles |
| Site / promotion | **Yes, 4/5** | Honest download/acceptance page; no Windows fake |
| Windows port | **Not yet, 0/5** | Only a plan; do not publish a download until it builds and is tested |

## What must be added to be “worth open-sourcing” in the stronger sense

### P0 — security and trust (blocks any public-network recommendation)

1. **Replace the 6-digit code with a high-entropy pairing flow.** v1.2.3 ships
   a 125-bit grouped code and rotates legacy codes; a reviewed PAKE
   (SPAKE2/OPAQUE) or TLS-PSK-without-offline-oracle is still preferred.
2. **Encrypt the transport.** TLS 1.3 or Noise with pinned keys for control,
   file, and media; do not ship “HMAC only” as the security story.
3. **Authenticate the host to the client.** v1.2.3 adds a v2 host proof and
   rejects a silent v1 downgrade; host-key pinning/identity changes still need
   a pairing design.
4. **Separate tokens per channel** (control/video/audio/file). v1.2.3 separates
   video/audio/file; a control-path sniffer can still read all tokens because
   the transport is plaintext.
5. **Host approval / trusted devices.** A new device must be approved on the
   host, with a visible “who is connected” state; no silent takeover.
6. **File consent + quota + hash.** v1.2.3 has a host toggle, 8 GB/concurrency
   caps, declared-size enforcement, O_EXCL and quarantine; per-file consent and
   a SHA-256 wire field are still missing.
7. **Pre-auth caps and timeouts** for connections, pending files, reassembly,
   and control frames. v1.2.3 caps pending file connections; add fuzz tests.
8. **Host code storage and Secure Input.** v1.2.3 moves the host code to the
   Keychain and fails Secure Input closed; keep testing OS behavior.
9. Add a negative-test suite: malformed frames, path traversal, token reuse,
   oversized metadata, unauthenticated floods. v1.2.3 adds file/auth/protocol
   tests; reassembly and fake-host transcripts are still missing.

### P0/P1 — engineering quality

10. **Enable CI.** The macOS build/test workflow is prepared but not enabled;
    the maintainer token needs the `workflow` scope. Add tests, a site link
    check, and a release job.
11. **Stable signing + notarization** so TCC survives updates and Gatekeeper
    does not require **System Settings → Open Anyway**.
12. **Fix compiler warnings** and add a warnings-as-errors job. (v1.2.3 makes a
    clean local build; the `@unchecked Sendable` callbacks still need ownership
    fixes.)
13. **Split `HostService`/`ClientService`** into session/video/audio/file/input
    coordinators; add tests around each boundary.
14. **Reassembly buffer reuse** and the remaining hot-path copies; v1.2.3 adds
    the capture→encode credit gate but not the extract/test step.
15. **FEC/selective retransmission + adaptive bitrate** from loss/RTT; measure
    on Wi-Fi, not only loopback.

### P1 — product and reach

16. **English UI + localization architecture** (String Catalog), plus a
    VoiceOver/keyboard/contrast pass.
17. **Two-Mac matrix**: Intel/Apple Silicon, macOS 14–26, Wi-Fi/wired, multiple
    displays, audio devices, reconnect, permission flows.
18. **4K/120 validation** on real hardware; keep the 4.7 MP measured number and
    label the 4K preset as unproven until tested.
19. **Discovery + host approval + trusted devices**; file consent; Wake-on-LAN
    or a documented alternative.
20. **App brand consistency**: rename the bundle/icon to HGD Link in the unified
    build; add screenshots/GIFs and a short demo.
21. **Windows host + client parity** with a real installer, Authenticode, and a
    two-end test matrix. No placeholder download.

### P2 — ecosystem

22. Folder transfer, microphone, session recording, multi-monitor DPI polish.
23. A `THIRD_PARTY_NOTICES` and codec/licensing review.
24. Security review/fuzzing by an outside contributor; a public threat model.
25. More maintainers/reviewers; a release cadence and deprecation policy.

## What not to do

- Do not add a Windows download before a Windows build exists and is tested.
- Do not claim end-to-end 4K/120 or “encrypted” without evidence.
- Do not hide the TCC `–`/`+` step or automate user consent.
- Do not market a 6-digit, unencrypted LAN tool as safe for the public internet.
- Do not add telemetry/analytics by default.

## How to verify this assessment

```bash
cd app
swift test
HGD_PASSWORD=123456 "./build/HGD远程.app/Contents/MacOS/HGDRemote" --self-test
"./build/HGD远程.app/Contents/MacOS/HGDRemote" --encoder-bench
```

Then read `docs/ACCEPTANCE.md`, `SECURITY.md`, and the agent reports. Every
“pass” in this document must have a command, a measurement, or a real-machine
observation behind it; everything else is a gap.

## Review agents

The repo ships ten read-only roles in `.zcode/agents/`: architecture, product,
performance, security, QA, Windows, release, accessibility/i18n, protocol fuzz,
and license/dependency. See [AGENTS.md](AGENTS.md). They are a differentiator:
they make the project's gaps repeatable to review, not just claims in a README.

## Bottom line

**Open-source it as a LAN-first alpha with the security warning up front.** The
code, tests, docs, and agents are worth other people's time. Do not present it
as a finished, secure, cross-platform remote desktop until the P0 security and
CI/signing items are done. The fastest path from “interesting prototype” to
“worth recommending” is the security milestone plus CI, not more features.
