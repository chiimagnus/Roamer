import Darwin
import Foundation
import RoamerAutomation
import RoamerCore

/// A finite, local, explicitly bound test host. The CLI owns process signals;
/// the library and Core never install signal handlers on behalf of a caller.
enum AutomationHost {
    static func run(simulator: SimulatorService, bundleID: String, socketPath: String,
                    artifactPath: String? = nil) throws {
        try InputInterruption.withSignalHandling { interruption in
            let device = try simulator.bootedAVP(deadline: .now() + 10)
            try withListener(path: socketPath) { listener, directory in
                FileHandle.standardOutput.write(Data("READY \(device.udid)\n".utf8))
                let peer = try listener.accept(deadline: .now() + 240, check: interruption.check)
                try peer.verifySameUser()
                try serve(peer: peer, simulator: simulator, device: device,
                          bundleID: bundleID, directory: directory,
                          makeArtifactRoot: { try artifactPath.map { try NewOutputDirectory.create(path: $0) } },
                          interruption: interruption)
            }
        }
    }

    static func withListener<T>(path socketPath: String,
                                _ operation: (SessionSocket, URL) throws -> T) throws -> T {
        guard socketPath.hasPrefix("/") else {
            throw RoamerAutomationError.configuration("Use an absolute socket path in a private directory")
        }
        let directory = URL(fileURLWithPath: socketPath).deletingLastPathComponent()
        var attributes = stat()
        guard lstat(directory.path, &attributes) == 0,
              attributes.st_mode & S_IFMT == S_IFDIR,
              attributes.st_uid == geteuid(),
              attributes.st_mode & 0o077 == 0 else {
            throw RoamerAutomationError.configuration("Socket parent must be a real, host-owned private directory (0700)")
        }

        let listener = try SessionSocket.listen(path: socketPath)
        let result = Result { try operation(listener, directory) }
        // Never unlink a path for which bind did not succeed.
        guard unlink(socketPath) == 0 else {
            let cleanup = "unlink socket: \(String(cString: strerror(errno)))"
            if case let .failure(original) = result {
                throw RoamerAutomationError.recovery(original: String(describing: original), cleanup: cleanup)
            }
            throw RoamerAutomationError.transport(cleanup)
        }
        return try result.get()
    }

    static func serve(
        peer: SessionSocket, simulator: SimulatorService, device: SimulatorDevice,
        bundleID: String, directory: URL, makeArtifactRoot: () throws -> URL?, interruption: InputInterruption
    ) throws {
        do {
            let request = try peer.receiveRequest(deadline: .now() + 30, check: interruption.check)
            guard case let .bind(version, udid, dataPath, requestedBundle) = request,
                  version == SessionWire.version,
                  udid.uuidString == device.udid, requestedBundle == bundleID,
                  URL(fileURLWithPath: dataPath).resolvingSymlinksInPath().standardizedFileURL.path
                    == URL(fileURLWithPath: device.dataPath).resolvingSymlinksInPath().standardizedFileURL.path else {
                throw RoamerAutomationError.configuration("Protocol, Simulator identity or app bundle does not match the host")
            }

            try simulator.withCameraSession(for: device, bundleID: bundleID) { session in
                let artifactRoot = try makeArtifactRoot()
                var activeRecording: AutomationRecording?
                let inputInterruption = InputInterruption(externalCheck: {
                    try interruption.check()
                    try peer.checkPeerAwaitingReply()
                })
                func checkWaitingPeer() throws {
                    try interruption.check()
                    try peer.checkPeerAwaitingReply()
                }
                try peer.send(.bound(.init(deviceUDID: udid, bundleID: bundleID, pid: session.pid)),
                              deadline: .now() + 30, check: interruption.check)
                do {
                    while true {
                        let request = try peer.receiveRequest(deadline: .now() + 120, check: interruption.check)
                        try interruption.check()
                        switch request {
                        case .bind:
                            throw RoamerAutomationError.protocolViolation("Already bound")
                        case let .pose(pose):
                            let headPose = try HeadPose.make(
                                x: pose.x, y: pose.y, z: pose.z, yawDegrees: pose.yawDegrees,
                                pitchDegrees: pose.pitchDegrees, rollDegrees: pose.rollDegrees
                            )
                            try session.setHeadPose(headPose)
                            try peer.send(.ok, deadline: .now() + 30, check: interruption.check)
                        case .screenshot:
                            let png = try capture(session: session, directory: directory)
                            let deadline = DispatchTime.now() + 30
                            try peer.send(.png, deadline: deadline, check: interruption.check)
                            try peer.sendPayload(png, deadline: deadline, check: interruption.check)
                        case let .input(input):
                            try session.verifyViewpoint()
                            try SimulatorInputCommand.perform(input, simulator: simulator, device: device,
                                                              interruption: inputInterruption, showNativeIndicator: false)
                            try session.verifyViewpoint()
                            try peer.send(.ok, deadline: .now() + 30, check: interruption.check)
                        case let .waitForAccessibility(timeout):
                            try session.verifyViewpoint()
                            _ = try SimulatorAccessibility.wait(simulator: simulator, device: device,
                                bundleID: bundleID, pid: session.pid, timeoutSeconds: timeout, check: checkWaitingPeer)
                            try session.verifyViewpoint()
                            try peer.send(.ok, deadline: .now() + 30, check: interruption.check)
                        case let .press(nodeID):
                            try session.verifyViewpoint()
                            try SimulatorAccessibility.press(simulator: simulator, device: device, bundleID: bundleID,
                                pid: session.pid, nodeID: nodeID, deadline: .now() + 45, check: checkWaitingPeer)
                            try session.verifyViewpoint()
                            try peer.send(.ok, deadline: .now() + 30, check: interruption.check)
                        case .observe, .scene:
                            guard let artifactRoot else {
                                throw RoamerAutomationError.configuration("Start the host with an artifact output directory")
                            }
                            try session.verifyViewpoint()
                            let name = UUID().uuidString
                            let output = artifactRoot.appendingPathComponent(name)
                            let manifest: String
                            if case .scene = request {
                                guard activeRecording == nil else {
                                    throw RoamerAutomationError.configuration("Collect the recording before capturing a scene")
                                }
                                manifest = try SimulatorSceneSnapshot.capture(simulator: simulator, device: device,
                                    bundleID: bundleID, pid: session.pid, outputPath: output.path, check: checkWaitingPeer)
                            } else {
                                manifest = try SimulatorObservation.capture(simulator: simulator, device: device,
                                    bundleID: bundleID, pid: session.pid, outputPath: output.path, deadline: .now() + 45, check: checkWaitingPeer)
                            }
                            try session.verifyViewpoint()
                            let deadline = DispatchTime.now() + 30
                            try peer.send(.captured(directoryName: name), deadline: deadline, check: interruption.check)
                            try peer.sendPayload(Data(contentsOf: URL(fileURLWithPath: manifest)), deadline: deadline, check: interruption.check)
                            try peer.sendPayload(Data(contentsOf: output.appendingPathComponent("screenshot.png")),
                                             deadline: deadline, check: interruption.check)
                        case let .startRecording(duration, options):
                            guard let artifactRoot else {
                                throw RoamerAutomationError.configuration("Start the host with an artifact output directory")
                            }
                            guard activeRecording == nil else {
                                throw RoamerAutomationError.protocolViolation("Collect the previous recording first")
                            }
                            try session.verifyViewpoint()
                            let recording = try AutomationRecording(device: device, root: artifactRoot,
                                                                     durationSeconds: duration, options: options)
                            activeRecording = recording
                            try recording.waitUntilReady(check: checkWaitingPeer)
                            try session.verifyViewpoint()
                            try peer.send(.ok, deadline: .now() + 30, check: interruption.check)
                        case let .endRecording(early, timeout):
                            guard let recording = activeRecording else {
                                throw RoamerAutomationError.protocolViolation("No active recording")
                            }
                            guard (1...SessionWire.recordingWaitLimitSeconds).contains(timeout) else {
                                throw RoamerAutomationError.configuration("Invalid recording wait timeout")
                            }
                            try session.verifyViewpoint()
                            let receipt = try recording.finish(early: early, timeoutSeconds: timeout,
                                                               check: checkWaitingPeer)
                            activeRecording = nil
                            try session.verifyViewpoint()
                            try peer.send(.recorded(receipt), deadline: .now() + 30, check: interruption.check)
                        case .handoff:
                            try session.handoff()
                            try peer.send(.ok, deadline: .now() + 30, check: interruption.check)
                        case .finish:
                            guard activeRecording == nil else {
                                throw RoamerAutomationError.protocolViolation("Scope ended without collecting its recording")
                            }
                            return
                        }
                    }
                } catch {
                    if let recording = activeRecording {
                        let outcome: Result<RoamerRecordingReceipt, Error>
                        do { outcome = try recording.cancelAndWait() }
                        catch let cleanup {
                            throw RoamerAutomationError.recovery(original: String(describing: error),
                                                                  cleanup: String(describing: cleanup))
                        }
                        if case let .failure(recordingError) = outcome,
                           String(describing: recordingError) != String(describing: error) {
                            throw RoamerError.message("\(error); recording terminated: \(recordingError)")
                        }
                    }
                    throw error
                }
            }
            // The scope has restored its camera and released the input lock.
            try peer.send(.ok, deadline: .now() + 30, check: interruption.check)
        } catch {
            // Recovery runs before sending a failure. A disconnected peer may
            // not receive it; the CLI still returns the real failure.
            try? peer.send(.failure(String(describing: error)), deadline: .now() + 2, check: {})
            throw error
        }
    }

    private static func capture(session: SimulatorService.CameraSession, directory: URL) throws -> Data {
        let file = directory.appendingPathComponent(UUID().uuidString + ".png")
        let result = Result {
            try session.screenshot(file.path)
            return try Data(contentsOf: file)
        }
        if FileManager.default.fileExists(atPath: file.path) {
            do { try FileManager.default.removeItem(at: file) }
            catch {
                if case let .failure(original) = result {
                    throw RoamerAutomationError.recovery(original: String(describing: original), cleanup: String(describing: error))
                }
                throw error
            }
        }
        return try result.get()
    }
}
