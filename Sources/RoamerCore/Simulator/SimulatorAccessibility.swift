import Darwin
import Dispatch
import Foundation

package enum SimulatorAccessibility {
    package static let defaultWaitTimeoutSeconds = 30.0

    package static func wait(
        simulator: SimulatorService,
        bundleID: String,
        timeoutSeconds: Double = defaultWaitTimeoutSeconds
    ) throws -> Int32 {
        let timeout = try timeoutNanoseconds(timeoutSeconds)
        let deadline = DispatchTime.now() + .nanoseconds(Int(timeout))
        let device: SimulatorDevice
        let pid: Int32
        do {
            device = try simulator.bootedAVP(deadline: deadline)
            pid = try simulator.runningPID(bundleID, on: device, deadline: deadline)
        } catch {
            if deadlineReached(deadline) {
                throw timeoutError(seconds: timeoutSeconds, lastFailure: nil)
            }
            throw error
        }
        return try wait(simulator: simulator, device: device, bundleID: bundleID, pid: pid,
                        timeoutSeconds: timeoutSeconds, deadline: deadline)
    }

    package static func wait(
        simulator: SimulatorService, device: SimulatorDevice, bundleID: String, pid: Int32,
        timeoutSeconds: Double, check: () throws -> Void
    ) throws -> Int32 {
        let timeout = try timeoutNanoseconds(timeoutSeconds)
        return try wait(simulator: simulator, device: device, bundleID: bundleID, pid: pid,
                        timeoutSeconds: timeoutSeconds, deadline: .now() + .nanoseconds(Int(timeout)), check: check)
    }

    private static func wait(
        simulator: SimulatorService, device: SimulatorDevice, bundleID: String, pid: Int32,
        timeoutSeconds: Double, deadline: DispatchTime, check: () throws -> Void = {}
    ) throws -> Int32 {
        var lastFailure: NativeAccessibilityError?
        while true {
            try check()
            guard !deadlineReached(deadline) else {
                throw timeoutError(seconds: timeoutSeconds, lastFailure: lastFailure)
            }
            let currentPID: Int32
            do {
                currentPID = try simulator.runningPID(bundleID, on: device, deadline: deadline)
            } catch {
                if deadlineReached(deadline) {
                    throw timeoutError(seconds: timeoutSeconds, lastFailure: lastFailure)
                }
                throw RoamerError.message("等待 AX ready 期间目标进程退出：\(error)")
            }
            guard currentPID == pid else {
                throw RoamerError.message("等待 AX ready 期间目标 PID 从 \(pid) 变为 \(currentPID)")
            }

            do {
                _ = try SimulatorObservationRuntime.readAccessibility(
                    device: device,
                    pid: pid,
                    deadline: deadline, check: check
                )
                try check()
                guard try simulator.runningPID(bundleID, on: device, deadline: deadline) == pid else {
                    throw RoamerError.message("AX ready 后目标运行实例已改变")
                }
                return pid
            } catch let error as NativeAccessibilityError {
                switch error {
                case .unavailable:
                    throw error
                case .failed:
                    lastFailure = error
                }
            } catch {
                if deadlineReached(deadline) {
                    throw timeoutError(seconds: timeoutSeconds, lastFailure: lastFailure)
                }
                throw error
            }

            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline.uptimeNanoseconds else {
                throw timeoutError(seconds: timeoutSeconds, lastFailure: lastFailure)
            }
            let remainingMicroseconds = max(1, (deadline.uptimeNanoseconds - now) / 1_000)
            usleep(useconds_t(min(250_000, remainingMicroseconds)))
        }
    }

    package static func press(simulator: SimulatorService, bundleID: String, nodeID: String) throws {
        let device = try simulator.bootedAVP()
        let pid = try simulator.runningPID(bundleID, on: device)
        try press(simulator: simulator, device: device, bundleID: bundleID, pid: pid, nodeID: nodeID)
    }

    package static func press(simulator: SimulatorService, device: SimulatorDevice, bundleID: String,
                              pid: Int32, nodeID: String, deadline: DispatchTime? = nil,
                              check: () throws -> Void = {}) throws {
        try check()
        guard try simulator.runningPID(bundleID, on: device, deadline: deadline) == pid else {
            throw RoamerError.message("AX press target PID changed")
        }
        let objectID = try objectID(from: nodeID, expectedPID: pid)
        try SimulatorObservationRuntime.press(device: device, pid: pid, objectID: objectID, deadline: deadline, check: check)
        guard try simulator.runningPID(bundleID, on: device, deadline: deadline) == pid else {
            throw RoamerError.message("AX press 期间目标运行实例改变")
        }
    }

    private static func deadlineReached(_ deadline: DispatchTime) -> Bool {
        DispatchTime.now().uptimeNanoseconds >= deadline.uptimeNanoseconds
    }

    private static func timeoutError(
        seconds: Double,
        lastFailure: NativeAccessibilityError?
    ) -> RoamerError {
        let detail = lastFailure.map { "；最后错误：\($0)" } ?? ""
        return .message("等待 AX ready 超时（\(seconds) 秒）\(detail)")
    }

    static func timeoutNanoseconds(_ seconds: Double) throws -> UInt64 {
        guard seconds.isFinite, seconds >= 0.1, seconds <= 300 else {
            throw RoamerError.message("wait timeout 必须在 0.1...300 秒：\(seconds)")
        }
        return UInt64((seconds * 1_000_000_000).rounded(.up))
    }

    static func objectID(from nodeID: String, expectedPID: Int32) throws -> UInt64 {
        let parts = nodeID.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let pid = Int32(parts[0]), pid > 0,
              let objectID = UInt64(parts[1]),
              nodeID == "\(pid):\(objectID)" else {
            throw RoamerError.message("AX node ID 必须是 observe 返回的 pid:objectID：\(nodeID)")
        }
        guard pid == expectedPID else {
            throw RoamerError.message("AX node ID 属于旧 PID \(pid)，当前目标 PID 为 \(expectedPID)")
        }
        return objectID
    }
}
