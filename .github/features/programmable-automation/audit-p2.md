# P2｜阶段审查

审查对象：[P2 实施计划](plan-p2.md)。
实时任务状态以 `todo.toml` 为准。

## 结论

- **结果**：Go（Issue #26 明确的 visionOS 27.2 本地实现、真实消费验收与发布准备；不代表已发布或全部外延平台通过）。
- **依据**：Issue #26 的 P0/P1 真实外部消费工作流、固定本地提交的依赖解析和运行、同曲共同时间区间的原始媒体校验、原生拖动／AX／Scene、共享 CLI 核心、资源恢复与本地 Release 检查均有独立证据。最终两组真实 Fixture 均通过；正式远端发布不属于本次本地发布准备。

## 任务与改动

- **P2-T1 迁移 HappyPianist 取景**：Roamer `63dfb05`、HappyPianist `aa83cd39`；真实四视角、六张原图及原生交还后业务断言，清理重复外部探针。
- **P2-T2 录制与空间输入**：Roamer `63d65d9`、`f644e21`，HappyPianist `fcaf66f0`、`ac857880`；类型化录制、输入、AX、Scene 共用核心与设备锁；12秒原始录像覆盖共同16–24秒；固定版本真实拖动、原生观察、场景和恢复后交互通过。
- **P2-T3 发布准备与最终审计**：真实固定提交 SwiftPM 解析／导入／编译／运行，完整 SwiftPM 与真实 Fixture 回归，本地 arm64 Release、包内原许可、最小系统版本、文档与边界审查。

## 发现项

## 发现 F-03

- 任务：`P2-T2`
- 严重级别：`Medium`
- 状态：`Resolved`
- 位置：`HappyPianistAVPUITests/RecitalUITests.swift`
- 摘要：`旧截图固定坐标和亮度假设在真实玻璃材质背景失效`
- 风险：`拖动误触控或无效，无法证明实际业务结果`
- 预期修复：`从原始截图相对亮度和轨道几何校准；同时核对XCTest及AX位置`
- 验证：`真实固定版本空间XCUITest`
- 解决证据：`HappyPianist ac857880；roamer.wLhN35Vj 测试0→29.56404秒，暂停与后续播放/暂停/退出通过`


## 发现 F-02

- 任务：`P2-T2`
- 严重级别：`High`
- 状态：`Resolved`
- 位置：`HappyPianist/scripts/verify-roamer-recordings.py`
- 摘要：`旧8秒录制起点不同；降采样逐值比较导致误判`
- 风险：`不能证明四视角覆盖明确相同音乐区间，合法媒体被误判`
- 预期修复：`12秒采集后用实际源PCM对齐共同16–24秒；原生PCM逐字节比较，解码保持原始时间基准`
- 验证：`四段原始媒体完整解码、原始时间戳、源哈希及波形校验`
- 解决证据：`HappyPianist ac857880；.build/TestResults/roamer.VFrwaht1/alignment.json 与 verification-final.exit=0；四段原生PCM完全一致，相关度0.9395–0.9950`


## 发现 F-01

- 任务：`P2-T2`
- 严重级别：`High`
- 状态：`Resolved`
- 位置：`Sources/RoamerCore/Runtime/SimulatorSceneRuntime.swift`
- 摘要：`真实舞台的 LLDB 表达式符号冲突和10秒预算导致 Scene 捕获失败`
- 风险：`外部消费项目不能获得真实场景结构`
- 预期修复：`唯一表达式变量名；在已有整体 watchdog 内配置30秒表达式预算`
- 验证：`实际833实体场景捕获、detach、恢复后原生操作`
- 解决证据：`f644e21；HappyPianist .build/TestResults/roamer.wLhN35Vj，89.159秒 XCUITest 1/1，guest/host/export均0，833实体、318模型边界，detach=true`


## 验证与未覆盖

- 完整复现入口、版本、时长、退出状态、真实媒体与几何指标、历史失败和限制统一见 Git 跟踪的 [外部消费者验收记录](../../../Tests/AutomationProbe/README.md)。
- Issue 八项验收逐项核对：①同一 XCTest 原生相机→截图→交还→原生交互通过；②本地 Git 不可变 SHA 真正被 SwiftPM 解析且外部测试 Runner 运行通过，正式 App 不链接；③四个实际位姿归消费者测试维护，原图与业务状态核验；④四段各12秒覆盖同一16–24秒且独立 PCM、时间戳、解码校验通过，真实 Slider/AX 0→29.56404秒；⑤CLI 与库共用 Core／SimulatorInputCommand，既有 CLI 发现／参数／版本／证据回归通过；⑥身份、非法输入、断连、任务取消、并发、SIGTERM、真实120秒超时、PID替换、记录失败与恢复的单测及实际 Fixture 核验；⑦SwiftPM 198项（196通过、2显式 opt-in）、Release arm64、最低 macOS 26.6、原 AGPL 许可打包，真实消费者固定版本验收；⑧公共 API、启动方式、版本契约、许可和边界均入库，原探针路径不再重复维护。
- 尚未执行的外延边界：实际 scope 内重启（需单独授权；身份及状态存储单测，未来专用机验证）；手动相机并发／已有他人相机覆盖（避免接管真实用户；已有锁及覆盖拒绝单测，受控双控制者补验）；SIGKILL（进程不能协作清理，需验证显式 handoff 恢复）；自定义 device set（未配置独立 set，已有 inventory/identity 单测）；其他受支持 runtime/macOS 最低版本（当前只有27.2/当前macOS实测，需对应环境回归）；新增其他键盘布局、不同手与全手势组合（共享既有 HID 后端、wire/输入单测，未来真实 Fixture 矩阵）；复杂曲谱、长曲与动态人物候选（真实消费者当前仅内置基准静态舞台及真实音频，属消费项目专项演出质量验收）。这些不替代对应未验条件的实测，也不阻塞本次明确的27.2工作流 Gate；不得宣称普适支持已完整通过。
- 最终真实 Fixture：会话/所有权/恢复149.704秒、录制40.515秒，均1/1通过且退出0；3秒正常、2.272秒提前结束、3秒恢复后录制成功，四个中断失败回执通过检查。专用设备列表前后一致，前台App两次采样一致，鼠标位置不同；因此不宣称宿主指针始终未变，需在无人操作隔离宿主补验，现有实现仅通过Simulator HID而不驱动宿主指针，不阻塞已验工作流。
- 原始录像起点不同；共同乐段由实际音源对齐而不是固定 sleep 或 UI 整秒。0.25ms是波形搜索网格，不是物理同步精度。正式远端版本、主分支 CI 与 Homebrew 发布均未执行；只完成本地发布准备。
