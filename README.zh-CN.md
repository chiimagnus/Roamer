# Roamer

用命令行直接控制 Apple Vision Pro Simulator。

[English](README.md)

Roamer 可以在不操作 macOS 桌面 UI 的情况下自动化已经启动的 Apple Vision Pro Simulator：
启动 App、发送空间与键盘输入、检查 Accessibility 和 RealityKit 状态，
以及采集 Simulator 自身的音频和视频。

它**不会**移动 Mac 鼠标、发送宿主键盘输入、打开 Device Hub 或抢占焦点。

## Demo

### HappyPianist · 3D 输入 + 音画录制

用 head pose 和空间点击控制 3D 钢琴；这段视频本身也由 `roamer record` 录制。

https://github.com/user-attachments/assets/3fc5e790-6710-4c18-be45-f709901007c5

### Museum · 6DoF 移动 + 抓取/抛掷

直接在 visionOS 自带 Museum 中移动和转向，再用 `roamer drag` 抓取并抛出 RealityKit 演示球体。

https://github.com/user-attachments/assets/90f9315e-2f72-4616-9bbd-629760b671a0

## 环境要求

- Apple Silicon Mac
- macOS 26.6+
- Xcode 27+
- visionOS 27+ Apple Vision Pro Simulator
- 当前只启动一个 Apple Vision Pro Simulator

Roamer 依赖 Xcode / Simulator 私有接口，不支持更早的 Xcode 或 visionOS Simulator 版本。

## 安装

```bash
brew install chiimagnus/tap/roamer
```

Homebrew 现在直接安装预编译 Apple Silicon 程序，不再要求安装时从源码编译；
但运行 Roamer 仍需 Xcode 27 和 visionOS 27 Simulator。详见 [发布说明](docs/release.md)。

## 从源码构建

```bash
swift build -c release
.build/release/roamer --version
.build/release/roamer --help
```

以下示例以仓库当前构建为准，假设对应程序可通过 `roamer` 调用。
已安装的发行版本可能不同；使用新选项前先查看该程序的 `roamer --help`。

AI 辅助 visionOS 调试与验收请将完整的 [Roamer Skill](skills/roamer/)
（包含 references）安装到 Agent 的 Skills 目录。

## 快速开始

启动 App，并等待 Accessibility 可用：

```bash
roamer launch <bundle-id>
roamer wait <bundle-id>
```

截图：

```bash
roamer screenshot /tmp/avp.png
```

直接使用这张**原始 PNG** 的像素坐标发送空间输入：

```bash
roamer click 900 700
roamer drag 900 700 1200 700
```

检查正在运行的 App：

```bash
roamer observe <bundle-id> /tmp/roamer-observe
roamer scene <bundle-id> /tmp/roamer-scene
```

录制 10 秒 Simulator 音画：

```bash
roamer record 10 /tmp/roamer-recording
```

由 Simulator 原生帧通知触发 framebuffer 采集，先缩放再硬件编码，实时将视频与 Simulator-only PCM
写入同一个 MOV，不生成中间视频，也不二次编码。默认目标为最大 1080p、30 fps、HEVC。
如需原始像素尺寸、显示刷新率或保留诊断 WAV，可用以下选项；自定义帧率不得超过显示刷新率：

```bash
roamer record 10 /tmp/roamer-native --native --keep-raw
roamer record 10 /tmp/roamer-review --size 1280x720 --fps 24 --bitrate 2000000
```

可将录制作为后台命令，在 `recording.json` 进入 `recording` 状态后，
对该 Roamer 进程发送 SIGUSR1 正常提前结束；SIGINT/SIGTERM 表示取消。
更多选项见 `roamer record --help`。

完整命令语法以 `roamer --help` 为准。

## Roamer 能控制什么

- **App 生命周期：** `status`, `launch`, `wait`, `terminate`, `reboot`
- **空间输入：** `gaze`, `click`, `long-press`, `double-click`, `drag`, `magnify`, `rotate`
- **系统控制：** `home`, `pose`, `crown`, `indicator`
- **键盘：** `key`, `type`
- **检查与调试：** `screenshot`, `observe`, `press`, `scene`, `observe --debug`
- **采集与录制：** `audio status`, `audio capture`, `record`

## 使用指南

- [App 生命周期与截图](docs/features/simulator-control.md)
- [空间输入](docs/features/spatial-input.md)和[键盘输入](docs/features/keyboard-input.md)
- [Accessibility 检查](docs/features/accessibility.md)、
  [原生调试覆盖层](docs/features/debug-overlay.md)及[Scene 捕获](docs/features/scene-capture.md)
- [音频采集与音画录制](docs/features/audio-feedback.md)

[文档总索引](docs/README.md)另外提供架构、开发环境、测试、发布与私有接口边界。完整命令语法以 `roamer --help` 为准。

## 坐标规则

空间手势只接受最新 `roamer screenshot` 原始图片的像素坐标。

不要使用：

- macOS 屏幕坐标；
- 图片查看器缩放后的显示坐标；
- Accessibility 的 `nativeFrame`；
- Scene XYZ 坐标或 Roamer 生成的 Scene 图片坐标。

head pose、窗口布局或场景发生变化后，应重新截图再取点。

## 当前限制

- Roamer 只控制 Apple Vision Pro **Simulator**，不控制真实 Apple Vision Pro。
  即使 Mac 正通过 Mac Virtual Display／AirPlay 无线投屏到 AVP，也不代表具备 Simulator 控制通道。
- 最终空间命中仍由 visionOS hit-testing 决定，不能“点穿”前景窗口。
- `type` 当前只支持已验证的 visionOS English (US) 输入模式下的英文字母、数字和空格。
- Xcode 27 Apple Vision Pro Simulator 当前不支持通过 Roamer 发送 Command modifier。
- 私有接口不兼容时会明确失败，不会偷偷回退到 macOS 鼠标/键盘、旧数据或坐标猜测。

## 开发

开发者文档以英文为主。从 [AGENTS.md](AGENTS.md) 与 [docs 索引](docs/README.md) 开始；
唯一的测试完成标准在 [testing.md](docs/testing.md)，负责单元、真实 Simulator、
Fixture 和宿主安全验收。

基础验证：

```bash
swift test
swift build -c release
git diff --check
```

## License

AGPL-3.0。见 [LICENSE](LICENSE)。
