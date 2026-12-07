<div align="center">

<img src="assets/app-icon-256.png" width="112" alt="HGD Link">

# HGD Link

**免费、局域网直连、4.7MP/60 实测（最高 4K 预设）与 120fps 编码链路的开源远程桌面。**

macOS 版已可下载（v1.2.3）· Windows 版未构建，招募贡献者 · MIT License

> **当前边界：** 只有 macOS ↔ macOS（局域网，或用 Tailscale/WireGuard 组虚拟局域网）。**没有 Windows 客户端/主机，也没有跨互联网 relay/NAT 穿透或账号系统。** 详见 [docs/INTERNET.md](docs/INTERNET.md) 和 [issue #17](https://github.com/webVueBlog/hgd-link/issues/17)。

[![License: MIT](https://img.shields.io/badge/License-MIT-6fe7ff.svg)](LICENSE)
[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-111827.svg)](#快速开始macos)
[![Windows: planned](https://img.shields.io/badge/Windows-planned-ffc857.svg)](docs/WINDOWS.md)
[![good first issues](https://img.shields.io/github/issues/webVueBlog/hgd-link/good%20first%20issue?color=2de1c2&label=good%20first%20issues)](https://github.com/webVueBlog/hgd-link/labels/good%20first%20issue)
[![Website](https://img.shields.io/badge/website-live-2de1c2.svg)](https://webvueblog.github.io/hgd-link/)
[![GitHub release](https://img.shields.io/github/v/release/webVueBlog/hgd-link?color=8a5cff)](https://github.com/webVueBlog/hgd-link/releases)

[下载 macOS 版](https://webvueblog.github.io/hgd-link/downloads/HGD-Link-macOS-1.2.3.zip) · [验收主页](https://webvueblog.github.io/hgd-link/#acceptance) · [Windows 移植计划](docs/WINDOWS.md) · [参与贡献](CONTRIBUTING.md) · [Discussions](https://github.com/webVueBlog/hgd-link/discussions) · [English](README.en.md)

</div>

---

## 这是什么

HGD Link 是一个 **macOS 双端、局域网直连** 的高清高帧率远程控制软件：同一个 App 既能「作为主机」被控，也能「控制远程」。核心链路全部使用系统原生硬件能力：

```
ScreenCaptureKit 采集 → VideoToolbox HEVC/H.264 硬件编码
        → UDP 分片（低延迟、帧级重组、可丢帧）→ VideoToolbox 硬件解码
        → AVSampleBufferDisplayLayer 渲染
```

目标不是做一个“能连上”的远控，而是做一个 **免费、4.7MP/60 实测、120fps 编码链路、输入跟手** 的局域网远控。macOS 版已经能日常使用；Windows 版按 **主机 + 客户端完整对等** 计划推进，目前未构建，接受社区贡献。

## 已实现

- **高清高帧率**：极致预设原生分辨率 / 默认高清 2560px 采集；画质 流畅 / 均衡 / 高清 / 极致（最高 4K）；帧率 30 / 60 / 120；自动优先 HEVC，可强制 H.264
- **低延迟传输**：视频独立 UDP；输入、剪贴板、文件、音频独立通道，互不阻塞
- **鼠标键盘**：绝对定位 + 相对鼠标模式；单击/双击/右键/中键/拖拽/滚轮/修饰键/Caps Lock；点击前强制同步位置；黑边不误点击；失焦自动释放
- **本机自控**：主机和控制端在同一台 Mac 时，可隐藏控制端窗口，把物理鼠标经主机回注本机；注入事件带标记防回环；`⌃⌘Q` 退出
- **系统声音**：48 kHz 立体声 PCM；客户端音量/静音；设备切换自动恢复；3 帧预缓冲 + 200 ms 队列上限
- **文件与剪贴板**：双向文件（拖拽/多选/进度/取消/断线清理）；文本 + PNG 图片剪贴板；大图走独立 file 通道
- **多显示器**：热插拔发现；两端都可切换共享屏；当前共享屏实时同步
- **连接可靠性**：HMAC 挑战响应、高熵连接码、认证限速、10 秒超时、断线持续自动重连、新设备接管旧会话（**无主机批准，属于安全风险**）
- **v1.2.3 安全/质量**：125-bit 连接码与主机身份证明（协议 v2，拒绝静默降级）；视频/音频/文件分离 token；主机码从 UserDefaults 迁入登录钥匙串；文件 8 GB/并发上限、声明大小校验、O_EXCL 独占创建、隔离标记；Secure Input 时键盘暂停并释放；编码在途背压；剪贴板关闭期间内容不补发；主机“复制诊断信息”和客户端诊断日志；主机复制连接码/连接信息，控制端一键粘贴填完；PTS/预认证/重组上限/握手超时等协议加固；**⌃⌘K 可释放键盘给本机**；22 项单测
- **两台电脑日常使用**：保存设备/地址簿，连接码存入登录钥匙串；主机显示 `.local` 主机名（DHCP 换 IP 也能连）；登录时启动 + 自动托管 + 等待连接时防休眠
- **剪贴板隐私**：跳过密码管理器标记的 Concealed/Transient 内容；控制端可单独关闭同步；复制连接码标记为 Concealed
- **权限体验**：不自动弹系统授权框；2 秒轮询状态；显示当前 App 路径；可重启 App 生效
- **桌面体验**：菜单栏常驻、窗口尺寸记忆、全屏自动隐藏工具栏、控制期间防休眠、实时 FPS/码率/RTT/丢帧统计

## 实测性能

| 场景 | 结果 |
| --- | --- |
| 4.7MP 2704×1756 @60 | **49–57 fps，0 丢帧，RTT 0.2–0.9 ms（最高 4K 预设未在 4K 屏实测）** |
| 1080p 1920×1246 @60 | 51–57 fps，RTT <2 ms |
| 1080p @120 编码 | 128.1 fps |
| 1440p @120 编码 | 96.5 fps |
| 2704×1756 @120 编码 | 76.7 fps（4.7 MP 达不到 120） |
| 解码吞吐 | 655–1048 fps |
| 音频 | 48 kHz 立体声，约 50 包/秒，48000 帧/秒 |
| CPU / 内存 | 1080p60 自测约 8–10% 平均 CPU、~50 MB RSS |

> 数据来自 `--self-test` / `--encoder-bench` 与 GUI 实时统计；不是理论值。120 fps 端到端需要 120 Hz 显示器 + 足够编码吞吐。

## 验收状态

完整 25 项验收表在 [验收主页](https://webvueblog.github.io/hgd-link/#acceptance) 与 [docs/ACCEPTANCE.md](docs/ACCEPTANCE.md)。可重复验证：`./scripts/verify.sh`（默认 19 项自动检查通过；带 --self-test 20 项通过；0 失败）；TCC/双机/4K/Windows 等手动或阻塞项见 [docs/VERIFICATION.md](docs/VERIFICATION.md)。

| 状态 | 数量 | 说明 |
| --- | --- | --- |
| ✅ 通过 | 17 | 有自测或实机证据 |
| ⚠️ 部分 | 5 | 120fps 端到端、双屏、无人值守、保存设备、架构拆分 |
| ❌ 阻塞 | 3 | 双击启动 TCC 需一次系统设置 –/+；两台 Mac 实机缺硬件；Windows 版缺 Windows 环境 |

**不造假打勾**：TCC 是 macOS 按代码签名识别的安全边界；两台 Mac 和 Windows 需要真实硬件/系统环境。相关事项已拆成公开 issue，欢迎有条件的贡献者认领。

## 不用两台 Mac 也能贡献

这个项目希望成为 **社区共同维护** 的远控工具，不是一个人的作品：

- **不需要硬件**：`cd app && swift test` 跑 22 项单测；视频重组、输入释放、协议 fixtures、英文站点、无障碍标签都可以直接提交。
- **有第二台 Mac**：双机验收、Intel/macOS 14–15、双屏、4K/120Hz、Wi-Fi 丢包，按 [验收表](docs/ACCEPTANCE.md) 报 PASS/FAIL。
- **有 Windows**：从 [协议 fixtures](https://github.com/webVueBlog/hgd-link/issues/15) 开始，不需要先有完整 Windows 构建；没有真实测试前不发布安装包。
- **会设计/文档**：脱敏截图/GIF、英文 UI、教程、FAQ；见 [good first issues](https://github.com/webVueBlog/hgd-link/labels/good%20first%20issue)。

先看 [CONTRIBUTING.md](CONTRIBUTING.md)、[Start here 讨论](https://github.com/webVueBlog/hgd-link/discussions/10) 和 [推广计划](docs/LAUNCH.md)。所有讨论请遵守 [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md)。

## 快速开始（macOS）

```bash
git clone https://github.com/webVueBlog/hgd-link.git
cd hgd-link/app
swift build -c release
./build.sh          # 生成 build/HGD远程.app
./install.sh        # 安装到 /Applications（会删除 build 副本，避免授权错位）
```

首次安装需要：

1. ad-hoc 签名：首次打开请在 **系统设置 → 隐私与安全性 → 仍要打开**（macOS 15+ 已移除右键“打开”绕过 Gatekeeper）。
2. 系统设置 → 隐私与安全性 → **录屏与系统录音** → 用 **+** 添加 `/Applications/HGD远程.app`
3. 系统设置 → 隐私与安全性 → **辅助功能** → 用 **+** 添加同一个 App
4. 回 App 权限卡点「重启 App」，再启动主机
5. 控制端输入主机地址、端口 `17999` 和高熵连接码（29 字符）；升级 v1.2.3 时旧 6 位码会轮换，保存设备需要重新输入

> 本项目使用 ad-hoc 签名；每次重新构建/安装都会改变 CDHash，TCC 需要重新登记。长期方案见 [稳定签名 issue](https://github.com/webVueBlog/hgd-link/issues)。

无窗口端到端自测：

```bash
cd app
swift test
HGD_PASSWORD=123456 "./build/HGD远程.app/Contents/MacOS/HGDRemote" --self-test
# 可选：
HGD_TEST_QUALITY=3 HGD_TEST_FPS=60 "./build/HGD远程.app/Contents/MacOS/HGDRemote" --self-test
"./build/HGD远程.app/Contents/MacOS/HGDRemote" --encoder-bench
```

自测覆盖视频、音频、双向文件、文件取消、切屏、鼠标/双击/拖拽/右键/中键/滚轮/修饰键/键盘注入、断线重连、剪贴板文本/图片、认证限速。**自测需要宿主终端具备屏幕录制/辅助功能权限。** 单显示器时切屏会明确标记 SKIP，Secure Input 时键盘也会标记 SKIP，不再冒充 PASS；22 项单元测试在 `swift test` 中运行。

## 架构

```
UI (SwiftUI/AppKit)
  MainView / HostPane / ClientPane / VideoStage / SelfControl
    HostViewModel / ClientViewModel
      HostService / ClientService (RemoteCore)
        TCP control：认证、心跳、输入、显示器、剪贴板控制
        TCP file：文件传输 + 剪贴板大图
        UDP video/audio
        CaptureEngine → VideoEncoder → UDP 分片
        UDP 重组 → VideoDecoder → AVSampleBufferDisplayLayer
        AudioCaptureEncoder → UDP → AudioPlayer
        InputInjector / ClipboardSync / FileSender/Receiver
```

- `Sources/RemoteCore`：协议、字节读写、TCP/UDP、采集、编解码、音频、文件、剪贴板、输入注入
- `Sources/HGDRemote`：AppKit/SwiftUI 界面、视频渲染、输入捕获、本机自控、菜单栏、自测
- 详细设计、已知问题与重构建议：[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)
- Windows 完整对等移植：API 映射、协议、里程碑、贡献方式：[docs/WINDOWS.md](docs/WINDOWS.md)

**已知技术债（欢迎贡献）**：HostService/ClientService 偏大；输入指针映射有重复；视频重组每帧分配 `[Data?]`；UDP 无 FEC/重传与自适应码率；22 项单测覆盖协议/文件/剪贴板，缺重组与注入释放测试，CI 尚未启用；UDP/control 未加密（仅限可信局域网）；仍无主机批准/可信设备与主动接管确认；CaptureEngine 回调跨队列；DisplayInfo 未带 origin。

## 目录结构

```
.
├── app/                  macOS Swift/SwiftPM 源码
│   ├── Sources/RemoteCore
│   ├── Sources/HGDRemote
│   ├── Resources/
│   ├── Tools/
│   ├── build.sh
│   └── install.sh
├── docs/                 架构、验收、Windows、路线图、构建、推广
├── index.html            验收/下载主页（GitHub Pages）
├── styles.css
├── app.js
├── assets/               品牌图标
├── downloads/            macOS 安装包
└── .github/              Issue/PR 模板、CODEOWNERS
```

## AI review agents

The repo includes ten read-only review agents in `.zcode/agents/` (architecture, product, performance, security, QA, Windows, release, accessibility/i18n, protocol fuzz, license/dependency). See [docs/AGENTS.md](docs/AGENTS.md). They are used before releases; they do not edit code or bypass TCC.

## 参与贡献

这个项目希望成为一个 **社区共同维护** 的远控工具：

- 有 macOS：帮测双机、不同 macOS 版本、Intel/Apple Silicon、显示器/音频设备、权限流程
- 有 Windows：认领 [Windows 完整对等移植](docs/WINDOWS.md)，从协议客户端或 DXGI 采集开始
- 会 Swift：拆分 HostService/ClientService、补单元测试、优化视频重组、做 FEC/自适应码率
- 会设计/文档：站点、英文 README、录屏/GIF、使用教程、FAQ
- 会安全：威胁建模、传输加密、文件路径/剪贴板/输入注入审计

先看 [CONTRIBUTING.md](CONTRIBUTING.md) 和 [good first issues](https://github.com/webVueBlog/hgd-link/labels/good%20first%20issue)。所有讨论请遵守 [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md)。

## 安全与隐私

- 设计场景是 **可信局域网**；v1.2.3 使用 125-bit 高熵连接码、主机身份证明（协议 v2）、媒体/文件分离 token、主机码钥匙串、文件大小/并发/完整性检查和接收隔离；旧 6 位码在升级时轮换。**传输仍未加密**，也未实现主机批准/可信设备和主动接管确认；不要直接把端口暴露到公网，远程访问请用 VPN/Tailscale。
- 主机可在设置中关闭文件接收；Secure Input 激活时键盘注入会暂停并释放按键，不会绕过系统安全输入。
- 剪贴板、文件、输入注入都具备真实权限；只连接你信任的主机。
- 漏洞请通过 GitHub Security Advisories 私下报告，见 [SECURITY.md](SECURITY.md)。

## 开源就绪度

这个项目 **值得作为“局域网 alpha”开源**：硬件链路、协议、自测、文档、测试和审查智能体都是真实的；但它 **还不是** 可直接推荐给公网/生产环境的成品。逐项评分、每个模块是否值得开源、P0/P1/P2 补齐清单见 [docs/OPEN_SOURCE.md](docs/OPEN_SOURCE.md)。

## License

[MIT](LICENSE) © 2026 HGD Link contributors

> HGD Link 是项目品牌名；当前 macOS 安装包内应用名仍为「HGD远程」。新品牌/新图标将在 Windows 版一起统一构建；单改名称/图标需要重新签名并重置 TCC。
