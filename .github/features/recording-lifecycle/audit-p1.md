# P1｜阶段审查

审查对象：[P1 实施计划](plan-p1.md)。
实时任务状态以 `todo.toml` 为准。

## 结论

- **结果**：Go（当前已安装的受支持 Simulator 环境；本地实现与最大可行验收完成）
- **依据**：ee22d22 实现、[真实测试与证据](research/native-notifications-2026-12-07/README.md)；四项发现已解决。环境限制不冒充已通过，详见下文。

## 任务与改动

- **P1-T1 音频对象退出与采集终止**：CoreAudioProcessTap、SimulatorAudioProcessDiscovery：实际 HAL 源身份/退出、延迟输出、末批裁剪与 RF64。
- **P1-T2 录制实际完成与失败分离**：SimulatorLiveMovie、SimulatorRecording：预滚动、真实 PCM 整数终点、正常完成与中断分离。
- **P1-T3 轻量成片与原始证据生命周期**：SimulatorFramebufferRuntime、Snapshot、VideoEncoder、AudioCapture：原生回调、一次硬编、清单空间与单 MOV。
- **P1-T4 最大可行覆盖与真实验收**：135 XCTest、Release、Fixture、真实原生与轻量媒体、边界及故障矩阵；见下文。

## 发现项

## 发现 F-04

- 任务：`P1-T3`
- 严重级别：`High`
- 状态：`Resolved`
- 位置：`SimulatorAudioCapture / SimulatorRecording terminal receipts`
- 摘要：`磁盘写满导致媒体写入失败，原子清单仍停留 recording`
- 风险：`调用方无法依据清单确定终止失败`
- 预期修复：`在媒体写入前实际分配同卷空间，所有媒体终止后释放并原子发布失败`
- 验证：`隔离 24 MiB HFS+ 卷留 2 MiB，前后实录对照`
- 解决证据：`ee22d22；隔离卷 ENOSPC 前后实际对照，修复后双清单 failed，WAV/partial 保留；独立 audio capture 故障通过。`


## 发现 F-03

- 任务：`P1-T1`
- 严重级别：`Medium`
- 状态：`Resolved`
- 位置：`Sources/RoamerCore/Simulator/SimulatorAudioProcessDiscovery.swift:167`
- 摘要：`全局 HAL 进程列表读取后逐个读取 PID；对象退出时 BadObject 使无关进程退出也能中断本轮初始化；读取列表未按实际返回字节数截断`
- 风险：`录制准备与音频生命周期依赖不稳定的全局对象快照`
- 预期修复：`按实际列表长度及已证实退出对象处理，保持初始 PID/ID 隔离和真实错误可见`
- 验证：`HAL 真实进程退出和对象列表变化；相关测试`
- 解决证据：`ee22d22；HAL 枚举实际长度、存活校验和源集合单调收缩；90/210/18 s 真实初始源延迟发声及退出、宿主和新 guest 隔离通过。`


## 发现 F-02

- 任务：`P1-T2`
- 严重级别：`High`
- 状态：`Resolved`
- 位置：`Sources/RoamerCore/Simulator/SimulatorLiveMovie.swift:286`
- 摘要：`1ms 与 20ms 实际录制偶发首帧超时；音频结束时未保证首个真实快照可用`
- 风险：`合法短录制及立即主动完成无法可靠交付`
- 预期修复：`原生帧通知预滚动与明确音频时间窗，以实际可表示的 PCM 样本时长结束`
- 验证：`真实极短时长矩阵及立即 SIGUSR1；受控 IOSurface 短片回归`
- 解决证据：`ee22d22；预滚动和整数 PCM 窗；16 组真实短时矩阵、单样本、1.001 s 48048 帧、立即及重复 SIGUSR1 通过。`


## 发现 F-01

- 任务：`P1-T3`
- 严重级别：`High`
- 状态：`Resolved`
- 位置：`Sources/RoamerCore/Simulator/SimulatorLiveMovie.swift:233`
- 摘要：`视频由 HAL 回调驱动且同队列同步缩放和编码；真实 4K60 仅 205/240 帧，simctl 同场景 602/10.023s`
- 风险：`原生尺寸模式的流畅度低于系统录制`
- 预期修复：`验证 SimScreen block ABI；以原生帧事件采集、独立有界队列写入/编码`
- 验证：`真机 Simulator 原生 4K60 对照及轻量模式真实帧率、资源、内容`
- 解决证据：`ee22d22；原生帧通知 ABI 实测、210 s 59.58 FPS、最终 90 s 59.43 FPS、同场景系统 HEVC 60.03 FPS、H.264 55.29 vs 56.4 FPS、SSIM 0.993836；见本阶段研究记录。`


## 验证与未覆盖

完整测量、对照与复现命令见 [原生帧通知验收](research/native-notifications-2026-12-07/README.md) 与 [测量数据](research/native-notifications-2026-12-07/measurements.json)。
四次独立代理任务中三项超时，最后一次只读复审完成；五项代码风险均实际修订，覆盖静止帧、末批容差、音源退出与停止后回调。不能声称真实硬件永久挂起、多重 HAL 清理失败已注入。

- 当前 Mac、Xcode 27.2 beta、visionOS 27.2：原生 4K、720p/1080p/1440p、HEVC/H.264、1 FPS、1 PCM 样本至 210 s、取消/立即完成、音源隔离、磁盘写满及文件契约均有实际证据。完整 XCTest 135 项无失败、无跳过，Release 与 Fixture 构建成功。
- 同场景系统原生录制对照：静态画面 SSIM 0.993836、HEVC 59.43/59.58 FPS；H.264 56.4 FPS 与系统 55.29 FPS 相近，不宣称恒定 60 FPS、动态逐帧等价或零损耗。
- 当前 Simulator 正被 HappyPianist 研究占用，不重启、不更改路由、不发送 GUI 动作或重新播放完整曲目。实际独立有声源及未修改 App 场景替代了可安全执行部分；完整动态曲目、跨 App、设备重启/路由变化应在独立会话复验。
- 仅安装当前 SDK/runtime；其它支持版本私有 ABI 必须单独验证。HDR 与未知格式显式拒绝，实体 AVP 不在支持集。完全不可访问输出卷、权限撤销、SIGKILL 无法保证终止清单。
- 双语 README、CLI help、音频功能页、测试规范与 Fixture 入口已同步。未安装替换、未推送或关闭远端 Issue。

## 2026-12-09 原生模式复验（未通过画质性能门槛）

- 独立 visionOS 27.2 设备、Xcode 27.2；使用现有 `verify-recording.py` 执行 90 s 原生 3840×2160 HEVC 录制。完整音频隔离、源退出/替换、时长和 PCM 验证通过，音画均为 90 s，PCM 4,320,000 帧，音频路由不变。
- 目标 5,400 帧，实际 4,672 帧（51.91 FPS），掉帧 728，最大间隔 0.339 s。原生通知 5,231 次、并发 surface 写入冲突 522 次、采集队列掉帧 0、最大快照耗时 0.114 s。不能据此宣称原生 60 FPS 已稳定达标。
- 宿主存在其它工作负载，本轮没有同负载的系统录制对照；不能把差异直接归因于某次代码改动。后续应在同一隔离设备/场景下对照系统录制、原生通知率、像素转换延迟与并发写入，而非补重复帧。
- 原始验收录像为本地忽略文件 `.build/acceptance/native-control-1796748522/record-long/capture/recording.mov`（47,741,690 bytes）；同目录保留 WAV 和清单，上一级保留 `verification.json`。未修改生产录制路径。

## 2026-12-09 相机方案回退复验

- 回退前 Release 全量测试及独立复跑均出现编码尾部排空超时；回退后首次 Debug 全量 177/181 通过。最终回退提交 `c8d1d43` 的 Debug 全量 180/182 通过，失败项为 `testHEVCLiveMovieContainsMovingPixelsAndPCM` 和 `testUnchangedFramebufferWithoutNotificationsCanRecordSilenceOrAudio`；Release 构建通过。
- 对回退前 `a343213` 的独立构建复跑上述四项初次失败用例，4/4 通过。录制实现、录制用例未随相机方案回退改变。失败具有间歇性，根因尚未确认；不延长超时、不视为通过。后续在同一负载下核对编码器与写入端的排空状态。


## 2026-12-09 录制结束根因修复与复验

- 修复前追加排空状态诊断：H.264/HEVC 动态录像在 5 个未返回编码任务时仍有 7/8 个待提交帧，音频及压缩视频队列均为空，原生 drain 尚未启动；静止 HEVC 则在 drain 启动后仍等待一个未返回帧。失败清理的进程栈停在 `VTCompressionSessionInvalidate` 的同步 XPC，编码服务栈停在条件变量等待。临时诊断日志与栈采样已提炼为本记录。
- 排除 Roamer、Simulator 和 MOV writer 后，直接 VideoToolbox 硬件编码仍偶发阻塞。2 codecs × 3 尺寸 × 3 参数组合的独立探针 7/18 通过，11/18 超过 8 s；两种公开回调接口 6/12 通过，6/12 超过 10 s。原生调用阻塞不等于已证明芯片损坏或永久挂起；移除 delay 参数、最小属性集与更换回调接口均未消除现象。临时探针的结果已提炼为本记录。
- 录制结束时提交有限剩余帧后再 drain；音频与视频分别在各自队列排空后结束输入。编码提交、排空、释放在独立串行队列有序执行，编码失败直接传播，释放超时不阻塞 writer 或冒充成功。未增加缓存、延长原有 drain 时限、重复帧、改用软件编码或修改相机方案。原生初始化调用与永久系统故障仍非完全可控。
- Debug 全量 183/183 通过（包括原失败用例和新增可控编码队列阻塞测试），Release 构建通过；Release 全量 182/183 用例通过，`testHEVCLiveMovieContainsMovingPixelsAndPCM` 仍出现原生释放超时（同一用例两条失败断言），进程正常退出。上述为该提交的实际退出结果。不判定全量 Release 已绿。
- 独立 visionOS 27.2 设备、Release CLI、`verify-recording.py` 实录 18 s：720p24 430/432 帧（23.89 FPS），原生 4K60 997/1080 帧（55.39 FPS）。两次均正常完成、音画 18 s、PCM 3,456,000 bytes 解码逐字节一致、初始/迟发音源隔离及路由不变；采集队列掉帧、像素池耗尽与 writer 回压均为零。原生模式仍未稳定达到 60 FPS，非同负载画质对照。证据目录 `.build/acceptance/drain-fix-1796751812/`，两份原始 MOV 分别为 `compact/capture/recording.mov`（3,944,544 bytes）与 `native/capture/recording.mov`（11,560,175 bytes），各模式的 `verification.json` 保留完整测量。本轮不提交大体积录像、不替换安装版本、不干预其它 Simulator 或编码服务。


## 2026-12-09 原生编码像素池与完整会话所有权复验

- 追溯 `96e91e8`、`ee22d22`、`283c31d`、`47cc2c4` 与当前 CLI → recording → audio tap → movie → encoder/packet writer：此前在独立像素池中分配 NV12 输入，编码会话仍在 writer 队列创建和预热。Apple 的 [VTCompressionSessionCreate](https://developer.apple.com/documentation/videotoolbox/vtcompressionsessioncreate%28allocator%3Awidth%3Aheight%3Acodectype%3Aencoderspecification%3Aimagebufferattributes%3Acompresseddataallocator%3Aoutputcallback%3Arefcon%3Acompressionsessionout%3A%29) 和 [VTCompressionSessionGetPixelBufferPool](https://developer.apple.com/documentation/videotoolbox/vtcompressionsessiongetpixelbufferpool(_:)) 契约推荐会话原生源池，外部分配可能引入复制；未宣称零复制已由跟踪证明。
- 隔离 VideoToolbox 探针，2 codecs × 2 源池 × 预热/不预热 × 全部/指定时间戳排空，640×360 单帧、每组 3 会话：外部池 4/8、原生池 7/8 组通过，失败均超过 15 s 且集中于测试早段，无法排除宿主负载变化。进一步按固定种子交错运行 2 codecs × 4 尺寸 × 1/24 帧 × 2 池，每组两会话，32/32 组（64/64 会话）通过；单帧提交返回前已有编码回调：原生 16/16，外部 4/16；24 帧的平均已返回回调数分别 18 和 15.1875。不能由此断言原生池消除全部 Apple 服务阻塞或提升端到端吞吐。
- 删除生产自建像素池，统一会话创建、配置、预热、提交、排空、释放到同一 nativeQueue；准备等待有明确期限，失败后仍由该 owner 释放部分初始化资源。捕获停止即释放预滚动及缓存，有限尾部一次提交、一次排空；移除重复排空状态。保留 8 个源像素缓冲的上限、硬件编码、色彩、PCM 整数时间窗、输出和失败契约；不增加软件后端、重试或共享系统服务重启。
- Debug 与 Release 全量各 185/185，Release 构建通过；新增准备队列阻塞、原生池 8 帧容量/恢复及原画面不可变性回归通过，原两项超时测试通过。最后仅补充阻塞测试自身的提前失败清理，单项复验通过。原生阻塞可能仍发生，不能保证外部系统始终正常。
- 独立 visionOS 27.2 设备、Release CLI、`verify-recording.py` 两次真实 18 s 有声隔离测试：720p24 425/432 帧（23.61 FPS），4K60 966/1080 帧（53.67 FPS）；双轨均为 18 s、PCM 3,456,000 bytes 逐字节一致、音源隔离和路由不变。两个模式均无源池耗尽与采集队列丢帧，writer 回压计数分别 596/0，RSS 采样峰值分别 45,584/46,576 KiB，原生 surface 写入冲突 102 次。帧率低于上次非同负载测试，不宣称性能提升或稳定 60 FPS。
- 12/12 真实边界验收：HEVC/H.264 各单 PCM 样本、1 ms、20 ms、1.001 s，4K H.264 5 s/273 帧，1 FPS 3 s/3 帧；正常提前结束 512 PCM 样本且单视频帧；SIGINT 正确退出 1、双 failed、无最终 MOV；各成功件默认清除 WAV、无 partial，均清除清单预留文件。保留原始录制和测量：`.build/acceptance/drain-native-pool-1796752754/`，`compact/capture/recording.mov`（3,941,090 bytes）、`native/capture/recording.mov`（11,376,035 bytes）、各自 `verification.json`、`lifecycle/results.json` 及独立 `encoder-probe/` 源码/结果。清理两轮诊断临时程序、重复测试产物与任务专用设备，不删除上次原始录像。
- 其它 macOS/SDK/runtime、强制硬件永久挂起、90 s 以上录制及完整动态曲目尚未在此版本重复验收；原生 60 FPS 性能门槛仍未通过，外部系统故障不能标记为永久解决。不影响当前用户设备、不替换已安装 CLI、不推送。
