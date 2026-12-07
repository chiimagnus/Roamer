# P1 · 收敛录制生命周期与媒体输出

直接读取 CoreSimulator 主屏 IOSurface 与 CoreAudio Process Tap 作为唯一源。删除 simctl recordVideo 和事后转码/合成链。原来 #9 的原片保留默认值和固定时长由本 feature 替代；延迟发声刷新能力必须保留。

<a id="p1-t1"></a>
## P1-T1 · 音频对象退出、写入失败及无进展终止

CoreAudioProcessTap 拥有 source listener、IOProc 和 WAV。区分已消失对象与真实 unregister 失败；清理前停止刷新并串行排空。回调写失败、时间戳无效及长时间无进展不得让录制无限等待。保留 source snapshot，不吞其它 OSStatus。原生 CoreAudio 查询和回归覆盖共享 audio/record 入口。

<a id="p1-t2"></a>
## P1-T2 · 实际完成与失败分离

由当前 record 进程接收明确的正常完成信号，独立于取消。音频实际帧数与视频共同时间窗决定成片时长；原有时限仍生效。检查视频来源身份、写入进展、任务取消、首帧及可表示的极短 PCM 时间窗与发布状态。不持久化会话或建立 daemon。

<a id="p1-t3"></a>
## P1-T3 · 轻量成片与原始证据生命周期

CLI 参数在设备操作前验证；默认轻量成片、可配置尺寸/帧率/codec/目标码率，显式原始尺寸/刷新率与保留 WAV。使用经运行时 ABI 验证的 SimScreen 原生帧通知独立采集，和有界帧队列解耦缩放与 VideoToolbox 一次硬件编码，AVAssetWriter 实时写入同一时间窗，保持音频和色彩；记录实际帧数、掉帧、最大帧间隔、文件存在性，只在成片验收后清理 WAV，保留失败证据；预先分配同卷终止清单空间，实际写满时仍发布失败状态。同步 CLI/help、双语入口、schema 与测试，避免影响正在使用已安装版本的消费者。

<a id="p1-t4"></a>
## P1-T4 · 最大可行覆盖与真实验收

全量 swift test、Release build、Fixture build、CLI 非法参数、真实原生媒体读写、大小/质量/时序/取消/失败与资源测量。实际 Simulator 上用独立音频进程、确定性 Fixture 与未经修改的 App 检查延迟发声、音源消失、干扰隔离、正常与提前停止、路由和宿主状态、各种输出配置，并以同场景系统原生 simctl 录制作为画质和帧率基线。当前正在使用的 Simulator 不抢占；若没有可安全操作的环境，列具体缺口与补验，不关闭未验收 Issue。
