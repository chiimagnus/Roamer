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
        recordingRoot: URL? = nil,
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
        var arguments = ["--device", device.udid, "test-session", bundleID, path]
        if let recordingRoot { arguments.append(recordingRoot.path) }
        host.arguments = arguments
        let cleanupTimeout = recordingRoot == nil ? 30 : 75
        host.standardOutput = handle
        host.standardError = handle
        try host.run()
        defer {
            if host.isRunning {
                host.terminate()
                if !wait(until: .now() + .seconds(cleanupTimeout), { !host.isRunning }) {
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
        guard wait(until: .now() + .seconds(cleanupTimeout), { !host.isRunning }) else {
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

    func testRealRecordingLifecycle() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let rawUDID = environment["ROAMER_AUTOMATION_REAL_DEVICE"] else {
            throw XCTSkip("Requires explicit dedicated test Simulator and installed Fixture")
        }
        let udid = try XCTUnwrap(UUID(uuidString: rawUDID))
        let root = URL(fileURLWithPath: try XCTUnwrap(environment["ROAMER_AUTOMATION_REAL_OUTPUT"]))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let output = try NewOutputDirectory.create(path: root.appendingPathComponent("recording-lifecycle").path)
        let service = SimulatorService(udid: udid)
        let device = try service.bootedAVP()
        try assertRestored(service, device)

        let container = try device.runSimctl("get_app_container", [bundleID, "data"],
                                              deadline: .now() + 10).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let oracle = URL(fileURLWithPath: container).appendingPathComponent("Documents/audio.json")
        func audioOracle() -> [String: Any]? {
            guard let data = try? Data(contentsOf: oracle) else { return nil }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
        let oldSession = audioOracle()?["session"] as? String
        if (try? service.runningPID(bundleID, on: device, deadline: .now() + 10)) != nil {
            try service.terminate(bundleID, on: device)
        }
        // The recording test needs an independent real audio source, not AX.
        // Launch only the dedicated Fixture in its audio test mode.
        _ = try device.runSimctl("launch", [bundleID, "--recording-tone"])
        defer { try? service.terminate(bundleID, on: device) }
        guard wait(until: .now() + 20, {
            let state = audioOracle()
            guard let current = state?["session"] as? String else { return false }
            return current != oldSession && state?["playing"] as? Bool == true
        }) else { throw RoamerError.message("Fixture did not start its actual tone") }
        let route = try SimulatorAudioStatus.current(simulator: service)
        let options = RoamerRecordingOptions(maximumWidth: 1280, maximumHeight: 720,
                                             framesPerSecond: 24, codec: .h264, keepRaw: true)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        func manifest(_ path: URL) throws -> SimulatorRecording.Manifest {
            try decoder.decode(SimulatorRecording.Manifest.self, from: Data(contentsOf: path.appendingPathComponent("recording.json")))
        }
        func verifyReceipt(_ receipt: RoamerRecordingReceipt, root: URL,
                           reason: SimulatorRecording.CompletionReason) throws {
            let directory = root.appendingPathComponent(receipt.directoryName)
            let result = try manifest(directory)
            XCTAssertEqual(result.state, .completed)
            XCTAssertEqual(result.completionReason, reason)
            XCTAssertEqual(result.finalDurationSeconds, receipt.durationSeconds)
            XCTAssertEqual(receipt.manifestData, try Data(contentsOf: directory.appendingPathComponent("recording.json")))
            XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent(receipt.movieRelativePath).path))
            let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("SimulatorFixture/Tools/verify-audio.py")
            let audio = try ProcessRunner.run("/usr/bin/env", ["python3", script.path,
                directory.appendingPathComponent("audio.wav").path, "997"], deadline: .now() + 15)
            try Data(audio.stdout.utf8).write(to: directory.appendingPathComponent("audio-verification.txt"))
        }
        func verifyFailure(_ directory: URL) throws {
            let children = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            XCTAssertEqual(children.count, 1)
            let capture = try XCTUnwrap(children.first)
            let result = try manifest(capture)
            XCTAssertEqual(result.state, .failed)
            XCTAssertNotNil(result.failure)
            XCTAssertNil(result.finalRecordingFile)
            XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: capture.path).contains { $0.contains("reserve") })
            try assertRestored(service, device)
            let actualRoute = try SimulatorAudioStatus.current(simulator: service)
            XCTAssertEqual(actualRoute.input, route.input)
            XCTAssertEqual(actualRoute.output, route.output)
        }

        let normal = output.appendingPathComponent("normal")
        try withHost(name: "normal", device: device, output: output, succeeds: true, recordingRoot: normal) { path, _ in
            try withSession(path, device: device) { session in
                try session.setHeadPose(pose)
                try session.startRecording(durationSeconds: 3, options: options)
                let fixed = try session.waitForRecording(timeoutSeconds: 45)
                XCTAssertEqual(fixed.durationSeconds, 3, accuracy: 0.001)
                try verifyReceipt(fixed, root: normal, reason: .durationReached)
                try session.startRecording(durationSeconds: 20, options: options)
                let png = try session.captureScreenshot()
                try png.write(to: output.appendingPathComponent("during-recording.png"))
                let early = try session.finishRecording(timeoutSeconds: 45)
                XCTAssertGreaterThan(early.durationSeconds, 0)
                XCTAssertLessThan(early.durationSeconds, 20)
                try verifyReceipt(early, root: normal, reason: .requestedCompletion)
                XCTAssertNotEqual(fixed.directoryName, early.directoryName)
            }
        }
        try assertRestored(service, device)

        for name in ["body-error", "timeout", "signal", "disconnect"] {
            let captureRoot = output.appendingPathComponent(name)
            try withHost(name: name, device: device, output: output, succeeds: false,
                         recordingRoot: captureRoot) { path, host in
                if name == "disconnect" {
                    let peer = try SessionSocket.connect(path: path, deadline: .now() + 10, check: {})
                    try peer.send(.bind(version: SessionWire.version, device: udid, dataPath: device.dataPath,
                                        bundleID: bundleID), deadline: .now() + 10, check: {})
                    guard case .bound = try peer.receiveReply(deadline: .now() + 10, check: {}) else {
                        return XCTFail("Expected binding")
                    }
                    try peer.send(.pose(pose), deadline: .now() + 10, check: {})
                    guard case .ok = try peer.receiveReply(deadline: .now() + 10, check: {}) else {
                        return XCTFail("Expected pose")
                    }
                    try peer.send(.startRecording(durationSeconds: 30, options: options), deadline: .now() + 10, check: {})
                    guard case .ok = try peer.receiveReply(deadline: .now() + 45, check: {}) else {
                        return XCTFail("Expected actual recording readiness")
                    }
                    return
                }
                XCTAssertThrowsError(try withSession(path, device: device) { session in
                    try session.setHeadPose(pose)
                    try session.startRecording(durationSeconds: 30, options: options)
                    switch name {
                    case "body-error": throw Expected.body
                    case "signal": host.terminate()
                    default: break
                    }
                    _ = try session.waitForRecording(timeoutSeconds: name == "timeout" ? 1 : 45)
                })
            }
            try verifyFailure(captureRoot)
        }
        // Demonstrate that all failure cases released enough resources for
        // another successful recording, not merely that the host exited.
        let recovered = output.appendingPathComponent("recovered")
        try withHost(name: "recovered", device: device, output: output, succeeds: true,
                     recordingRoot: recovered) { path, _ in
            try withSession(path, device: device) { session in
                try session.startRecording(durationSeconds: 3, options: options)
                let receipt = try session.waitForRecording(timeoutSeconds: 45)
                try verifyReceipt(receipt, root: recovered, reason: .durationReached)
            }
        }
        try assertRestored(service, device)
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
        // Camera recovery does not require the system Accessibility service.
        // A new Fixture-owned oracle session is its actual readiness condition.
        // Native AX readiness and actions are tested in the external XCUITest.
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

        try withHost(name: "invalid-input", device: device, output: output, succeeds: false) { path, _ in
            XCTAssertThrowsError(try withSession(path, device: device) { session in
                try session.setHeadPose(pose)
                try session.perform(.drag(from: .init(x: -1, y: 0), to: .init(x: 10, y: 10),
                                          durationMilliseconds: 300))
            }) { error in
                XCTAssertTrue(error is RoamerAutomationError, String(describing: error))
            }
        }
        try assertRestored(service, device)
        XCTAssertEqual(try Data(contentsOf: oracle), beforeState, "Invalid input must not mutate the Fixture")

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
