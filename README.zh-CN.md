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
- 执行设备操作时至少启动一个 Apple Vision Pro Simulator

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

AI 辅助 visionOS 调试与验收可将轻量的 [Roamer Skill](skills/roamer/)
安装到 Agent 的 Skills 目录。它直接从已安装的 CLI 发现能力，不另行维护命令手册。

## XCUITest 集成

源码包提供仅用于测试目标的 `RoamerAutomation`，可以在同一个原生 visionOS Simulator
测试方法中直接调用类型化相机、截图、录制、AX、场景及输入能力。正式 App 不依赖此库，
宿主与测试端须使用相同源码版本。详见 [可编程自动化](docs/features/automation.md)。

## 选择 Simulator

```bash
roamer devices
roamer --device "$UDID" status
roamer --device "$UDID" screenshot /tmp/avp.png
roamer --device-set "$DEVICE_SET" devices
```

从设备列表复制准确的 UDID。同时启动多台受支持的 Simulator 时，必须指定
`--device`。使用独立的 CoreSimulator Device Set 时，在命令前同时指定
`--device-set "$DEVICE_SET"`。同一自动化流程始终使用相同选择参数，不保存全局当前设备。
下方未带选择参数的示例要求默认集合中只有一台符合条件的已启动 AVP。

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

通过 Simulator 原生帧通知和硬件编码，将视频及 Simulator-only 音频实时写入一个同步 MOV。
画质参数、录制产物与正常提前结束的用法见 `roamer record --help`。

## XCUITest 集成

当前源码提供仅供测试目标链接的 `RoamerAutomation` SwiftPM Library，
通过单次本地宿主进程直接在测试中控制相机、截图与交还。
详见[可编程自动化](docs/features/automation.md)。

## 发现命令

使用实际执行版本自带的帮助查看当前能力、语法、示例、输出契约与副作用：

```bash
roamer --help
roamer observe --help
roamer audio --help
roamer audio capture --help
roamer help record
```

查看帮助和版本无需启动 Simulator。以已安装版本声明的帮助入口为准；
较早发行版可能只有根级帮助。

## 使用指南

- [可编程自动化](docs/features/automation.md)
- [App 生命周期与截图](docs/features/simulator-control.md)
- [空间输入](docs/features/spatial-input.md)和[键盘输入](docs/features/keyboard-input.md)
- [Accessibility 检查](docs/features/accessibility.md)、
  [原生调试覆盖层](docs/features/debug-overlay.md)及[Scene 捕获](docs/features/scene-capture.md)
- [音频采集与音画录制](docs/features/audio-feedback.md)

[文档总索引](docs/README.md)另外提供架构、开发环境、测试、发布与私有接口边界。命令用法以实际执行版本的根级及子命令帮助为准。

## 坐标规则

空间手势只接受最新 `roamer screenshot` 原始图片的像素坐标。

不要使用：

- macOS 屏幕坐标；
- 图片查看器缩放后的显示坐标；
- Accessibility 的 `nativeFrame`；
- Scene XYZ 坐标或 Roamer 生成的 Scene 图片坐标。

head pose、窗口布局或场景发生变化后，应重新截图再取点。

截图及原生视角下的注视、手势均不改变相机。
仅在需要改变视角时使用 `pose`。相机被覆盖后，交还用户控制前必须对同一 Simulator
执行 `roamer handoff`，保留原有视线标记状态。
详见[相机控制与交接](docs/features/spatial-input.md#camera-control-and-handoff)。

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
