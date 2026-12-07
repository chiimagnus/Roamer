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
  `--native` 使用原始像素尺寸与显示刷新率，仍为实时有损编码；
  例如 3840×2160、60 Hz 源的默认目标为 32 Mbit/s。自定义 fps 不得超过实际显示刷新率，
  不以插帧或重复写入凑足帧数。仅发布双轨可解码且结束于同一整数 PCM 采样时刻的 MOV。
- 本模块不修改用户 Input / Output route，因此失败或中断时没有“恢复路由”步骤。
- Roamer 整体要求 macOS 26.6+、Xcode 27+ 和 visionOS 27+ Simulator；
  CoreAudio Process Tap 的更早 availability 不再作为产品兼容基线。

## 捕获状态与失败恢复

CoreAudio Process Tap 负责本轮 Simulator 来源的 PCM，HostRoute 只提供路由状态。
音频采集、实时视频编码和容器写入各自拥有资源；停止、中断和失败后必须释放本轮 tap、aggregate、编码器和 writer，
不向宿主录音后端回退。
采集只允许原有进程身份参与 tap 刷新；原对象退出后不加入新进程。
枚举、安装或注销监听器时，对象已退出仅以 HAL BadObject 与当前 process list 证实为准；
其它错误保留为真实失败。先终止刷新，再清理 IOProc 与 writer。
写入错误或持续无音频帧进展使采集失败，不无限等待。

直接录制的唯一视频来源是 CoreSimulator 主显示屏 IOSurface：验证私有 protocol/selector ABI、
唯一主屏、boot、surface 身份、尺寸、BGRA SDR 色彩与刷新率。运行中在独立队列检查来源身份，
来源改变即失败，不重新绑定到未知画面。当前不支持未知像素格式或 HDR 源，也不改变 Simulator 显示配置。

通过运行时 ABI 已验证的 SimScreen 原生帧通知读取共享 surface。
帧通知与音频回调、编码和容器写入各自独立；降低帧率时按宿主时钟采样。
VideoToolbox 将像素转换到目标尺寸的独立 NV12 像素池；复制期间 seed 改变则舍弃该次快照，
不把可变源 surface 交给编码器。相同 seed 可以复用已取得的不可变快照。
原生通知没有呈现时间参数，使用实际快照宿主时刻；记录实际通知数、掉帧及最长帧间隔。

VideoToolbox 异步硬件编码每帧一次，按提交顺序交付压缩样本，
AVAssetWriter 将其与 PCM16 实时写入同一 MOV；仅在正常结束时排空编码器。
两秒上限的待写入 PCM/压缩样本及有界像素池避免随录制时间增长；写入、音画进展或结束失败即终止，
不回退软件编码。平均码率为软目标，另设置一秒窗口 150% 目标视频码率限制。
录制后的工作仅包括关闭容器、验证与发布，不进行视频转码。
SIGINT/SIGTERM 与 Task 取消不发布 completed；保留可用的 WAV、partial 文件及失败清单。
媒体写入前在同一输出卷实际分配少量终止清单空间；关闭媒体后释放，使磁盘写满时仍可原子发布失败清单。
预留文件不会留在正常完成或已处理的失败目录中；卷被移除、权限撤销或 SIGKILL 不属于可保证的收尾条件。

## 输出与状态

`audio capture` 的输出目录必须是新目录：

- `audio.wav`：本次 PCM；
- `audio.json`：音频来源、格式、路由和时间信息的唯一真源。

`audio.json state=recording` 只在第一批真实音频到达后发布；采集时长按实际帧数计算。
固定时长向上量化到一个 PCM 样本，最后一批 HAL 缓冲按实际目标截取，WAV 与 MOV 接收同一份样本。
普通 WAV 的 RIFF 尺寸无法容纳请求的 PCM 时使用 RF64 WAV。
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
固定时长以实际 PCM 样本数结束；正常提前结束以已接收音频帧数决定共同窗口。
首个视频快照来自音频开始前已显示的画面（或允许时间窗内的真实首帧）。
超出时间容差的前置快照只有在来源身份与 IOSurface seed 确认未变化时才能使用；否则明确失败。
短于视频帧周期的请求也不等待下一帧。编码时间窗不越过已接收 PCM，最终双轨结束时间精确到整数样本。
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
