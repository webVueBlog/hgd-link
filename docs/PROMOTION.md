# Promotion kit

Use these to share the project. Do not spam; disclose that Windows is not
available yet and that you are the maintainer/contributor. Link the site and
the GitHub repo. Ask for testers and contributors, not just downloads.

## One-liner

**中文：** HGD Link：免费开源的局域网远控，macOS 4.7MP/60 实测、120fps 链路、文件/剪贴板/声音，MIT。Windows 版完整对等移植招募贡献者。

**English:** HGD Link: a free, open-source LAN-first remote desktop for macOS — 4.7 MP/60 measured, a 120 fps path, files, clipboard, audio, MIT. The Windows port needs contributors.

## Links

- Site / acceptance: https://webvueblog.github.io/hgd-link/
- GitHub: https://github.com/webVueBlog/hgd-link
- macOS download: https://webvueblog.github.io/hgd-link/downloads/HGD-Link-macOS-1.2.2.zip
- Windows plan: https://github.com/webVueBlog/hgd-link/blob/main/docs/WINDOWS.md
- Good first issues: https://github.com/webVueBlog/hgd-link/labels/good%20first%20issue

## Who to tell

- macOS power users / developers who want a free LAN remote desktop
- People with two Macs, Intel Macs, multiple displays, audio interfaces
- Windows developers with a Windows 10/11 machine who can test both directions
- Swift developers interested in ScreenCaptureKit/VideoToolbox/UDP
- Security reviewers interested in input injection/auth/file transfer
- Designers/docs writers for screenshots, English docs, tutorials

## Post templates

### Chinese (V2EX / 少数派 / 即刻 / 微博)

> 开源了一个 macOS 局域网远控：HGD Link。免费、MIT，ScreenCaptureKit + VideoToolbox HEVC，4.7MP/60（2704×1756）实测 49–57fps，0 丢帧；支持鼠标键盘、文件、剪贴板、系统声音、多显示器。还有一个“本机自控”模式方便单机验收。v1.2.2 把连接码升级为 125-bit，并加入主机身份证明/分通道 token/文件安全检查。
>
> 现在缺两件事：① 有 Windows 的开发者一起做主机+客户端完整对等；② 有第二台 Mac 的朋友帮忙做双机测试。Windows 还没有安装包，站点上明确写了“待构建”，没有放假下载。
>
> 站点/验收：https://webvueblog.github.io/hgd-link/
> 源码：https://github.com/webVueBlog/hgd-link
> 欢迎提 issue / PR，good first issue 已标好。

### English (X / Reddit / Mastodon)

> I open-sourced HGD Link, a free LAN-first remote desktop for macOS (MIT).
> ScreenCaptureKit + VideoToolbox HEVC; 2704×1756 (4.7 MP) measured 49–57 fps, 0 dropped;
> mouse/keyboard, files, clipboard, system audio, multi-display. There is a
> same-Mac self-control mode for testing without a second machine.
>
> Windows host+client parity is planned but not built — we need contributors
> with Windows 10/11 hardware. No fake Windows download.
>
> Site/acceptance: https://webvueblog.github.io/hgd-link/
> Source: https://github.com/webVueBlog/hgd-link

### Show HN

**Title:** Show HN: HGD Link — open-source 4.7 MP/60 LAN remote desktop for macOS

**Body:**

> Hi HN, I built HGD Link, a free MIT remote desktop for macOS. It uses
> ScreenCaptureKit + VideoToolbox HEVC and a custom UDP video protocol. On an
> M1 Pro I measured 4K (2704×1756) at 49–57 fps with 0 dropped frames and
> sub-millisecond loopback RTT. There is a 120 fps path, but the display and
> encoder throughput are the limits.
>
> It supports absolute/relative mouse, keyboard, drag/right/middle/scroll,
> files, clipboard text/PNG, 48 kHz audio, multi-display, HMAC auth, reconnect
> and takeover. There is also a same-Mac self-control bridge for testing.
>
> What it is not: encrypted (trusted LAN/VPN only), Windows is not available
> yet, and macOS TCC must be re-registered after ad-hoc rebuilds. The Windows
> host+client port is the main open task; contributors with Windows hardware
> are very welcome.
>
> Site/acceptance: https://webvueblog.github.io/hgd-link/
> Source: https://github.com/webVueBlog/hgd-link

## Release blurb

**HGD Link v1.2.2 (macOS)** — free, LAN-first, 4.7 MP/60 measured. ScreenCaptureKit +
VideoToolbox HEVC; UDP video; mouse/keyboard; files; clipboard; audio;
multi-display; same-Mac self-control; saved devices/unattended access;
125-bit pairing, v2 host proof, per-channel tokens. MIT.
Windows host+client parity is planned; no Windows installer yet. Download:
https://webvueblog.github.io/hgd-link/downloads/HGD-Link-macOS-1.2.2.zip

## Do

- Disclose that you are the maintainer/contributor.
- Say Windows is not available yet; link the plan.
- Say it is LAN-only and unencrypted; recommend VPN for internet.
- Mention TCC re-registration after rebuilds.
- Ask for specific testers/contributors, not just stars.
- Reply to questions with reproducible steps.

## Don't

- Don't claim Windows is “done” or link a placeholder installer.
- Don't claim end-to-end 120 fps on a 60 Hz display.
- Don't post the same text to many communities in a short time.
- Don't ask for money; the project is free/MIT.
- Don't include users' IPs, hostnames, connection codes, or screenshots with
  personal data.

## Assets

- Icon: `assets/app-icon-512.png`
- Social card: `assets/social-card.png` (use as GitHub social preview / OG)
- Site: the hero/acceptance/download page
- Suggested GitHub topics: `remote-desktop`, `macos`, `swift`,
  `screen-capture`, `videotoolbox`, `hevc`, `low-latency`, `open-source`,
  `windows`
