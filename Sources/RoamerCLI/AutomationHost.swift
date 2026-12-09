import Darwin
import Foundation
import RoamerAutomation
import RoamerCore

/// A finite, local, explicitly bound test host. The CLI owns process signals;
/// the library and Core never install signal handlers on behalf of a caller.
enum AutomationHost {
    static func run(simulator: SimulatorService, bundleID: String, socketPath: String) throws {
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

        try InputInterruption.withSignalHandling { interruption in
            let device = try simulator.bootedAVP(deadline: .now() + 10)
            let listener = try SessionSocket.listen(path: socketPath)
            let result = Result {
                FileHandle.standardOutput.write(Data("READY \(device.udid)\n".utf8))
                let peer = try listener.accept(deadline: .now() + 240, check: interruption.check)
                try peer.verifySameUser()
                try serve(peer: peer, simulator: simulator, device: device,
                          bundleID: bundleID, directory: directory, interruption: interruption)
            }
            // Never unlink a path for which bind did not succeed.
            guard unlink(socketPath) == 0 else {
                let cleanup = "unlink socket: \(String(cString: strerror(errno)))"
                if case let .failure(original) = result {
                    throw RoamerAutomationError.recovery(original: String(describing: original), cleanup: cleanup)
                }
                throw RoamerAutomationError.transport(cleanup)
            }
            try result.get()
        }
    }

    private static func serve(
        peer: SessionSocket, simulator: SimulatorService, device: SimulatorDevice,
        bundleID: String, directory: URL, interruption: InputInterruption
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
                try peer.send(.bound(.init(deviceUDID: udid, bundleID: bundleID, pid: session.pid)),
                              deadline: .now() + 30, check: interruption.check)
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
                        try peer.sendPNG(png, deadline: deadline, check: interruption.check)
                    case .handoff:
                        try session.handoff()
                        try peer.send(.ok, deadline: .now() + 30, check: interruption.check)
                    case .finish:
                        return
                    }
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
