import Foundation
import ImageIO
import Synchronization
import XCTest
@testable import RoamerAutomation
@testable import RoamerCore

/// Explicitly opt in on a dedicated, booted Simulator with the Fixture installed.
final class RoamerHostIntegrationTests: XCTestCase {
    private let bundleID = "com.chiimagnus.RoamerTestApp"
    private let pose = RoamerPose(x: -0.4, y: 0.2, z: 0, yawDegrees: -15, pitchDegrees: 0)
    private enum Expected: Error { case body }

    private var binary: URL {
        Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("roamer")
    }

    private func wait(until deadline: DispatchTime, _ condition: () -> Bool) -> Bool {
        while DispatchTime.now() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return condition()
    }

    private func withHost(
        name: String, device: SimulatorDevice, output: URL, succeeds: Bool,
        _ body: (String, Process) throws -> Void
    ) throws {
        let directory = URL(fileURLWithPath: "/tmp/roamer-real-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let path = directory.appendingPathComponent("s").path
        let log = output.appendingPathComponent(name + ".log")
        try Data().write(to: log, options: .withoutOverwriting)
        let handle = try FileHandle(forWritingTo: log)
        defer { try? handle.close() }
        let host = Process()
        host.executableURL = binary
        host.arguments = ["--device", device.udid, "test-session", bundleID, path]
        host.standardOutput = handle
        host.standardError = handle
        try host.run()
        defer {
            if host.isRunning {
                host.terminate()
                if !wait(until: .now() + 30, { !host.isRunning }) {
                    XCTFail("Host failed cooperative shutdown; socket and evidence retained: \(directory.path)")
                }
            }
            if !host.isRunning { try? FileManager.default.removeItem(at: directory) }
        }
        guard wait(until: .now() + 15, {
            FileManager.default.fileExists(atPath: path) || !host.isRunning
        }), host.isRunning else {
            throw RoamerAutomationError.transport("Host did not listen: \(log.path)")
        }
        try body(path, host)
        guard wait(until: .now() + 30, { !host.isRunning }) else {
            throw RoamerAutomationError.transport("Host did not exit: \(log.path)")
        }
        XCTAssertEqual(host.terminationReason, .exit, name)
        XCTAssertEqual(host.terminationStatus, succeeds ? 0 : 1, name)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path), name)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [], name)
    }

    private func withSession<T>(_ path: String, device: SimulatorDevice,
                                _ body: (RoamerSession) throws -> T) throws -> T {
        try RoamerSession.withSession(socketPath: path, device: XCTUnwrap(UUID(uuidString: device.udid)),
                                      dataPath: device.dataPath, appBundleID: bundleID, body)
    }

    private func assertRestored(_ service: SimulatorService, _ device: SimulatorDevice) throws {
        let native = try service.nativeHeadPose(for: device)
        guard try SimulatorStateStore().activeHeadPose(
            udid: device.stateKey, bootIdentifier: device.bootIdentifier, nativePose: native) == nil else {
            throw RoamerError.message("Camera override still present; stop instead of taking over")
        }
        try service.withInputLock(for: device) {}
    }

    func testRealHostOwnershipAndRecovery() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let rawUDID = environment["ROAMER_AUTOMATION_REAL_DEVICE"] else {
            throw XCTSkip("Requires explicit dedicated test Simulator and installed Fixture")
        }
        let udid = try XCTUnwrap(UUID(uuidString: rawUDID), "Invalid dedicated test Simulator UDID")
        let output = URL(fileURLWithPath: try XCTUnwrap(environment["ROAMER_AUTOMATION_REAL_OUTPUT"]))
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
        let service = SimulatorService(udid: udid)
        let device = try service.bootedAVP()
        try assertRestored(service, device)
        let container = try device.runSimctl("get_app_container", [bundleID, "data"],
                                              deadline: .now() + 10).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let oracle = URL(fileURLWithPath: container).appendingPathComponent("Documents/interaction.json")
        func oracleSession() -> String? {
            guard let data = try? Data(contentsOf: oracle),
                  let state = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            return state["session"] as? String
        }
        // The opt-in run owns this Fixture, not arbitrary Simulator Apps.
        if (try? service.runningPID(bundleID, on: device, deadline: .now() + 10)) != nil {
            try service.terminate(bundleID, on: device)
        }
        let previousSession = oracleSession()
        _ = try service.launch(bundleID, on: device)
        defer { try? service.terminate(bundleID, on: device) }
        let initialPID = try service.runningPID(bundleID, on: device, deadline: .now() + 10)
        guard wait(until: .now() + 15, {
            guard let current = oracleSession() else { return false }
            return current != previousSession
        }) else { throw RoamerAutomationError.transport("Fixture did not publish a new interaction session") }
        _ = try ProcessRunner.run(binary.path, ["--device", device.udid, "wait", bundleID, "15"],
                                  deadline: .now() + 20)
        let beforeState = try Data(contentsOf: oracle)
        try beforeState.write(to: output.appendingPathComponent("oracle-before.json"))

        try withHost(name: "normal", device: device, output: output, succeeds: true) { path, _ in
            try withSession(path, device: device) { session in
                XCTAssertEqual(session.identity.pid, initialPID)
                let before = try session.captureScreenshot()
                try session.setHeadPose(pose)
                XCTAssertThrowsError(try ProcessRunner.run(binary.path,
                    ["--device", device.udid, "handoff"], deadline: .now() + 10)) { error in
                    guard case let RoamerError.commandFailed(_, status, stderr) = error else {
                        return XCTFail("Expected concurrent CLI rejection, got \(error)")
                    }
                    XCTAssertEqual(status, 1)
                    XCTAssertTrue(stderr.contains("Another Roamer input command owns this Simulator"))
                }
                let changed = try session.captureScreenshot()
                for (name, data) in [("before", before), ("changed", changed)] {
                    let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
                    XCTAssertNotNil(CGImageSourceCreateImageAtIndex(source, 0, nil))
                    try data.write(to: output.appendingPathComponent(name + ".png"))
                }
                XCTAssertNotEqual(before, changed)
                // Automatic restoration, without explicit handoff.
            }
        }
        try assertRestored(service, device)
        try service.screenshot(output.appendingPathComponent("restored.png").path, from: device)
        let afterState = try Data(contentsOf: oracle)
        XCTAssertEqual(beforeState, afterState, "Camera operations must not mutate the App interaction state")
        try afterState.write(to: output.appendingPathComponent("oracle-after.json"))

        try withHost(name: "body-error", device: device, output: output, succeeds: true) { path, _ in
            XCTAssertThrowsError(try withSession(path, device: device) { session in
                try session.setHeadPose(pose)
                throw Expected.body
            }) { XCTAssertTrue($0 is Expected) }
        }
        try assertRestored(service, device)

        try withHost(name: "peer-exit", device: device, output: output, succeeds: false) { path, _ in
            let peer = try SessionSocket.connect(path: path, deadline: .now() + 10, check: {})
            try peer.send(.bind(version: SessionWire.version, device: udid, dataPath: device.dataPath, bundleID: bundleID),
                          deadline: .now() + 10, check: {})
            guard case .bound = try peer.receiveReply(deadline: .now() + 10, check: {}) else {
                return XCTFail("Expected real bound session")
            }
            try peer.send(.pose(pose), deadline: .now() + 10, check: {})
            guard case .ok = try peer.receiveReply(deadline: .now() + 10, check: {}) else {
                return XCTFail("Expected real pose completion")
            }
            // Dropping the peer without finish simulates runner disappearance.
        }
        try assertRestored(service, device)

        try withHost(name: "signal", device: device, output: output, succeeds: false) { path, host in
            XCTAssertThrowsError(try withSession(path, device: device) { session in
                try session.setHeadPose(pose)
                host.terminate()
                _ = try session.captureScreenshot()
            })
        }
        try assertRestored(service, device)

        try withHost(name: "task-cancelled", device: device, output: output, succeeds: false) { path, _ in
            let ready = DispatchSemaphore(value: 0)
            let proceed = DispatchSemaphore(value: 0)
            let done = DispatchSemaphore(value: 0)
            let outcome = Mutex<String?>(nil)
            let dataPath = device.dataPath
            let bundleID = self.bundleID
            let pose = self.pose
            let task = Task.detached {
                defer { done.signal() }
                do {
                    try RoamerSession.withSession(socketPath: path, device: udid, dataPath: dataPath,
                                                  appBundleID: bundleID) { session in
                        try session.setHeadPose(pose)
                        ready.signal()
                        guard proceed.wait(timeout: .now() + 15) == .success else {
                            throw RoamerError.message("Test cancellation barrier timed out")
                        }
                        _ = try session.captureScreenshot()
                    }
                    outcome.withLock { $0 = "Unexpected success" }
                } catch is CancellationError {
                    outcome.withLock { $0 = "cancelled" }
                } catch {
                    outcome.withLock { $0 = String(describing: error) }
                }
            }
            let positioned = ready.wait(timeout: .now() + 15)
            task.cancel()
            proceed.signal()
            XCTAssertEqual(positioned, .success)
            XCTAssertEqual(done.wait(timeout: .now() + 15), .success)
            XCTAssertEqual(outcome.withLock { $0 }, "cancelled")
        }
        try assertRestored(service, device)

        try withHost(name: "idle-timeout", device: device, output: output, succeeds: false) { path, _ in
            let peer = try SessionSocket.connect(path: path, deadline: .now() + 10, check: {})
            try peer.send(.bind(version: SessionWire.version, device: udid, dataPath: device.dataPath,
                                bundleID: bundleID), deadline: .now() + 10, check: {})
            guard case .bound = try peer.receiveReply(deadline: .now() + 10, check: {}) else {
                return XCTFail("Expected bound session")
            }
            try peer.send(.pose(pose), deadline: .now() + 10, check: {})
            guard case .ok = try peer.receiveReply(deadline: .now() + 10, check: {}) else {
                return XCTFail("Expected pose completion")
            }
            // Do not send a next request. Verify the actual production idle deadline.
            guard case let .failure(message) = try peer.receiveReply(deadline: .now() + 135, check: {}) else {
                return XCTFail("Expected host timeout")
            }
            XCTAssertTrue(message.contains("deadline exceeded"), message)
        }
        try assertRestored(service, device)

        try withHost(name: "replaced-pid", device: device, output: output, succeeds: false) { path, _ in
            XCTAssertThrowsError(try withSession(path, device: device) { session in
                try session.setHeadPose(pose)
                try service.terminate(bundleID, on: device)
                _ = try service.launch(bundleID, on: device)
                XCTAssertNotEqual(try service.runningPID(bundleID, on: device, deadline: .now() + 10), initialPID)
                // Finish must reject the changed instance while restoring camera.
            })
        }
        try assertRestored(service, device)
    }
}
