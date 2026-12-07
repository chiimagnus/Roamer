# Simulator 音频与音画录制

负责 `audio status`、`audio capture` 和 `record` 的长期边界。

## Invariants

- `audio status` 只读当前 AVP Simulator 的输入/输出路由和可用宿主设备；查询失败直接报错，
  不用缓存或 plist 冒充当前结果。
- `audio capture` 只采集启动时属于当前 AVP Simulator 的音频进程集合；
  集合内进程稍后开始输出时会原生刷新 tap，新启动的进程仍不会动态加入，也不会混入 Mac 其它 App。
- `record` 使用 Simulator 原生 framebuffer 录像，并复用同一套音频采集；不建立第二套音频后端，
  也不回退桌面录屏。
- 最终 MOV 使用 AVFoundation passthrough 合成：保留 H.264 视频编码、原视频方向、
  原始 PCM 音频以及共同时间窗；只有真实导出结束且双轨可读才算完成。
- 本模块不修改用户 Input / Output route，因此失败或中断时没有“恢复路由”步骤。
- Roamer 整体要求 macOS 26.6+、Xcode 27+ 和 visionOS 27+ Simulator；
  CoreAudio Process Tap 的更早 availability 不再作为产品兼容基线。

## 捕获状态与失败恢复

CoreAudio Process Tap 负责本轮 Simulator 来源的 PCM，HostRoute 只提供路由状态。
采集与合成视频有各自的生命周期；停止、中断和失败后必须释放本轮 tap、aggregate 和录制子进程，
不向宿主录音后端回退。
采集只允许原有进程身份参与 tap 刷新；原对象退出后不加入新进程。
注销监听器时，只有 HAL 返回对象无效且当前 process list 确认对象不存在，才视为已释放；
其它错误保留为真实失败。先终止刷新，再清理 IOProc 与 writer。
写入错误或持续无音频帧进展使采集失败，不无限等待。

最终合成使用 AVFoundation 的异步 `export(to:as:)`，导出任务由本轮 muxer 持有；
SIGINT／SIGTERM 和调用方 Task 取消应取消**同一个**导出任务，不使用旧回调、
旧状态轮询或 `cancelExport()`。在导出开始前已收到中断时必须立即拒绝，
不能先对尚未运行的 export session 执行取消再启动（该次序曾触发原生异常）。
合成失败不得发布 completed 状态，原始 `video.mov`、`audio.wav` 与失败 manifest 仍须保留。

## 输出与状态

`audio capture` 的输出目录必须是新目录：

- `audio.wav`：本次 PCM；
- `audio.json`：音频来源、格式、路由和时间信息的唯一真源。

`audio.json state=recording` 只在第一批真实音频到达后发布；采集时长按实际帧数计算。
SIGINT / SIGTERM 会停止本轮采集、保留已有证据并清理本轮资源。

`record` 额外保留 `video.mov` 和最终 `recording.mov`；
`recording.json` 只负责 A/V 文件关系与同步时间轴，不复制 `audio.json` 的音频事实。
`state=recording` 只在视频和音频都 ready 后发布。

视频先 ready，再启动音频；两者使用同一宿主时钟建立共同时间窗。最终成片裁掉视频启动前导，
不加入经验延迟。固定时长完成必须覆盖请求窗口；正常提前结束使用实际采集帧数，
任一原始媒体不足该时间窗时失败。
等待 `recording.json` 的 `state=recording` 后，调用方可向自己启动的 Roamer 进程发送 SIGUSR1
正常完成；SIGINT／SIGTERM 仍表示取消，准备阶段提前完成请求明确失败。
`completionReason` 区分达到时长和主动完成；视频子进程意外退出时停止音频并报告失败。

## 私有边界

路由状态只来自当前 CoreSimulator HostRoute；私有协议或 selector 不符合当前 runtime 时 fail fast，
不通过 KVC、Device Hub 文案、Apple plist 或旧结果猜路由。

CoreAudio Process Tap 独立负责 PCM；HostRoute 只提供路由状态。
瞬时 AudioObjectID、tap、aggregate 和录制子进程状态都不写入 `SimulatorStateStore`。

## 验证

真实验收重点验证：

- Simulator tone 能被采到，宿主干扰被隔离；
- 正常结束和 SIGINT 后无本轮资源残留；
- A/V 可解码并同步；本地原生媒体集成回归还检查实际 H.264、PCM16、首帧裁切、方向、双轨、
  原始文件不变、导出失败、任务取消和独立并发导出；
- audio route、macOS 前台 App 和鼠标前后不变。

完整规则见 [测试与验收](../testing.md)。
