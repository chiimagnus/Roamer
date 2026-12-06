# Simulator 音频与音画录制

负责 `audio status`、`audio capture` 和 `record` 的长期边界。

## Invariants

- `audio status` 只读当前 AVP Simulator 的输入/输出路由和可用宿主设备；查询失败直接报错，
  不用缓存或 plist 冒充当前结果。
- `audio capture` 只采集启动时属于当前 AVP Simulator 的音频进程集合；
  集合内进程稍后开始输出时会原生刷新 tap，新启动的进程仍不会动态加入，也不会混入 Mac 其它 App。
- `record` 使用 Simulator 原生 framebuffer 录像，并复用同一套音频采集；不建立第二套音频后端，
  也不回退桌面录屏。
- 默认成片采用 AVFoundation 原生缩放和编码：最大 1920×1080、不放大源画面、30 fps、
  HEVC、目标视频码率 4 Mbit/s。保留画面比例、方向、PCM 音频和共同时间窗。
  `--native` 使用 passthrough 保留源视频质量与帧率；H.264、HEVC 均由 Simulator 原生采集支持。
  只有导出结束、实际音画轨覆盖共同时间窗且样本可解码，才允许发布最终成片。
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

原生画质使用 AVFoundation 异步 `export(to:as:)`；轻量成片使用同一合成时间轴上的
AVAssetReader、视频 composition 和 AVAssetWriter，将音视频样本交替提交，最多各保留一个
待提交样本。平均码率是软目标，另设置一秒窗口 150% 目标视频码率的 VideoToolbox 数据率限制，
减少短片起始码率超调。最终体积仍取决于实际画面、PCM 音频、时长及容器开销，
不能将目标码率解释成整份文件的硬大小上限。导出任务由本轮 muxer 持有；
SIGINT／SIGTERM 和调用方 Task 取消均使本轮失败。开始前收到中断时立即拒绝，
不调用尚未运行的 export session 的取消接口。编码无写入进展时终止。
合成失败不得发布 completed，保留已有原始媒体和失败清单。

## 输出与状态

`audio capture` 的输出目录必须是新目录：

- `audio.wav`：本次 PCM；
- `audio.json`：音频来源、格式、路由和时间信息的唯一真源。

`audio.json state=recording` 只在第一批真实音频到达后发布；采集时长按实际帧数计算。
SIGINT / SIGTERM 会停止本轮采集、保留已有证据并清理本轮资源。

`record` 使用本轮私有新目录中的 `video.mov`、`audio.wav` 完成同步合成。
成功默认只保留 `recording.mov`、`recording.json` 和 `audio.json`；
`--keep-raw` 同时保留原始视频及 WAV。录制期间仍需要原生视频和音频临时空间，轻量设置
控制最终成片而不是 Simulator framebuffer 的采集分辨率。

两个 manifest 均使用 schemaVersion 2：
- `recording.json` 记录文件关系、同步时间轴、请求选项、实际源及成片的视频格式与文件字节数。
- `audio.json` 仍是音频来源、格式、路由和时间信息的唯一真源；WAV 被清理时省略 `audioFile`。
- 文件路径字段仅指实际存在的原始文件或已验证的最终成片；缺失字段不能被消费者当作固定路径。
- `state=recording` 只在视频和音频都 ready 后发布。
- `state=finalizing` 表示最终媒体已验证，正在清理中间素材；此状态不能视为整次操作完成。
  清理失败报告 failed，保留已验证成片及剩余原始证据；如进程在清理中被强杀，需要重新核实文件。
  全部发布及清理操作成功后才进入 completed。

视频先 ready，再启动音频；两者使用同一宿主时钟建立共同时间窗。最终成片裁掉视频启动前导，
不加入经验延迟。固定时长完成必须覆盖请求窗口；正常提前结束使用实际采集帧数，
任一原始媒体不足该时间窗时失败。
等待 `recording.json` 的 `state=recording` 后，调用方可向自己启动的 Roamer 进程发送 SIGUSR1
正常完成（shell 后台任务的 PID 或清单中的 `recordingProcessPID`，不是 `videoProcessPID`）；
SIGINT／SIGTERM 仍表示取消，准备阶段提前完成请求明确失败。
调用方在目标 App 实际停止、交互完成或验收画面达到终点时发出完成请求，不根据预设延时猜测。
`completionReason` 区分达到时长和主动完成；视频子进程意外退出时停止音频并报告失败。

## 私有边界

路由状态只来自当前 CoreSimulator HostRoute；私有协议或 selector 不符合当前 runtime 时 fail fast，
不通过 KVC、Device Hub 文案、Apple plist 或旧结果猜路由。

CoreAudio Process Tap 独立负责 PCM；HostRoute 只提供路由状态。
瞬时 AudioObjectID、tap、aggregate 和录制子进程状态都不写入 `SimulatorStateStore`。

## 验证

真实验收重点验证：

- Simulator tone 能被采到，宿主干扰被隔离；
- 正常结束、SIGUSR1 提前结束、SIGINT／SIGTERM 取消及音源退出后无本轮资源残留；
- A/V 可解码并同步；本地原生媒体集成回归还检查 H.264、HEVC、PCM16、裁切、方向、双轨、
  尺寸、帧率、原始媒体按需清理、错误参数、导出失败、任务取消和独立并发导出；
- audio route、macOS 前台 App 和鼠标前后不变。

完整规则见 [测试与验收](../testing.md)。
