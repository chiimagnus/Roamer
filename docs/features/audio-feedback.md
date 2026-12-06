# Simulator 音频与音画录制

负责 `audio status`、`audio capture` 和 `record` 的长期边界。

## Invariants

- `audio status` 只读当前 AVP Simulator 的输入/输出路由和可用宿主设备；查询失败直接报错，
  不用缓存或 plist 冒充当前结果。
- `audio capture` 只采集启动时属于当前 AVP Simulator 的音频进程集合；
  集合内进程稍后开始输出时会原生刷新 tap，新启动的进程仍不会动态加入，也不会混入 Mac 其它 App。
- `record` 直接读取唯一 AVP Simulator 的原生 framebuffer，并复用同一套音频采集；
  不启动 `simctl recordVideo`，不另建音频后端或回退桌面录屏。
- 默认最大 1920×1080、不放大源画面、目标 30 fps、HEVC、目标视频码率 4 Mbit/s。
  VideoToolbox 在编码前缩放，保持画面比例和已验证的色彩信息；每帧只做一次硬件编码。
  `--native` 使用原始尺寸及显示刷新率作为采样目标，仍是有损编码，不保证所有显示帧均被捕获。
  仅发布实际双轨可解码且覆盖共同时间窗的 MOV。
- 本模块不修改用户 Input / Output route，因此失败或中断时没有“恢复路由”步骤。
- Roamer 整体要求 macOS 26.6+、Xcode 27+ 和 visionOS 27+ Simulator；
  CoreAudio Process Tap 的更早 availability 不再作为产品兼容基线。

## 捕获状态与失败恢复

CoreAudio Process Tap 负责本轮 Simulator 来源的 PCM，HostRoute 只提供路由状态。
音频采集、实时视频编码和容器写入各自拥有资源；停止、中断和失败后必须释放本轮 tap、aggregate、编码器和 writer，
不向宿主录音后端回退。
采集只允许原有进程身份参与 tap 刷新；原对象退出后不加入新进程。
注销监听器时，只有 HAL 返回对象无效且当前 process list 确认对象不存在，才视为已释放；
其它错误保留为真实失败。先终止刷新，再清理 IOProc 与 writer。
写入错误或持续无音频帧进展使采集失败，不无限等待。

直接录制的唯一视频来源是 CoreSimulator 主显示屏 IOSurface：验证私有 protocol/selector ABI、
唯一主屏、boot、surface 身份、尺寸、BGRA SDR 色彩与刷新率。运行中在独立队列检查来源身份，
来源改变即失败，不重新绑定到未知画面。当前不支持未知像素格式或 HDR 源，也不改变 Simulator 显示配置。

用音频进展触发宿主时钟采样，只在目标帧率槽读取共享 surface。
VideoToolbox 将其转换到目标尺寸的独立 NV12 像素池；复制期间 seed 改变时重试，
不把可变源 surface 交给编码器。相同 seed 可以复用已取得的不可变快照。
捕获时间是宿主实际读取时间，不是 Simulator 每一帧的精确呈现时间。
丢帧与最长帧间隔记录实际值，不捏造画面或固定时序。

VideoToolbox 硬件编码器输出压缩样本，AVAssetWriter 直接将它们与 PCM16 写入同一 MOV。
两秒上限的待写入 PCM/压缩样本及有界像素池避免随录制时间增长；写入、音画进展或结束失败即终止，
不回退软件编码。平均码率为软目标，另设置一秒窗口 150% 目标视频码率限制。
录制后的工作仅包括关闭容器、验证与发布，不进行视频转码。
SIGINT/SIGTERM 与 Task 取消不发布 completed；保留可用的 WAV、partial 文件及失败清单。

## 输出与状态

`audio capture` 的输出目录必须是新目录：

- `audio.wav`：本次 PCM；
- `audio.json`：音频来源、格式、路由和时间信息的唯一真源。

`audio.json state=recording` 只在第一批真实音频到达后发布；采集时长按实际帧数计算。
SIGINT / SIGTERM 会停止本轮采集、保留已有证据并清理本轮资源。

`record` 实时写入本轮新目录中的 `recording.partial.mov`，不生成另一份原始视频。
完成后验证实际双轨、尺寸、codec 和时间窗，将同一文件更名为 `recording.mov`。
保留小体积 PCM WAV 作为本轮失败诊断及音频采集证据；成功默认删除 WAV，
`--keep-raw` 则保留它。成功默认只有 `recording.mov`、`recording.json` 和 `audio.json`。
缩放发生在采集之后、编码之前，并不降低 Simulator 本身的渲染分辨率。

- `recording.json` schemaVersion 3：实际存在的媒体路径、源 framebuffer、目标 fps/码率、
  成片格式与文件大小、音频首样本 host time、视频首样本偏移和实际帧数、丢帧及写入统计。
  不再描述中间视频、录制子进程或事后视频裁切。
- `audio.json` schemaVersion 2 仍是音频来源、格式、路由和时间信息的唯一真源；删除 WAV 时省略 `audioFile`。
- `state=recording` 在视频快照与真实音频 ready 后发布。
- `state=finalizing` 表示已验证并发布成片，正在清理中间 WAV；此状态不算整次操作完成。
  清理失败报告 failed，保留实际存在的证据。全部发布及清理成功后才进入 completed。

音频样本以第一批实际 PCM 的 host time 为原点，视频快照按同一宿主时钟标时。
固定时长以请求窗口结束；正常提前结束以实际接收音频帧数决定共同窗口。
首个视频快照只允许一个目标帧周期的偏差，实际音画时间窗必须在媒体采样精度内。
等待 `recording.json` 的 `state=recording` 后，向本次 Roamer 进程（`recordingProcessPID`）
发送 SIGUSR1 正常提前结束；SIGINT/SIGTERM 仍表示取消，准备阶段提前完成请求明确失败。
`completionReason` 区分达到时长和主动完成。

## 私有边界

路由状态只来自当前 CoreSimulator HostRoute；私有协议或 selector 不符合当前 runtime 时 fail fast，
不通过 KVC、Device Hub 文案、Apple plist 或旧结果猜路由。

CoreAudio Process Tap 独立负责 PCM；HostRoute 只提供路由状态。
瞬时 AudioObjectID、tap、aggregate、IOSurface 和 writer 状态都不写入 `SimulatorStateStore`。

## 验证

真实验收重点验证：

- Simulator tone 能被采到，宿主干扰被隔离；
- 正常结束、SIGUSR1 提前结束、SIGINT／SIGTERM 取消及音源退出后无本轮资源残留；
- A/V 可解码并同步；本地原生媒体集成回归检查 IOSurface 快照所有权、H.264、HEVC、PCM16、
  动态画面、实际结束时间窗、尺寸、采样统计、WAV 清理、错误参数、时钟错误与取消；
- audio route、macOS 前台 App 和鼠标前后不变。

完整规则见 [测试与验收](../testing.md)。
