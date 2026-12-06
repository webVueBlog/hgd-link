# Build and run

## macOS

Requirements: macOS 14+, Xcode command line tools, Swift 5.10+ (Swift 6.x
recommended). The reference environment is macOS 26.6 / Xcode 27.2 / Swift 6.4.

```bash
git clone https://github.com/webVueBlog/hgd-link.git
cd hgd-link/app
swift build -c release
./build.sh
./install.sh
```

`build.sh` compiles the SPM targets, assembles `build/HGD远程.app`, writes
Info.plist, copies the icon, and ad-hoc signs it. `install.sh` copies the app
to `/Applications`, registers it with LaunchServices/Spotlight, and removes the
development copy so only one app can be launched.

### Permissions (TCC)

The app needs:

- **Screen & System Audio Recording** for the host capture
- **Accessibility** for input injection and the self-control event tap

macOS ties TCC to the code signature/CDHash. Ad-hoc builds change it, so after
every rebuild/install:

1. System Settings → Privacy & Security → Screen & System Audio Recording:
   remove the old HGD entry, `+` add `/Applications/HGD远程.app`.
2. Accessibility: same `–` then `+`.
3. Relaunch the app (the permission card has a “重启 App” button).
4. Start the host.

The app does **not** call the system authorization prompt automatically; it
polls the preflight status and opens System Settings on request. This avoids
repeated prompts, but the actual `–/+` tap is a macOS security boundary and
must be done by the user.

### Self-test

```bash
cd app
HGD_PASSWORD=123456 "./build/HGD远程.app/Contents/MacOS/HGDRemote" --self-test
```

The terminal running the self-test needs Screen Recording + Accessibility.
Covers video/audio, files/cancel, display switch, mouse/keyboard injection,
reconnect, clipboard, auth throttle.

### Encoder benchmark

```bash
"./build/HGD远程.app/Contents/MacOS/HGDRemote" --encoder-bench
```

### GUI same-Mac testing

```bash
HGD_PASSWORD=123456 "./build/HGD远程.app/Contents/MacOS/HGDRemote" --auto-host
HGD_TEST_NO_INPUT=1 "./build/HGD远程.app/Contents/MacOS/HGDRemote" \
  --auto-client 127.0.0.1 17999 123456
```

`HGD_TEST_NO_INPUT=1` prevents the same-Mac injection feedback loop while
verifying video/cursor. Real control needs two Macs, or the toolbar
**本机自控** bridge (mouse only; keyboard goes to the frontmost app).

### CI

A prepared workflow lives at [`docs/ci/macos-build.yml`](ci/macos-build.yml).
It runs `swift build -c release` on `macos-15`; it is **not enabled yet**
because the maintainer's GitHub token lacks the `workflow` scope. See
[`docs/ci/README.md`](ci/README.md) to enable it. Hosted runners cannot grant
TCC, so the self-test is never in CI.

### Release / signing

The current release is ad-hoc signed. A stable Developer ID identity +
notarization is a roadmap item; until then, Gatekeeper requires right-click →
Open and TCC must be re-registered after each install.

## Website

The site is static and lives at the repository root:

```bash
python3 -m http.server 8090
# http://127.0.0.1:8090/
```

GitHub Pages serves the root (`index.html`). The macOS zip is in
`downloads/`; the Windows card has no download until a real build exists.

## Windows

Not buildable from this repository yet. The macOS app uses ScreenCaptureKit,
VideoToolbox, AVAudioEngine, and CGEvent; Windows needs DXGI, Media Foundation,
WASAPI, and SendInput. See [WINDOWS.md](WINDOWS.md) for the API mapping and
milestones. A Windows build is a separate implementation, not a compiler flag.
