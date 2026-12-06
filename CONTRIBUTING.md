# Contributing to HGD Link

Thanks for helping make a free, high-performance remote desktop better.

HGD Link is a macOS (Swift/SwiftPM) remote desktop with a planned Windows
counterpart. Contributions of code, testing, docs, design, and security review
are all welcome. You do not need to be a maintainer to open an issue or a PR.

## Code of Conduct

By participating, you agree to follow [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).
Be respectful, assume good intent, and keep discussions technical.

## Ways to contribute

- **macOS testing**: two-Mac sessions, Intel/Apple Silicon, macOS 14–26, multiple
  displays, audio devices, permission flows, reconnect/network loss.
- **Windows**: help with the full host + client port. See
  [docs/WINDOWS.md](docs/WINDOWS.md) and the Windows tracking issue.
- **Swift**: split the large services, add unit tests, optimize UDP
  reassembly, implement FEC / adaptive bitrate, improve input mapping.
- **Docs / design**: English README, site, GIFs, tutorials, FAQ, icon/brand.
- **Security**: threat modeling, transport encryption, file path, clipboard,
  input injection, auth review.

Look for issues labeled **good first issue** or **help wanted**.

## Start without hardware

You do **not** need a second Mac to make a first contribution:

- `cd app && swift test` runs 22 unit tests (protocol/auth/file/clipboard).
- Video reassembly tests, injector release tests, protocol fixtures, English
  site, accessibility labels, docs and redacted screenshots are all listed as
  good first issues.
- Windows protocol fixtures can be written and tested against a local macOS
  host without a Windows machine.

Pick one at [good first issues](https://github.com/webVueBlog/hgd-link/labels/good%20first%20issue),
say hello in [Discussions](https://github.com/webVueBlog/hgd-link/discussions),
and see [docs/LAUNCH.md](docs/LAUNCH.md) if you also want to help promote it.

## Development setup (macOS)

Requirements: macOS 14+, Xcode command line tools, Swift 5.10+ (Swift 6.x
recommended).

```bash
git clone https://github.com/webVueBlog/hgd-link.git
cd hgd-link/app
swift test
swift build -c release
./build.sh
./install.sh
```

The app is ad-hoc signed. After every rebuild/install, macOS TCC may treat it
as a new app: re-add `/Applications/HGD远程.app` to **Screen & System Audio
Recording** and **Accessibility**, then relaunch. This is a known limitation;
see the signing issue.

### Self-test

```bash
cd app
./build.sh
HGD_PASSWORD=123456 "./build/HGD远程.app/Contents/MacOS/HGDRemote" --self-test
```

The self-test needs the **terminal** to have Screen Recording and Accessibility
permissions. It covers video, audio, files, display switching, input injection,
reconnect, clipboard, and auth throttling. A prepared macOS workflow in
`docs/ci/` runs `swift test` and a release build (no TCC self-test). It is not
enabled yet (the maintainer token lacks the GitHub `workflow` scope); see
docs/ci/README.md to enable it.

### Encoder benchmark

```bash
"./build/HGD远程.app/Contents/MacOS/HGDRemote" --encoder-bench
```

## Pull requests

1. Open an issue first for large changes.
2. Keep PRs focused; one behavior change per PR.
3. Match the surrounding style: 4-space Swift, small types, Chinese UI strings
   are fine, comments only where they explain *why*.
4. Run `swift build -c release` and, if the change touches input/video/audio/
   files/clipboard, run `--self-test` on a machine with TCC permissions.
5. Update README/docs and the acceptance table when behavior changes.
6. Add a test where practical. The test target exists (22 tests); expand the
   protocol/file/clipboard coverage and add reassembly/injector tests.
7. **Do not commit** connection codes, IP addresses, hostnames, user names,
   screen recordings, or personal logs. Redact screenshots.
8. Describe the macOS version, chip, and whether the change was tested on one
   or two Macs.

## Commit style

Short imperative subject, optional body. Examples:

```
fix(input): send position before mouse down
perf(video): preallocate UDP reassembly buffers
docs(windows): add DXGI capture milestone
```

## Windows contributions

The Windows side is a separate implementation, not a compile target. It needs a
Windows 10/11 machine (or VM) with Visual Studio 2022 + Windows SDK. Start with
the protocol client or the DXGI capture path; see
[docs/WINDOWS.md](docs/WINDOWS.md). Do not claim "done" without building and
testing on Windows.

## Security

Do not open public issues for vulnerabilities. Follow [SECURITY.md](SECURITY.md).

## License

By contributing, you agree that your contribution is licensed under the
project's [MIT License](LICENSE).
