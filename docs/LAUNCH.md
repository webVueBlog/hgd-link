# Launch and promotion plan

This is the practical promotion plan for HGD Link v1.2.1. It is written for the
maintainer and for anyone who wants to help share the project. **Do not spam,
do not mass-DM, and do not post the same text everywhere in one day.**

## Positioning

> **HGD Link is a free, MIT, LAN-first remote desktop for macOS.** It uses
> ScreenCaptureKit + VideoToolbox, measured 2704×1756 (4.7 MP) at 49–57 fps, has
> a 120 fps encode path, and supports mouse/keyboard, files, clipboard, 48 kHz
> audio and multi-display. Windows host+client parity is planned, not built.

Always include the caveats:

- It is a **trusted-LAN alpha**. The transport is **not encrypted**; use a VPN
  for anything beyond a trusted LAN.
- No host approval / trusted-device list yet.
- 4K UHD and end-to-end 120 fps are **not** tested; the measured row is 4.7 MP.
- No Windows installer exists. Do not link a placeholder.
- The macOS build is ad-hoc signed; expect the one-time **Open Anyway** + TCC
  `–`/`+` registration.
- Two-Mac physical testing is still blocked; say so.

## Assets and links

- Site / acceptance / download: https://webvueblog.github.io/hgd-link/
- GitHub: https://github.com/webVueBlog/hgd-link
- Release: https://github.com/webVueBlog/hgd-link/releases/tag/v1.2.1
- Open-source scorecard: https://github.com/webVueBlog/hgd-link/blob/main/docs/OPEN_SOURCE.md
- Contributor guide: https://github.com/webVueBlog/hgd-link/blob/main/CONTRIBUTING.md
- Good first issues: https://github.com/webVueBlog/hgd-link/labels/good%20first%20issue
- Discussions: https://github.com/webVueBlog/hgd-link/discussions
- Social card: `assets/social-card.png`
- Icon: `assets/app-icon-512.png`
- Screenshots/GIF: **needed**, see issue #14 (`[Design] Add redacted app screenshots/GIF`).

## One-liners

**中文**

> HGD Link：免费、MIT 的 macOS 局域网远控。ScreenCaptureKit + VideoToolbox，
> 4.7MP/60 实测、120fps 编码链路，键鼠/文件/剪贴板/声音/多屏；v1.2.1 加入
> 高熵连接码、主机身份证明与分通道 token。Windows 版待构建；诚招双机/4K/
> Windows 测试与贡献者。

**English**

> HGD Link: a free, MIT, LAN-first remote desktop for macOS. ScreenCaptureKit +
> VideoToolbox, 4.7 MP/60 measured, a 120 fps encode path, input/files/clipboard/
> audio/multi-display. v1.2.1 adds a 125-bit pairing code, host proof and
> per-channel tokens. Windows is planned, not built. Testers and contributors
> welcome.

## Ready-to-post

### Hacker News (Show HN)

**Title:** Show HN: HGD Link – open-source macOS LAN remote desktop

**Body:**

> Hi HN, I built HGD Link, a free MIT remote desktop for macOS. It uses
> ScreenCaptureKit + VideoToolbox HEVC and a custom UDP video protocol. On an M1
> Pro I measured 2704×1756 (4.7 MP) at 49–57 fps, 0 dropped, and sub-millisecond
> loopback RTT. There is a 120 fps encode path; the display/encoder throughput is
> the limit.
>
> v1.2.1 adds a 125-bit pairing code, a v2 host proof (the client rejects a
> silent downgrade), separate video/audio/file tokens, a Keychain host code, file
> size/quarantine checks and Secure Input fail-closed.
>
> What it is not: encrypted (trusted LAN/VPN only), Windows is not built, no host
> approval/trusted-device flow yet, and macOS TCC must be re-registered after
> ad-hoc rebuilds. Two-Mac physical testing and 4K are still unverified.
>
> I would especially value testers with a second Mac, Intel Mac, 4K/120 Hz
> display, dual monitors, or Windows 10/11 hardware. The repo has good first
> issues that do not need a second Mac (tests/docs/site/protocol fixtures).
>
> Site/acceptance: https://webvueblog.github.io/hgd-link/
> Source: https://github.com/webVueBlog/hgd-link

### Reddit (r/macapps or r/opensource — one, read the rules first)

**Title:** HGD Link – free/open-source LAN remote desktop for macOS (4.7 MP/60, 120 fps encode path)

**Body:** Use the HN body, shorten to 2–3 paragraphs, disclose that you are the
maintainer/contributor, and link the good-first issues. Do not crosspost to many
subreddits; answer questions with reproducible steps.

### V2EX / 少数派 / 即刻 / 微博

> 开源了一个 macOS 局域网远控：HGD Link。免费、MIT，ScreenCaptureKit +
> VideoToolbox HEVC，4.7MP/60 实测 49–57fps、0 丢帧；支持鼠标键盘、文件、
> 剪贴板、系统声音、多显示器。v1.2.1 加入了 125-bit 连接码、主机身份证明和
> 分通道 token。
>
> 现在最缺：① 有第二台 Mac 的朋友帮做双机验收；② 有 Windows 10/11 的开发者
> 一起做完整对等；③ 4K/120Hz/双屏测试。Windows 还没有安装包，站点没有放假下载。
>
> 站点：https://webvueblog.github.io/hgd-link/
> 源码：https://github.com/webVueBlog/hgd-link
> 不需要两台 Mac 也能贡献：单测、文档、英文站点、协议 fixtures 都有 good first issue。

### X / Mastodon / LinkedIn

Use the one-liner + social card + site link. One post, no thread spam. Mention
“alpha / trusted LAN / no fake Windows download”.

## Direct submit links

Use these only after reading the target's rules and disclosing that you are the
maintainer/contributor:

- Hacker News: https://news.ycombinator.com/submitlink?u=https%3A%2F%2Fwebvueblog.github.io%2Fhgd-link%2F&t=Show%20HN%3A%20HGD%20Link
- Reddit (r/macapps): https://www.reddit.com/submit?url=https%3A%2F%2Fwebvueblog.github.io%2Fhgd-link%2F&title=HGD%20Link%20%E2%80%93%20free%2C%20open-source%20macOS%20LAN%20remote%20desktop
- X intent: https://twitter.com/intent/tweet?text=HGD%20Link%3A%20free%2C%20open-source%20macOS%20LAN%20remote%20desktop&url=https%3A%2F%2Fwebvueblog.github.io%2Fhgd-link%2F
- V2EX: https://www.v2ex.com/new (paste the Chinese copy; choose the appropriate node)
- awesome-mac PR (opened): https://github.com/jaywcjlove/awesome-mac/pull/5526

## Where to submit

| Target | Action | Notes |
| --- | --- | --- |
| GitHub Discussions | **Done**: “Start here” discussion #10 | Link it from README/site |
| Good first issues | **Done**: #7, #11–#16 | Concrete, hardware-free where possible |
| `jaywcjlove/awesome-mac` | Open a PR adding HGD Link under **Remote Login Software** | One entry, alphabetical, OSS + FREE badges |
| `serhii-londar/open-source-mac-os-apps` | After redacted screenshots exist | JSON entry + screenshot, alphabetical |
| `iCHAIT/awesome-macOS` | Optional; Utilities section | Follow its PR/vote rules |
| Hacker News | Show HN on a weekday morning US time | Disclose maintainer; respond for a few hours |
| Reddit | One relevant subreddit | Read rules; no crosspost spam |
| V2EX / 少数派 / 即刻 | One Chinese post | “分享创造” style, ask for testers |
| Newsletters / podcasts | Personal email only if relevant | No mass mail |

Do **not** submit to awesome-selfhosted: HGD Link is a direct LAN app, not a
self-hosted server/relay.

## 7-day plan

1. **Day 1** — Publish v1.2.1 (done), pin the “Start here” discussion in the
   GitHub UI (API has no pin mutation), verify site/download/checksum.
2. **Day 2** — Add 3 redacted screenshots + a 30–60 s GIF (issue #14); update
   README/site.
3. **Day 3** — Open the awesome-mac PR; post one Chinese community update.
4. **Day 4** — Show HN (US morning); answer questions; do not argue with
   security criticism—link SECURITY.md.
5. **Day 5** — One Reddit post; reply with the two-Mac/TCC limitations.
6. **Day 6** — Collect feedback into issues; label good first issues; thank
   testers.
7. **Day 7** — Write a short “what we learned / next” update; do not overpromise.

## What to ask for

Ask for **specific** help, not just stars:

- “Do you have a second Mac? Run the two-Mac checklist and paste PASS/FAIL.”
- “Intel Mac or macOS 14/15? Report the build/TCC/flow.”
- “4K or 120 Hz display? Run `--encoder-bench` and the GUI stats.”
- “Windows 10/11? Start with the protocol fixtures; no installer yet.”
- “Swift? Pick a good first issue (tests/docs/site).”
- “Design? Record a redacted demo GIF.”

## Guardrails

- Disclose that you are the maintainer/contributor.
- Never claim encrypted, 4K/60, end-to-end 120 fps, Windows, or production
  readiness.
- Never publish a placeholder Windows download or strip quarantine with
  `xattr`; use **System Settings → Open Anyway** and TCC `–`/`+`.
- Do not include codes, IPs, hostnames, user names, or personal screenshots.
- Do not ask for money; the project is MIT.
- If a community says no self-promotion, respect it.

## Success metrics

Track downloads, GitHub stars, issues from real users, unique testers, and
merged PRs—not vanity impressions. The best outcome is a second-Mac test report
and a Windows contributor, not a spike in stars.
