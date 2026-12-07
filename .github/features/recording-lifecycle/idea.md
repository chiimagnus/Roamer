# 低成本、可靠的 Simulator 录制

关联 [#13](https://github.com/chiimagnus/Roamer/issues/13)、[#14](https://github.com/chiimagnus/Roamer/issues/14)、[#15](https://github.com/chiimagnus/Roamer/issues/15)、[#16](https://github.com/chiimagnus/Roamer/issues/16)。

日常验收需要轻量、按实际操作起止的音画录像；精细审查可以使用原生分辨率与显示刷新率，并按需保留原始 PCM。正常提前完成与取消、失败分开，成功只长期保留成片与准确清单。失败仍保存可用诊断数据。
不改变唯一 AVP Simulator、宿主交互、route 或 capture-start 来源隔离边界，不引入第二套采集后端。通过 CoreSimulator 原生帧通知读取 IOSurface，缩放后单次硬件编码，实时与 PCM 写入同一 MOV，取代 simctl 原始录像和事后转码。

原始尺寸模式以同一 Simulator 的原生系统录制质量、流畅度和色彩为对照，不用重复帧冒充性能。
验收应证明真实画面、音频、同步与时长，实际文件占用、正常/提前停止/异常/取消时的清理及各 CLI 消费者契约。静态与宿主测试不替代真实 Simulator 验收。
