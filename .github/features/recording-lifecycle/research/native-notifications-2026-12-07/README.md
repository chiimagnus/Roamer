# 原生帧通知与录制生命周期验收

实现：ee22d22。macOS 27.3 / Xcode 27.2 beta / visionOS 27.2 / M1 Pro，唯一已启动 AVP Simulator。未切换、停止或修改当前 HappyPianist。完整数字见 [measurements.json](measurements.json)；上一轮 [直接采样结果](../direct-framebuffer-2026-12-07/README.md) 为历史基线。

## 实测

| 条件 | 结果 |
| --- | --- |
| 系统 HEVC 原始分辨率 | 3840×2160，10.023333 s，602 帧，60.03 FPS，无音轨 |
| 原生通知 + 异步 HEVC（最终审查前） | 210 s，12,511/12,600 帧，59.58 FPS；PCM 10,080,000 样本帧、40,320,000 bytes，MOV/WAV 逐字节一致；采样 RSS 峰值 46,704 KiB |
| 最终保留实现，HEVC | 90 s，5,349/5,400 帧，59.43 FPS；有声隔离、PCM、双轨时长及严格单调包时间戳通过；采样 RSS 峰值 49,328 KiB；MOV 59,522,140 bytes |
| H.264 原生 4K | 系统 646/11.668333 s=55.29 FPS；Roamer 282/5 s=56.4 FPS；非同一时间窗，不声称性能领先 |
| 720p24 | 18 s，433 帧（末端采样槽后来修正），音频完整、来源隔离和文件契约通过 |
| 短录制与终止 | 16 组实际短时请求、22 组参数/生命周期验收；最终 1 FPS 3 s 恰好 3 帧、1.001 s 恰好 48,048 PCM 样本、单样本、立即/重复 SIGUSR1；取消与 ready 前结束报告失败 |
| 容量异常 | 同一 24 MiB HFS+ 独立测试卷留 2 MiB；修复前 rc=1 但清单仍 recording；修复后 rc=1、双清单 failed、明确 Disk Full、已有 WAV/partial MOV 保留、预留文件清除；独立 audio capture 留 1 MiB 的 WAV 写入失败也能发布 failed |

系统原生与 Roamer 的静态场景分别取 2 s 帧，原始尺寸与色彩标签一致，SSIM 0.993836；实际观察 UI 小字、钢琴与室内轮廓清晰，720p 版细节较少。不同时间录制的静态帧，不是同步采样的动态画质或无损证明。系统与 Roamer 均不保证每帧捕获。默认原生选 HEVC；4K H.264 可用但当前机器不能稳定 60 FPS。扩大像素池的实测 12 s H.264 仍 676 帧，44 帧由 pool exhaustion 转移到 captureQueueDrops，峰值 footprint 196,166,496 B；撤回，不通过增加缓存伪装吞吐改进。

210 s 的独立解码输出完整 12,511 帧、210 s，输入媒体包 PTS/DTS 均严格单调；ffmpeg null muxer 有输出时间基舍入造成的重复 DTS 提示，不能声称零警告。90 s 最终录制双轨均为实际 90 s、逐包时间戳严格单调、独立解码 PCM 与 WAV 逐字节一致。真实源退出和延迟发声使用初始 997/1301 Hz guest，后加入 1901 Hz guest 与宿主 1601 Hz 被隔离（目标振幅约 0.08，干扰低于 1.1e-6）；路由前后一致。脚本结束自己的 tone 和录制进程，未观测残留；私有 HAL 对象不可由外部枚举完整证明。

## 可重复验证

- `rtk swift test --jobs 2`：135 项 XCTest、0 失败、0 跳过，退出 0；包含原生媒体、静态帧、整数样本、末批容差及 RF64 写读回归。
- `rtk swift build -c release --jobs 2`、`bash Tests/SimulatorFixture/build.sh`、CLI help/version：退出 0。
- `python3 Tests/SimulatorFixture/Tools/verify-recording.py .build/release/roamer <new-dir> --device <booted-avp-udid> --duration 90 --native`：退出 0；210 s 和 18 s 同类真实验收退出 0。
- 磁盘故障：独立 24 MiB HFS+ dmg，写入填充文件至仅余 2 MiB，再用 Release CLI `record 20 <new-dir>`；检查非零退出、双 failed、实际文件引用、无预留文件；退出后仅卸载本轮测试卷。独立 audio capture 用 1 MiB 可用空间复验。
- 系统对照：同一当前场景 `xcrun simctl io <udid> recordVideo --codec=hevc|h264 <file.mov>`，SIGINT 正常结束；ffprobe 实际尺寸、色彩、帧数和时长。此命令只作基线，不是生产后端。
- 三项独立审查/测试代理未在时限内全部完成；其中测试 fixture 产物由主执行者补全。第四次只读复审完成，发现排空阻塞、静止画面、末批容差、源退出竞态、停止后回调五项；已修改并通过以上相关验收。原生硬件永久阻塞和 HAL 多重清理失败未能在真实系统注入。

## 验收范围

当前实际安装的单一 runtime、当前未修改的 App 场景、独立真实有声源和宿主原生媒体回归均已覆盖。没有重启正在研究的 Simulator、改变音频设备、执行另一套 SDK 或完整动态钢琴曲目/GUI 动作；未知像素格式/HDR 明确拒绝，实体 AVP 不属于支持集。新 SDK 的私有 ABI 需重做验证；极端卷移除、权限撤销、SIGKILL 不保证写出终止清单。没有安装替换现有 CLI、推送或关闭远端 Issue。最新实际 90 s 录制的本地保留路径为 `.build/acceptance/record-native-2026-12-07/capture/recording.mov`；不将大媒体或重复实验副本提交 Git。
