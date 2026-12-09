# P1｜阶段审查

审查对象：[P1 实施计划](plan-p1.md)。
实时任务状态以 `todo.toml` 为准。

## 结论

- **结果**：Go（仅指 Issue P0 的 visionOS 27.2 相机测试工作流，可进入 P2；不代表完整 Issue 或发布验收）。
- **依据**：真实外部 XCUITest 已直接通过 SwiftPM API 切换四种取景、采集六张原图、交还相机并继续原生操作；真实独立 Fixture 覆盖正常与多种异常退出，核心复用且原探针已删除。常规回归与 Release 构建通过。完整环境与未验条件见下。

## 任务与改动

- **P1-T1 验证实际跨环境相机调用**：`15b9736`，真实 visionOS Runner 经本地 Unix socket 请求宿主并恢复相机，1/1 XCUITest。
- **P1-T2 收敛公共 API 和生命周期**：`8cc42ef`，`RoamerAutomation`、`AutomationHost`、`SimulatorService.withCameraSession` 共享核心位姿事务与设备锁；公共 API、原图传输、明确身份、有界等待及恢复；真实外部消费者和 Fixture 入口入库。

## 发现项

审查期间发现 Fixture 初始截图可能处于启动占位状态，已改为等待独立 oracle 新 session 和 AX 就绪；复验初始、改变、恢复三张实际画面，前后 oracle 完全一致。另在正常 scope finish 增加最终 PID 核对，并通过真实 PID 替换测试。外部报告导出失败纳入脚本退出判据。当前已知问题不阻塞 P0 在已测平台的相机调用。

## 验证与未覆盖

- 详细环境、原始证据位置、复现命令、退出码、验收结果及限制统一见 Git 跟踪的 [外部消费者验收记录](../../../Tests/AutomationProbe/README.md) 和 [公共自动化契约](../../../docs/features/automation.md)。
- `swift test` 193 项：192 通过、1 项显式 opt-in 跳过、0 失败；独立真实 Fixture 测试 1/1 通过（148.734 秒）。Release、根 help、test-session help、version、脚本语法与 diff 检查均通过。外部 XCUITest 1/1（68.940 秒），两个进程均退出 0；后续的最终 PID 核对由真实 Fixture 复验，尚未以提交后的同版宿主重新运行外部工程。
- 真实默认 device set、多个已启动设备下显式选择、正常、抛错、并发 CLI 写入拒绝、断线、SIGTERM、Swift Task 取消、120 秒超时、PID 替换、锁释放和 socket 清理均验证。已有/不确定 override 的逻辑由 state-store 单测覆盖；没有实际接管另一使用者的相机。
- 未测实际 scope 内 reboot、手动相机移动、SIGKILL、非默认 device set、其它 runtime、全边界组合。原因分别为重启需单独授权、避免人为操作共享环境、不可保证强杀清理、未配置独立 custom set、当前项目仅验收 27.2 及本轮执行范围；相关逻辑单测与已测恢复作为部分证据。真实未覆盖场景须在专用授权环境补验，限制通用发布结论，不否定当前实测关键 Gate。
- HappyPianist 仅使用固定提交的隔离副本，尚未修改其主工作树。Roamer 未推送或发布；正式远端依赖需可获取的固定版本。P2 的同片段多视角录制、手势、AX 与 scene 完整验收尚未开始。
