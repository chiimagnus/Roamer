import CryptoKit
import Foundation

package struct SimulatorDevice: Sendable {
    package let udid: String
    package let dataPath: String
    package let deviceSetPath: String?
    let canonicalDataPath: String
    let bootIdentifier: String
    let stateKey: String

    init(udid: String, dataPath: String, deviceSetPath: String? = nil) throws {
        self.udid = udid
        self.dataPath = dataPath
        self.deviceSetPath = deviceSetPath
        canonicalDataPath = URL(fileURLWithPath: dataPath).resolvingSymlinksInPath().standardizedFileURL.path
        bootIdentifier = try Self.readBootIdentifier(dataPath: dataPath)

        // Preserve default-set state. Custom identities follow the actual
        // canonical data directory, not the caller's spelling of a device set.
        let standard = URL(fileURLWithPath: SimulatorService.defaultDeviceSetPath)
            .appendingPathComponent(udid).appendingPathComponent("data")
            .resolvingSymlinksInPath().standardizedFileURL.path
        if canonicalDataPath == standard {
            stateKey = udid
        } else {
            let digest = SHA256.hash(data: Data(canonicalDataPath.utf8))
            stateKey = "\(udid)-\(digest.map { String(format: "%02x", $0) }.joined())"
        }
    }

    func simctlArguments(_ command: String, _ arguments: [String] = []) -> [String] {
        SimulatorService.simctlArguments([command, udid] + arguments, deviceSetPath: deviceSetPath)
    }

    func runSimctl(_ command: String, _ arguments: [String] = [], deadline: DispatchTime? = nil) throws -> ProcessResult {
        try verifyBoot()
        let result = try ProcessRunner.run("/usr/bin/xcrun", simctlArguments(command, arguments), deadline: deadline)
        try verifyBoot()
        return result
    }

    package func verifyBoot() throws {
        guard try Self.readBootIdentifier(dataPath: dataPath) == bootIdentifier else {
            throw RoamerError.message("AVP Simulator boot changed; refresh the device and screenshot.")
        }
    }

    static func readBootIdentifier(dataPath: String) throws -> String {
        let bootstrapPath = URL(fileURLWithPath: dataPath)
            .appendingPathComponent("var/run/launchd_bootstrap.plist").path
        let attributes = try FileManager.default.attributesOfItem(atPath: bootstrapPath)
        guard let inode = attributes[.systemFileNumber] as? NSNumber,
              let creationDate = attributes[.creationDate] as? Date else {
            throw RoamerError.message("AVP Simulator boot identifier is incomplete")
        }
        return "\(inode.uint64Value):\(creationDate.timeIntervalSince1970)"
    }

    package var defaultScreenshotPath: String {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("roamer-\(stateKey).png").path
    }
}

package struct DisplayGeometry: Sendable, Equatable {
    package let width: Double
    package let height: Double
}

struct SimulatorInventory: Decodable {
    private struct Entry: Decodable {
        let udid: String
        let dataPath: String
        let deviceTypeIdentifier: String
        let name: String
        let state: String
        let isAvailable: Bool
    }

    struct Device: Encodable {
        let udid: String
        let name: String
        let runtime: String
        let state: String
        let isAvailable: Bool
        let isSupported: Bool
    }

    private let devices: [String: [Entry]]

    private var avpEntries: [(runtime: String, entry: Entry)] {
        devices.flatMap { runtime, entries in
            entries.filter {
                $0.deviceTypeIdentifier.hasPrefix("com.apple.CoreSimulator.SimDeviceType.Apple-Vision-Pro")
            }.map { (runtime, $0) }
        }.sorted { ($0.runtime, $0.entry.name, $0.entry.udid) < ($1.runtime, $1.entry.name, $1.entry.udid) }
    }

    private static func supports(_ runtime: String) -> Bool {
        let prefix = "com.apple.CoreSimulator.SimRuntime.xrOS-"
        guard runtime.hasPrefix(prefix),
              let major = Int(runtime.dropFirst(prefix.count).split(separator: "-").first ?? "") else { return false }
        return major >= 27
    }

    var listedDevices: [Device] {
        avpEntries.map { runtime, entry in
            Device(udid: entry.udid, name: entry.name, runtime: runtime, state: entry.state,
                   isAvailable: entry.isAvailable, isSupported: Self.supports(runtime))
        }
    }

    func select(udid: UUID?) throws -> (udid: String, dataPath: String) {
        let entries = avpEntries
        let candidates = entries.filter { runtime, entry in
            entry.state == "Booted" && entry.isAvailable && Self.supports(runtime)
        }
        let matches = candidates.filter { _, entry in
            udid == nil || UUID(uuidString: entry.udid) == udid
        }
        guard matches.count == 1, let entry = matches.first?.entry else {
            if let udid {
                let details = entries.filter { UUID(uuidString: $0.entry.udid) == udid }
                    .map { "\($0.entry.name): \($0.entry.state), \($0.runtime), available=\($0.entry.isAvailable)" }
                    .joined(separator: "; ")
                throw RoamerError.message("Cannot bind exactly one booted, supported AVP Simulator for --device \(udid.uuidString). \(details.isEmpty ? "Device not found in this set." : details)")
            }
            if matches.isEmpty {
                throw RoamerError.message("没有已启动且受支持的 Apple Vision Pro Simulator。Run roamer devices to inspect the device set.")
            }
            let ids = matches.map { "\($0.entry.name) (\($0.entry.udid))" }.joined(separator: ", ")
            throw RoamerError.message("Multiple booted Apple Vision Pro Simulators: \(ids). Specify --device <udid>.")
        }
        guard let id = UUID(uuidString: entry.udid) else {
            throw RoamerError.message("Simulator inventory returned an invalid UDID")
        }
        return (id.uuidString, entry.dataPath)
    }
}

package struct SimulatorService: Sendable {
    private let xcrun = "/usr/bin/xcrun"
    private let stateStore: SimulatorStateStore
    private let selectedUDID: UUID?
    private let deviceSetPath: String?

    static var defaultDeviceSetPath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Developer/CoreSimulator/Devices")
            .resolvingSymlinksInPath().standardizedFileURL.path
    }

    package init(udid: UUID? = nil, deviceSetPath: String? = nil) {
        self.init(stateStore: SimulatorStateStore(), udid: udid, deviceSetPath: deviceSetPath)
    }

    init(stateStore: SimulatorStateStore, udid: UUID? = nil, deviceSetPath: String? = nil) {
        self.stateStore = stateStore
        self.selectedUDID = udid
        self.deviceSetPath = deviceSetPath.map {
            URL(fileURLWithPath: $0, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL.path
        }
    }

    static func simctlArguments(_ arguments: [String], deviceSetPath: String?) -> [String] {
        ["simctl"] + (deviceSetPath.map { ["--set", $0] } ?? []) + arguments
    }

    private func inventory(deadline: DispatchTime? = nil) throws -> SimulatorInventory {
        let result = try ProcessRunner.run(
            xcrun, Self.simctlArguments(["list", "devices", "-j"], deviceSetPath: deviceSetPath),
            deadline: deadline
        )
        do {
            return try JSONDecoder().decode(SimulatorInventory.self, from: Data(result.stdout.utf8))
        } catch {
            throw RoamerError.message("无法解析 simctl device 列表：\(error)")
        }
    }

    package func devicesJSON() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return String(decoding: try encoder.encode(inventory().listedDevices), as: UTF8.self)
    }

    package func bootedAVP(deadline: DispatchTime? = nil) throws -> SimulatorDevice {
        let selected = try inventory(deadline: deadline).select(udid: selectedUDID)
        return try SimulatorDevice(udid: selected.udid, dataPath: selected.dataPath, deviceSetPath: deviceSetPath)
    }

    package func keyboardInputMode(
        for device: SimulatorDevice
    ) throws -> SimulatorKeyboardInputMode {
        let output = try device.runSimctl("spawn", ["defaults", "export", "com.apple.keyboard.preferences", "-"]).stdout
        return try SimulatorKeyboardInputMode.decode(from: Data(output.utf8))
    }

    package func displayGeometry(for device: SimulatorDevice) throws -> DisplayGeometry {
        let output = try device.runSimctl("io", ["enumerate"]).stdout

        var width: Double?
        var height: Double?

        for rawLine in output.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Default width: ") {
                width = Double(line.dropFirst("Default width: ".count))
            } else if line.hasPrefix("Default height: ") {
                height = Double(line.dropFirst("Default height: ".count))
            }
        }

        guard let width, let height, width > 0, height > 0 else {
            throw RoamerError.message("无法读取 AVP Simulator display 尺寸。")
        }

        return DisplayGeometry(width: width, height: height)
    }

    package func launch(_ bundleID: String, on device: SimulatorDevice) throws -> String {
        try device.runSimctl("launch", [bundleID]).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    package func terminate(_ bundleID: String, on device: SimulatorDevice) throws {
        _ = try device.runSimctl("terminate", [bundleID])
    }

    package func runningPID(
        _ bundleID: String,
        on device: SimulatorDevice,
        deadline: DispatchTime? = nil
    ) throws -> Int32 {
        let output = try device.runSimctl("spawn", ["launchctl", "list"], deadline: deadline).stdout
        return try Self.runningPID(bundleID, in: output)
    }

    static func runningPID(_ bundleID: String, in jobs: String) throws -> Int32 {
        guard !bundleID.isEmpty, bundleID.utf8.allSatisfy({ byte in
            (65...90).contains(byte) || (97...122).contains(byte)
                || (48...57).contains(byte) || byte == 45 || byte == 46
        }) else {
            throw RoamerError.message("无效 bundle ID：\(bundleID)")
        }
        let prefix = "UIKitApplication:\(bundleID)["
        let matches = jobs.split(separator: "\n").compactMap { line -> Int32? in
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count == 3, fields[2].hasPrefix(prefix),
                  let pid = Int32(fields[0]), pid > 0 else { return nil }
            return pid
        }
        guard matches.count == 1, let pid = matches.first else {
            throw RoamerError.message("无法唯一绑定正在运行的 UIKit App：\(bundleID)（\(matches.count) 个进程）")
        }
        return pid
    }

    package func reboot(_ device: SimulatorDevice) throws {
        try stateStore.withInputLock(udid: device.stateKey) {
            try device.verifyBoot()
            _ = try ProcessRunner.run(xcrun, device.simctlArguments("shutdown"))
            _ = try ProcessRunner.run(xcrun, device.simctlArguments("boot"))
            _ = try ProcessRunner.run(xcrun, device.simctlArguments("bootstatus", ["-b"]))
            guard try SimulatorDevice.readBootIdentifier(dataPath: device.dataPath) != device.bootIdentifier else {
                throw RoamerError.message("Simulator reboot did not establish a new boot")
            }
            try stateStore.clearHeadPose(udid: device.stateKey)
        }
    }

    package func withInputLock<T>(for device: SimulatorDevice, _ operation: () throws -> T) throws -> T {
        try stateStore.withInputLock(udid: device.stateKey) {
            try device.verifyBoot()
            let result = try operation()
            try device.verifyBoot()
            return result
        }
    }

    package func withTestRunLock<T>(for device: SimulatorDevice, _ operation: () throws -> T) throws -> T {
        try stateStore.withTestRunLock(udid: device.stateKey) {
            try device.verifyBoot()
            let result = try operation()
            try device.verifyBoot()
            return result
        }
    }

    package func headPose(for device: SimulatorDevice) throws -> HeadPose {
        let nativePose = try nativeHeadPose(for: device)
        return try stateStore.loadHeadPose(udid: device.stateKey, bootIdentifier: device.bootIdentifier, nativePose: nativePose)
    }

    package func setHeadPose(_ pose: HeadPose, for device: SimulatorDevice) throws {
        try applyHeadPose(pose, for: device)
    }

    /// Restore the last pose published by Device Hub, without changing its
    /// state, the host pointer, or the native gaze indicator's visibility.
    package func handoff(_ device: SimulatorDevice) throws {
        try applyHeadPose(nil, for: device)
    }

    private func applyHeadPose(_ requestedPose: HeadPose?, for device: SimulatorDevice) throws {
        try withInputLock(for: device) {
            _ = try applyHeadPoseUnderLock(requestedPose, for: device, showNativeIndicator: requestedPose != nil)
        }
    }

    /// Shared pose transaction. The caller must already own the device input lock.
    @discardableResult
    private func applyHeadPoseUnderLock(
        _ requestedPose: HeadPose?,
        for device: SimulatorDevice,
        showNativeIndicator: Bool,
        beforeDelivery: () -> Void = {}
    ) throws -> HeadPose {
        let runtime = try PrivateRuntime()
        let bound = try runtime.resolveDevice(device)
        let nativePose = try runtime.nativeHeadPose(device: bound)
        let input = try SimulatorHIDController(device: device)
        try device.verifyBoot()
        // A failed HID completion can still have delivered its event.
        try stateStore.markHeadPoseUncertain(udid: device.stateKey, bootIdentifier: device.bootIdentifier)
        beforeDelivery()
        try input.setHeadPose(requestedPose ?? nativePose, showNativeIndicator: showNativeIndicator)
        try device.verifyBoot()
        guard try runtime.nativeHeadPose(device: bound) == nativePose else {
            throw RoamerError.message("Native camera moved during the pose operation; input state is uncertain. Run roamer handoff when native camera control is idle.")
        }
        try device.verifyBoot()
        if let requestedPose {
            try stateStore.saveHeadPose(requestedPose, nativePose: nativePose, udid: device.stateKey, bootIdentifier: device.bootIdentifier)
        } else {
            try stateStore.clearHeadPose(udid: device.stateKey)
        }
        return nativePose
    }

    /// A test owns the same device lock as CLI input for its entire camera scope.
    /// Do not take over a pre-existing or uncertain override.
    package func withCameraSession<T>(
        for device: SimulatorDevice,
        bundleID: String,
        _ operation: (CameraSession) throws -> T
    ) throws -> T {
        try withInputLock(for: device) {
            let nativePose = try nativeHeadPose(for: device)
            guard try stateStore.activeHeadPose(
                udid: device.stateKey, bootIdentifier: device.bootIdentifier, nativePose: nativePose
            ) == nil else {
                throw RoamerError.message("An existing camera override owns this Simulator; handoff explicitly before starting a test session.")
            }
            let pid = try runningPID(bundleID, on: device, deadline: .now() + 10)
            let session = CameraSession(service: self, device: device, bundleID: bundleID, pid: pid)
            let result = Result {
                let value = try operation(session)
                try session.verify()
                return value
            }
            do { try session.close() }
            catch {
                if case let .failure(original) = result {
                    throw RoamerError.message("\(original); camera recovery failed: \(error)")
                }
                throw error
            }
            return try result.get()
        }
    }

    package final class CameraSession {
        private let service: SimulatorService
        private let device: SimulatorDevice
        private let bundleID: String
        package let pid: Int32
        private var ownsPose = false
        private var nativeReference: HeadPose?
        private var closed = false

        fileprivate init(service: SimulatorService, device: SimulatorDevice, bundleID: String, pid: Int32) {
            self.service = service
            self.device = device
            self.bundleID = bundleID
            self.pid = pid
        }

        fileprivate func verify() throws {
            guard !closed else { throw RoamerError.message("Camera session is closed") }
            try device.verifyBoot()
            guard try service.runningPID(bundleID, on: device, deadline: .now() + 10) == pid else {
                throw RoamerError.message("App PID changed during camera session")
            }
        }

        private func verifyPose() throws {
            if let nativeReference, try service.nativeHeadPose(for: device) != nativeReference {
                throw RoamerError.message("Native camera moved during the test; the override is no longer valid")
            }
        }

        package func verifyViewpoint() throws {
            try verify()
            try verifyPose()
        }

        package func setHeadPose(_ pose: HeadPose) throws {
            try verify()
            try verifyPose()
            nativeReference = try service.applyHeadPoseUnderLock(
                pose, for: device, showNativeIndicator: false
            ) {
                ownsPose = true
            }
            try verify()
        }

        package func screenshot(_ path: String) throws {
            try verify()
            try verifyPose()
            try service.screenshot(path, from: device, deadline: .now() + 20)
            try verify()
            try verifyPose()
        }

        package func handoff() throws {
            try verify()
            try restore()
            try verify()
        }

        private func restore() throws {
            guard ownsPose else { return }
            // Camera is device-global. Recover even if the original App exited,
            // but never deliver into a replacement boot.
            try device.verifyBoot()
            try service.applyHeadPoseUnderLock(nil, for: device, showNativeIndicator: false)
            ownsPose = false
            nativeReference = nil
        }

        fileprivate func close() throws {
            defer { closed = true }
            try restore()
        }
    }

    package func nativeHeadPose(for device: SimulatorDevice) throws -> HeadPose {
        let runtime = try PrivateRuntime()
        let pose = try runtime.nativeHeadPose(device: runtime.resolveDevice(device))
        try device.verifyBoot()
        return pose
    }

    package func screenshot(_ path: String, from device: SimulatorDevice, deadline: DispatchTime? = nil) throws {
        _ = try device.runSimctl("io", ["screenshot", path], deadline: deadline)
    }
}
