# 直接 framebuffer 录制验收

96e91e8；macOS 27.3 / Xcode 27.2 / visionOS 27.2，M1 Pro。实际未修改的 HappyPianist Simulator 场景，未停止 App 或改变音频路由。

CoreSimulator 1174.20：SimDisplayIOSurfaceRenderable.framebufferSurface（@16@0:8），SimScreen.screenProperties（@16@0:8），SimDisplayDescriptorState.displayClass（S16@0:8），SimScreenProperties.screenID（I16@0:8），SimScreenMode.refreshRate（I16@0:8）。真实源 3840×2160 BGRA、P3_D65 / IEC_sRGB、60 Hz。私有接口仅在已验证环境成立。直接采样而非屏幕呈现回调；不改 Simulator 渲染分辨率。

| 实测 | 成片 | 帧数 | 进程峰值 footprint |
| --- | --- | --- | --- |
| 20 s 默认 Release | 1920×1080 HEVC / 4,667,424 bytes | 596/600 | 29,524,712 bytes |
| 4 s 原始尺寸 Release | 3840×2160 HEVC / 1,922,589 bytes | 205/240 | 43,434,728 bytes |
| 5 s 轻量 Debug | 960×540 HEVC | 75/75 | 19,579,600 bytes |
| SIGUSR1 提前结束 Release | 1280×720 H.264 / 1.536 s | 37 | 未测 |
| SIGINT 取消 Release | failed，WAV 保留，未发布成片 | — | 未测 |

初次将未压缩像素交给 AVAssetWriter 时发生周期性背压、像素池耗尽；分离成 VideoToolbox 硬件编码与压缩样本写入后消失（最终 20 秒 writerBackpressureWaits=0，pixelPoolExhaustions=0）。真实长帧间隔仍记录，不补帧。20 秒双轨 PTS/DTS 严格递增，完整独立解码通过；画面色彩标签 P3 / sRGB。实际 App 音频静默，原始 WAV 与 MOV PCM 一致；受控 IOSurface/997 Hz 音频测试验证动态画面与有声 PCM。全量 128 XCTest、Release 构建、diff check 通过。

限制：非稳定 4K60，20 秒而非整曲；有声实际 App 音画事件、源退出/延迟发声/切换路由、跨 App 与其他 SDK 尚待验收。不更换正在使用的已安装 CLI，不关闭 Issue。仅保留最新默认成片和必要清单，退役一次性 probe 与重复媒体。
