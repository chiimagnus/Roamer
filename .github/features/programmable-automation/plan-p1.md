# P1（Issue P0）：真实相机测试闭环

先验证 visionOS Test Runner 到 macOS 宿主的最小类型化调用，再确定公开产品。现有 `SimulatorService` 已拥有设备绑定、位姿、截图及 handoff；无需重写后端。原生位姿回读不是 HID override 的实际画面回读。

<a id="p1-t1"></a>
## P1-T1 验证实际跨环境相机调用

在固定 HappyPianist 提交的隔离副本与专用 27.2 Simulator 运行实验。尝试本机 Unix domain socket，单次测试拥有的私有端点，固定设备、boot 与 App PID，仅允许 pose、screenshot、handoff。将截图关联 XCTest 并在相机交还后继续原生交互。比较实际取景与应用状态，记录失败及完整退出状态；不能以编译、ACK 或像素变化代替真实画面验收。

<a id="p1-t2"></a>
## P1-T2 收敛公共 API 和生命周期

基于实验结果选择分发与会话所有权。处理超时、取消、并发、设备变化、异常结束及资源归属；保持 CLI 契约。真实 Fixture 与外部消费工程验收，单测及 Release 构建通过后审计。
