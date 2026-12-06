# Verification

HGD Link uses two layers of evidence:

1. **Automated and reproducible** — `scripts/verify.sh` checks unit tests, release
   build, version/docs/site consistency, release artifact (LICENSE, SHA-256,
   `__MACOSX`), repository hygiene, secret scan and local site links.
2. **Manual/blocked** — TCC, two-Mac, 4K, Windows and notarization cannot be
   granted by this script or by CI. They are listed as BLOCKED, not PASS.

## Run

```bash
./scripts/verify.sh              # tests, build, version/artifact/site checks
./scripts/verify.sh --ci         # no TCC-dependent checks
./scripts/verify.sh --self-test  # also build the .app and run the headless E2E
./scripts/verify.sh --encoder-bench
```

Requirements: macOS 14+, Xcode command line tools, a checkout of the repository
with `downloads/HGD-Link-macOS-<version>.zip`. The self-test additionally needs
Screen Recording + Accessibility for the terminal/app.

## Last automated run

Environment: Apple M1 Pro / 16 GB / macOS 26.6, HGD Link 1.2.3.

```
== Result: 19 passed, 0 failed, 2 skipped (default)
== Result: 20 passed, 0 failed, 1 skipped (with --self-test) ==
```

| Check | Result |
| --- | --- |
| `swift test` (protocol/auth/file/clipboard/encode credit) | ✅ 22/22 |
| `swift build -c release` | ✅ |
| App version / site / README / zip / changelog consistency | ✅ 1.2.3 |
| Zip contains LICENSE; no `__MACOSX` | ✅ |
| SHA-256 file matches zip | ✅ |
| No Windows binary download link | ✅ |
| No tracked `.build`/`build` artifacts | ✅ |
| No obvious private keys/tokens | ✅ |
| Local site links (href/src) | ✅ |
| Encoder benchmark | ⏭️ use `--encoder-bench` |
| Headless self-test | ⏭️ use `--self-test` (TCC) |

The optional self-test was run manually on the installed 1.2.3 build:

```
SELFTEST >>> PASS (23.5s)
perf: 55 fps, 0.4 Mbps, RTT 0.4 ms, dropped 0
display switch SKIP: only one physical display
```

## Manual / blocked matrix

| Area | Evidence | Status |
| --- | --- | --- |
| Unit/protocol tests | 22 XCTest cases | ✅ |
| Release build | `swift build -c release` | ✅ |
| macOS download/zip/SHA | release v1.2.3; site 200; digest matched | ✅ |
| Version consistency | app/site/README/zip/changelog | ✅ |
| Site local links | script | ✅ |
| Host code at rest | UserDefaults key absent; Keychain item exists | ✅ |
| Single-Mac self-test | PASS; display switch SKIP | ✅ (single display) |
| Double-click TCC registration | ad-hoc CDHash; user must `–`/`+` | ❌ BLOCKED |
| Two physical Macs | no second Mac | ❌ BLOCKED |
| 4K UHD / dual display | no 4K or second physical display | ❌ BLOCKED |
| Windows host/client | no Windows toolchain/runner/installer | ❌ BLOCKED |
| Developer ID + notarization | no certificate | ❌ BLOCKED |
| Encrypted transport | not implemented | ❌ OPEN |
| Host approval/trusted devices | not implemented | ❌ OPEN |
| Per-file consent + SHA-256 wire field | not implemented | ❌ OPEN |

## What “done” means

**macOS daily use** — requires the user to re-register TCC after each ad-hoc
install and a second Mac for real remote control. The current app can host and
control, but the same-Mac pair loops; use the self-control bridge only for
single-Mac mouse testing.

**Windows** — a real Windows 10/11 build, installer, Authenticode, and a
two-end test matrix. A page link, a VM-only build, or a placeholder `.exe` does
not count. The protocol fixtures and client skeleton can be contributed without
Windows hardware, but capture/decode/input/audio/files must be tested on Windows.

**Production/internet** — transport encryption (TLS 1.3/Noise or a reviewed
PAKE), host approval, file consent/hash, stable signing/notarization, and a
security review. The current app is a **trusted-LAN alpha**, not that.

## Links

- Acceptance: [ACCEPTANCE.md](ACCEPTANCE.md)
- Security: [../SECURITY.md](../SECURITY.md)
- Open-source scorecard: [OPEN_SOURCE.md](OPEN_SOURCE.md)
- Windows plan: [WINDOWS.md](WINDOWS.md)
- Protocol: [PROTOCOL.md](PROTOCOL.md)
- Prepared CI: [ci/macos-build.yml](ci/macos-build.yml)
