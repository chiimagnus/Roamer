# Roamer

通过命令行或 XCUITest 直接自动化 Apple Vision Pro Simulator，无需操作 macOS 桌面。

[English](README.md)

- **交互式开发与调试：** 控制相机、发送空间手势和键盘输入、检查 Accessibility 与 RealityKit 场景、录制模拟器音画。
- **可重复的自动化测试：** 在 [XCUITest](docs/features/automation.md) 中直接使用仅供测试的 Swift API，结合原生 UI 交互与断言。
- **AI 辅助开发：** 将 [Roamer Skill](skills/roamer/SKILL.md) 安装到 Agent 的 Skills 目录。它根据实际使用的 CLI 和源码包发现能力，不另行维护命令手册。

## 环境要求

- Apple Silicon Mac，macOS 26.6+
- Xcode 27+，安装 visionOS 27+ Apple Vision Pro Simulator runtime
- 执行设备操作时需启动 Apple Vision Pro Simulator

Roamer 使用 Xcode 和 Simulator 的私有接口，不控制真实 Vision Pro，包括 Mac Virtual Display 或 AirPlay。
它不移动 Mac 鼠标、不发送宿主键盘输入、不打开 Device Hub、不抢占前台焦点；不支持的接口会明确报错。

## 安装

```bash
brew install chiimagnus/tap/roamer
roamer --version
roamer --help
```

Homebrew 安装预编译的 Apple Silicon CLI 和许可证。
命令帮助内置于程序中，可离线查看，无需启动 Simulator。
使用 `roamer <command> --help` 查询实际安装版本的语法，完整指南见对应 Git Tag。
设备操作仍需本机 Xcode 和 Simulator runtime。详见[发布说明](docs/release.md)。

也可在源码仓库中构建：

```bash
swift build -c release
.build/release/roamer --help
```

## 快速开始

启动 Apple Vision Pro Simulator，通过 Xcode 或 `simctl install` 安装目标 App。
列出设备，复制目标 Simulator 的 UDID，整个操作流程使用同一设备。

```bash
roamer devices
UDID="YOUR-SIMULATOR-UDID"
APP="com.example.App"
out="$(mktemp -d /tmp/roamer-evidence.XXXXXXXX)"

roamer --device "$UDID" status
roamer --device "$UDID" launch "$APP"
roamer --device "$UDID" screenshot "$out/screenshot.png"
```

打开原始 PNG，确定实际目标的像素坐标。例如目标位于 (900, 700)：

```bash
roamer --device "$UDID" click 900 700
```

重新截图或检查 App，核对实际操作结果。
以下命令用于检查原生 Accessibility、场景几何或录制十秒音画。
读取 AX 需要 Simulator 无障碍服务可用；场景捕获会短暂暂停目标 App。

```bash
roamer --device "$UDID" observe "$APP" "$out/observation"
roamer --device "$UDID" scene "$APP" "$out/scene"
roamer --device "$UDID" record 10 "$out/recording"
```

使用独立 CoreSimulator Device Set 时，在命令前添加 `--device-set <path>`。详见[设备选择](docs/features/simulator-control.md)。

空间输入使用原始截图的像素坐标，不能使用 AX frame、Scene 坐标或缩放后的预览坐标。
场景或视角改变后重新截图。
使用 `pose` 改变相机后，在结束操作或可恢复失败时，对同一设备执行 `handoff`，再交还用户控制。

## XCUITest

无需新建 Swift Package 或 App 工程。在现有 Xcode 项目中添加本仓库作为 Package 依赖，
版本与 CLI 一致；仅将 `RoamerAutomation` 产品链接到 visionOS UI Testing Target，
然后在测试代码中使用 `import RoamerAutomation`。
在 App 仓库中沿用快速开始里的设备 UDID 和 App Bundle ID，并替换工程及 Scheme 名称：

```bash
roamer test --help
roamer --device "$UDID" test "$APP" -- -project ExampleApp.xcodeproj -scheme ExampleApp
```

Roamer 自动运行 Scheme、管理宿主并保存测试报告与取证文件，正式 App 无需依赖 Roamer。
[完整 XCUITest 集成指南（英文）](docs/features/automation.md)提供工程配置、
首个测试、Swift API 示例与排障流程。

## Demo

### HappyPianist · 3D 输入 + 音画录制

用 head pose 和空间点击控制 3D 钢琴；这段视频本身也由 `roamer record` 录制。

https://github.com/user-attachments/assets/3fc5e790-6710-4c18-be45-f709901007c5

### Museum · 6DoF 移动 + 抓取/抛掷

直接在 visionOS 自带 Museum 中移动和转向，再用 `roamer drag` 抓取并抛出 RealityKit 演示球体。

https://github.com/user-attachments/assets/90f9315e-2f72-4616-9bbd-629760b671a0

## 使用指南

- [设备选择、App 生命周期与截图](docs/features/simulator-control.md)
- [空间输入与相机交还](docs/features/spatial-input.md)
- [键盘输入与支持字符](docs/features/keyboard-input.md)
- [Accessibility 检查与 Press](docs/features/accessibility.md)
- [调试覆盖层](docs/features/debug-overlay.md)与[场景捕获](docs/features/scene-capture.md)
- [音频与录制](docs/features/audio-feedback.md)
- [XCUITest 集成](docs/features/automation.md)

在 `roamer --help` 中发现命令，再查看对应帮助获取具体语法。查看帮助与版本无需启动 Simulator。

## 开发

从 [AGENTS.md](AGENTS.md) 和[文档总索引](docs/README.md) 开始。
[开发环境](docs/development.md)说明本地构建，[测试](docs/testing.md)定义验收标准。
开发者文档以英文为主。

## 许可证

AGPL-3.0。见 [LICENSE](LICENSE) 与 [NOTICE](NOTICE.md)。
