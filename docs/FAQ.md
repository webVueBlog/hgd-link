# FAQ

### Is HGD Link free?

Yes. MIT License, no account, no subscription, no feature wall. The macOS
installer is free; Windows will be free when it exists.

### Does it work on Windows?

Not yet. The site says “待构建” because there is no Windows build or installer.
The plan is a full host + client parity port; see [WINDOWS.md](WINDOWS.md).
We need contributors with Windows 10/11 hardware and Visual Studio/Windows SDK.
No placeholder download is provided.

### What macOS versions are supported?

macOS 14+. The reference build is macOS 26.6 / Xcode 27.2 / Swift 6.4, Apple
Silicon. Intel builds are not in the published zip; building from source may
work but has not been validated by the maintainer.

### Why does macOS ask for Screen Recording / Accessibility again after an update?

The app is ad-hoc signed. macOS TCC identifies an app by its code signature
(CDHash), which changes on every rebuild/install. The old System Settings switch
does not apply to the new binary. Remove the old HGD entry and `+` add the
current `/Applications/HGD远程.app` for both permissions, then relaunch.
A stable Developer ID/notarization is a roadmap item.

### The System Settings switch is on but the app still says unauthorized.

That switch likely belongs to an older build. `–` remove it and `+` add the
current app; the app path is shown in the permission card. Do not only toggle
the old row.

### Can I control the same Mac with host + client on one machine?

The ordinary client/host pair loops because injected events land on the client
window. Use the toolbar **本机自控** bridge (mouse only; keyboard goes to the
frontmost app; `⌃⌘Q` exits), or use a second Mac/VM. The self-test also runs
host+client in one process for protocol/input validation.

### Why not just run host and client on the same Mac?

A single screen has only one pointer and one frontmost window. The client
window is under the injected events, so they feed back. The self-control bridge
is the deliberate solution; real video + keyboard remote control still needs a
second machine.

### Does 120 fps really work?

The encode/decode path supports 120 fps, but end-to-end requires a 120 Hz
display and enough encoder throughput. On an M1 Pro, 1080p120 encodes at
~128 fps, 1440p120 at ~96 fps, 4.7 MP at ~77 fps. The built-in display is
60 Hz, so the visible result is 60 fps. The app warns in the UI.

### Is the traffic encrypted?

No. Authentication is HMAC-SHA256; UDP video/audio carry random session tokens.
There is no transport encryption. Use it on a trusted LAN or over a VPN
(WireGuard/Tailscale/SSH tunnel). Do not expose the ports to the internet.

### Where do received files go?

`~/Downloads/HGD远程接收` by default; the UI has “打开接收文件夹”. File names
are sanitized; partial files are cleaned up on cancel/disconnect.

### Does it support multiple displays?

Yes: discovery/hot-plug, host-side and client-side switching, active display
sync. The maintainer has one physical display; dual-physical-display testing is
a good first contribution.

### Is there telemetry / analytics?

No. The app does not send analytics. Clipboard/file/input only travel between
the two connected peers.

### Why is it called HGD Link but the app is HGD远程?

HGD Link is the public/open-source brand; the current macOS bundle is still
named `HGD远程`. The rename/icon update is deferred to the unified Windows
build to avoid another TCC reset. See the site brand section.

### How can I help?

- Test on a second Mac, Intel Mac, multiple displays, audio devices, macOS 14–26.
- Port the Windows host/client; see [WINDOWS.md](WINDOWS.md).
- Split the large services, add unit tests, implement FEC/adaptive bitrate.
- Improve docs/English/site/GIFs.
- Review security (input injection, file paths, clipboard, auth).
- Pick a **good first issue** or open a discussion with your environment.

### Can I use it commercially / redistribute it?

MIT allows commercial use, modification, and redistribution, provided the
copyright/license notice is included. No warranty. Apple framework terms and
any future codec licensing still apply.

### How do I set up my own two Macs?

1. Install v1.1.0 on both; grant Screen Recording + Accessibility on the host; click “重启 App” after a screen grant.
2. Host: enable “登录时启动 HGD Link” and “启动后自动开始托管”; keep the host logged in/unlocked (macOS cannot be controlled at the login window or with FileVault locked).
3. Client: add a saved device; use the host's `.local` name (shown in 连接信息) instead of a DHCP IP; the code is stored in the Keychain.
4. Use “同步剪贴板” off if you copy secrets on either side.
5. Two physical Macs are still required for real keyboard/mouse acceptance; loopback/self-control is not a substitute.

### Why did the keyboard self-test say “Secure Input” skipped?

macOS discards synthetic keyboard events while a password manager/secure field holds system Secure Input (`kCGSSessionSecureInputPID`). Close/focus away from that field and rerun. This is an OS security behavior; the app does not bypass it.

### Is HGD Link secure on a shared/guest LAN?

No. v1.1.0 still uses a 6-digit code that can be offline-cracked from an observed HMAC, has no transport encryption, reuses one token for media/file, does not authenticate the host, allows silent takeover, and auto-accepts files. Use only a trusted LAN or VPN; see SECURITY.md and issue #8.

### Can the host start without me logging in?

No. ScreenCaptureKit and input injection cannot run at the login window or with FileVault locked. “Unattended” means a logged-in, unlocked session with launch-at-login and auto-start host.
