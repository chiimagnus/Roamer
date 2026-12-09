# 可编程自动化与 XCUITest

依据 [Issue #26](https://github.com/chiimagnus/Roamer/issues/26)。让 visionOS XCUITest 在同一测试方法中调用宿主 Roamer 的空间操作与取证能力，继续执行原生交互和断言，而不在生产 App 添加测试入口。

P0：在 HappyPianist 的真实测试中，切换观察者位姿、获取实际新视角截图、交还相机，并继续 XCTest 操作。截图、相机与业务状态均需独立核验。

P1：迁移真实多视角验收，开放实际需要的录制、AX、场景检查与空间手势；验证媒体、播放进度、异常恢复与报告关联。

约束：固定设备及 boot/PID；复用 RoamerCore；不预设分发或传输方式，不增加生产 App 依赖、宿主 GUI 自动化或通用命令执行。真实 visionOS 27.2 验收是完成门槛。
