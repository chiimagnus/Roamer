import Foundation
import RoamerCore
import RoamerProbeWire

// Disposable P0 host: one explicit test device and one connection.
func run() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    guard args.count == 3, let udid = UUID(uuidString: args[0]) else {
        throw ProbeError.message("Expected device UDID, private socket path, App bundle ID")
    }
    let service = SimulatorService(udid: udid)
    let device = try service.bootedAVP()
    let listener = try ProbeSocket.listen(path: args[1])
    defer { try? FileManager.default.removeItem(atPath: args[1]) }
    FileHandle.standardOutput.write(Data("READY \(device.udid)\n".utf8))
    let peer = try listener.accept(timeout: 240)
    let first = try peer.receive(ProbeRequest.self, timeout: 30)
    guard case let .bind(requested) = first, UUID(uuidString: requested) == udid else {
        try peer.send(ProbeReply.failure("Device identity mismatch"))
        throw ProbeError.message("Device identity mismatch")
    }
    let pid = try service.runningPID(args[2], on: device, deadline: .now() + 10)
    var ownsPose = false
    let directory = URL(fileURLWithPath: args[1]).deletingLastPathComponent()
    let screenshot = directory.appendingPathComponent("probe.png")
    defer { try? FileManager.default.removeItem(at: screenshot) }
    func verify() throws {
        try device.verifyBoot()
        guard try service.runningPID(args[2], on: device, deadline: .now() + 10) == pid else {
            throw ProbeError.message("App PID changed")
        }
    }
    func restore() throws {
        if ownsPose {
            try service.handoff(device)
            ownsPose = false
        }
    }
    do {
        try peer.send(ProbeReply.ok)
        while true {
            let request = try peer.receive(ProbeRequest.self, timeout: 120)
            try verify()
            switch request {
            case .bind:
                throw ProbeError.message("Already bound")
            case let .pose(p):
                let pose = try HeadPose.make(x: p.x, y: p.y, z: p.z, yawDegrees: p.yaw, pitchDegrees: p.pitch, rollDegrees: p.roll)
                ownsPose = true
                try service.setHeadPose(pose, for: device)
                try verify()
                try peer.send(ProbeReply.ok)
            case .screenshot:
                try service.screenshot(screenshot.path, from: device)
                try verify()
                try peer.send(ProbeReply.png(Data(contentsOf: screenshot)))
            case .handoff:
                try restore()
                try verify()
                try peer.send(ProbeReply.ok)
            case .finish:
                try restore()
                try peer.send(ProbeReply.ok)
                print("FINISHED")
                return
            }
        }
    } catch {
        let original = error
        do { try restore() }
        catch {
            throw ProbeError.message("\(original); camera recovery failed: \(error)")
        }
        try? peer.send(ProbeReply.failure(String(describing: original)))
        throw original
    }
}

do { try run() }
catch {
    FileHandle.standardError.write(Data("Probe failed: \(error)\n".utf8))
    exit(1)
}
