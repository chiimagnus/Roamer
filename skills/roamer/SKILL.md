---
name: roamer
description: 使用 Roamer CLI 操作 Apple Vision Pro Simulator，观察、测试和验收 visionOS App 的界面、空间交互、RealityKit 场景及音画表现。不用于实体 AVP 或 macOS 桌面自动化。
---

# Roamer

使用 `roamer` 完成 visionOS Simulator 中的实际用户操作与验收。
不通过 Peekaboo、Computer Use、宿主鼠标键盘或 Device Hub 窗口绕过 CLI；
Xcode 原生构建、安装和自动化测试仍使用各自的工具。

## 确认当前环境

先确认将使用的可执行文件，并读取其实际帮助：

```bash
command -v roamer
roamer --version
roamer --help
```

同一版本号的安装版与开发构建可能具有不同能力，始终以实际执行的二进制为准。
需要新功能时使用已验证且获授权的构建，不擅自覆盖已安装 CLI，也不猜测参数。
只有一个已启动的 Apple Vision Pro Simulator 时才能操作；没有设备或存在歧义时先诊断，
不擅自启动、重启或关闭设备。严格只读的设备清点使用 `xcrun simctl list devices booted -j`：
Roamer 的普通设备绑定（包括 `status` 和截图）可能自动开启原生 Show Gaze Target，
`indicator off` 并非持久设置。

## 观察、操作、复验

- 确认目标 bundle ID、设备和运行实例。需要启动时用 `launch`，需要 AX 就绪时用 `wait`；
  `wait` 不启动 App，进程已启动也不等于界面或键盘已就绪。
- 只检查静态画面用 `screenshot <新文件路径>`；需要界面语义时用
  `observe <bundle-id> <new-output-dir>`，读取 `observation.json` 和其中引用的实际截图。
  AX 的 status、各属性 errorCode 及 supportedActions 必须按真实值解释；
  failed/unavailable 不是空树，AX 与截图不是同一原子帧，截图覆盖整个 Simulator。
- 节点明确支持 Press 时优先使用 `press <bundle-id> <node-id>`。
  节点必须来自当前实例的最新观察，界面变化后重新观察，不复用旧 PID 或旧节点。
- 需要实际空间手势时，先取得最新 `roamer screenshot` 的原始 PNG，
  从原图像素确定 gaze、click、drag、magnify、rotate 等命令的位置。
  缩放预览只能用于查看；不得把 AX nativeFrame、场景几何图或 XYZ 当成截图像素，
  不通过猜测比例或偏移转换不同坐标域。遮挡和命中由 visionOS 决定。
- pose、Crown、home 会改变视点、沉浸度或系统界面；仅在任务需要时使用。
  键盘输入发往实际输入焦点，先确认目标文本框可接收。
  `type` 的字符和输入法限制、`key` 的修饰键以当前帮助为准，不用宿主粘贴或自动切换输入法补救。
- 操作后读取新的画面、AX 或 App 实际状态，验证预期效果；ACK 或 ok 只表示命令执行。
  超时、partial 或结果不明时先检查实际状态，不盲目重放点击、输入或手势。

## 空间场景与几何

需要 XYZ、实体边界的视觉调试时使用 `observe --debug`（完整参数见帮助）；
它临时改变原生覆盖层，核对恢复结果。
需要 RealityKit 实体层级、变换或模型自身 bounds 时才使用 `scene <bundle-id> <new-output-dir>`。
scene 会短暂 attach/暂停目标，必须允许这一副作用；不接管已有 debugger，
结束后核对 `scene.json` 的 debuggerDetached 与实际恢复状态。
每个 scene 的 reference space 独立；localModelBounds 不是子树 bounds 或碰撞形状，
布局图、原生 capture 和 screenshot 不是同一帧。

## 音频与录像

按需要选择证据，不默认录制整个测试流程：

- 静态界面、材质、建模和灯光：截图；碰撞、算法和性能：实际数值、测试或必要的 trace。
- 只检查声音：`audio status` 查询路由，`audio capture` 保存 PCM 与 audio.json。
  音源集合在开始时冻结，覆盖当前 Simulator 的输出而非仅一个 App；
  先准备目标进程，不能假定录制中新增进程会被采集。
- 连续运动、手势观感、音画同步或用户要求的演出才使用 `record`。
  准备好场景后开始，动作结束后停止，不录无关启动、等待和退出阶段。
  完整演出的最终验收才录必要的整段演出。
- 先查实际 `roamer record --help`。支持新版参数时默认使用紧凑录制；
  仅需原始像素细节或原生刷新率时用 `--native`（有损、实际帧率需核对）。
  自定义尺寸、fps 和码率按帮助使用，不与 native 混用；`--keep-raw` 只用于需要独立 PCM 证据的诊断。
- 需要边录边操作时，启动本轮独占的录制进程，等待 recording.json 的 state=recording 后再执行动作。
  只有当前二进制明确支持正常提前结束时，核对清单 recordingProcessPID 与自己启动的活进程一致，
  再向该进程发送 SIGUSR1；SIGINT/SIGTERM 是取消，不是成功结束。
  等待本轮进程退出，核对最终清单 state=completed、实际媒体路径、时长、音视频轨及帧数，
  需要音画同步时独立解码验证，不以文件存在或静音证明有声演出通过。

## 文件与资源归属

observe、scene、audio capture、record 都使用父目录已存在、目标目录尚不存在的独立路径。
在开发项目的忽略目录或专属临时目录保存本次证据，不覆盖旧清单。
仅保留用户需要的成片、必要清单与有价值的失败证据；已归档的重复临时媒体才按授权清理。
不默认上传截图、AX、scene、音频或视频。不结束他人启动的 App、录制、debugger 或 Simulator，
不改变宿主音频路由。能力不支持或 ABI 不匹配时按 CLI 错误诊断，不回退宿主操作或伪造结果。

具体参数以当前 CLI help 为真源；需要输出语义、平台限制或开发验收细节时，
查阅 [Roamer 功能文档索引](https://github.com/chiimagnus/Roamer/blob/main/docs/README.md)。
开发 Roamer 本身遵循仓库 AGENTS.md，不把本 Skill 当作开发规范。
