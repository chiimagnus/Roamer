import Foundation

/// Absolute simulated observer position (meters) and yaw(Y), pitch(X), roll(Z) in degrees.
public struct RoamerPose: Codable, Sendable, Equatable {
    public let x: Double
    public let y: Double
    public let z: Double
    public let yawDegrees: Double
    public let pitchDegrees: Double
    public let rollDegrees: Double

    public init(x: Double, y: Double, z: Double, yawDegrees: Double, pitchDegrees: Double, rollDegrees: Double = 0) {
        self.x = x
        self.y = y
        self.z = z
        self.yawDegrees = yawDegrees
        self.pitchDegrees = pitchDegrees
        self.rollDegrees = rollDegrees
    }
}

public struct RoamerSessionIdentity: Codable, Sendable, Equatable {
    public let deviceUDID: UUID
    public let bundleID: String
    public let pid: Int32

    package init(deviceUDID: UUID, bundleID: String, pid: Int32) {
        self.deviceUDID = deviceUDID
        self.bundleID = bundleID
        self.pid = pid
    }
}

public enum RoamerAutomationError: Error, Sendable, CustomStringConvertible {
    case configuration(String)
    case transport(String)
    case protocolViolation(String)
    case remote(String)
    case recovery(original: String, cleanup: String)

    public var description: String {
        switch self {
        case let .configuration(message): "Roamer configuration: \(message)"
        case let .transport(message): "Roamer transport: \(message)"
        case let .protocolViolation(message): "Roamer protocol: \(message)"
        case let .remote(message): "Roamer host: \(message)"
        case let .recovery(original, cleanup): "\(original); Roamer cleanup not acknowledged: \(cleanup)"
        }
    }
}

/// A serial, scoped connection to the matching macOS Roamer host.
/// Link only into the test target. Not a production application dependency.
public final class RoamerSession {
    public let identity: RoamerSessionIdentity
    private var socket: SessionSocket?

    private init(socket: SessionSocket, identity: RoamerSessionIdentity) {
        self.socket = socket
        self.identity = identity
    }

    /// The test runner receives ROAMER_SESSION_SOCKET from its host launcher.
    /// Requires the Simulator's actual UDID and shared data directory.
    /// On body failure, normal completion still attempts camera recovery.
    /// On transport loss, the host owns recovery; inspect its exit status.
    public static func withSession<T>(
        appBundleID: String,
        _ operation: (RoamerSession) throws -> T
    ) throws -> T {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["ROAMER_SESSION_SOCKET"], !path.isEmpty else {
            throw RoamerAutomationError.configuration("Run the test using roamer test (or an explicitly configured test-session host).")
        }
        guard let rawUDID = environment["SIMULATOR_UDID"], let udid = UUID(uuidString: rawUDID),
              let dataPath = environment["SIMULATOR_SHARED_RESOURCES_DIRECTORY"], !dataPath.isEmpty,
              !appBundleID.isEmpty else {
            throw RoamerAutomationError.configuration("Run in the intended Simulator with its actual device environment and App bundle ID.")
        }
        return try withSession(socketPath: path, device: udid, dataPath: dataPath, appBundleID: appBundleID, operation)
    }

    package static func withSession<T>(
        socketPath: String, device: UUID, dataPath: String, appBundleID: String,
        _ operation: (RoamerSession) throws -> T
    ) throws -> T {
        let session = try connect(socketPath: socketPath, device: device, dataPath: dataPath, appBundleID: appBundleID)
        let result = Result { try operation(session) }
        if case .failure = result, session.socket == nil { return try result.get() }
        do { try session.finish() }
        catch {
            if case let .failure(original) = result {
                throw RoamerAutomationError.recovery(original: String(describing: original), cleanup: String(describing: error))
            }
            throw error
        }
        try Task.checkCancellation()
        return try result.get()
    }

    private static func connect(
        socketPath: String, device: UUID, dataPath: String, appBundleID: String
    ) throws -> RoamerSession {
        let deadline = DispatchTime.now() + .seconds(60)
        let socket = try SessionSocket.connect(path: socketPath, deadline: deadline, check: Task.checkCancellation)
        try socket.send(.bind(version: SessionWire.version, device: device, dataPath: dataPath, bundleID: appBundleID),
                        deadline: deadline, check: Task.checkCancellation)
        let reply = try socket.receiveReply(deadline: deadline, check: Task.checkCancellation)
        if case let .failure(message) = reply { throw RoamerAutomationError.remote(message) }
        guard case let .bound(identity) = reply, identity.deviceUDID == device, identity.bundleID == appBundleID else {
            throw RoamerAutomationError.protocolViolation("Host did not bind the requested test instance")
        }
        return RoamerSession(socket: socket, identity: identity)
    }

    /// Completion acknowledges HID delivery and the native-reference check.
    /// It is not an assertion that the next rendered frame shows the requested view.
    public func setHeadPose(_ pose: RoamerPose) throws {
        try complete(.pose(pose), check: Task.checkCancellation)
    }

    /// Capture the actual entire Simulator display as original PNG bytes.
    /// The caller verifies the intended content before accepting the evidence.
    public func captureScreenshot() throws -> Data {
        try exchange(.screenshot, check: Task.checkCancellation) { socket, reply, deadline in
            guard case .png = reply else { throw RoamerAutomationError.protocolViolation("Expected PNG") }
            return try socket.receivePayload(deadline: deadline, check: Task.checkCancellation)
        }
    }

    /// Deliver a native gesture or keyboard input. Verify the actual App result
    /// through XCTest or observation, not the acknowledgement alone.
    public func perform(_ input: RoamerInput) throws {
        try complete(.input(input), timeoutSeconds: 180, check: Task.checkCancellation)
    }

    public func waitForAccessibility(timeoutSeconds: Double = 30) throws {
        guard timeoutSeconds.isFinite, (0.1...300).contains(timeoutSeconds) else {
            throw RoamerAutomationError.configuration("AX timeout must be 0.1...300 seconds")
        }
        try complete(.waitForAccessibility(timeoutSeconds: timeoutSeconds),
                     timeoutSeconds: Int(ceil(timeoutSeconds)) + 30, check: Task.checkCancellation)
    }

    /// Native Accessibility Press on a current node of this bound App PID.
    public func press(nodeID: String) throws {
        try complete(.press(nodeID: nodeID), check: Task.checkCancellation)
    }

    /// Screenshot plus native AX, with separate capture times and explicit status.
    public func observe() throws -> RoamerCapture {
        try capture(.observe, timeoutSeconds: 90)
    }

    /// Native scene geometry. May briefly pause the target using an owned
    /// debugger. Not permitted during an active recording.
    public func captureScene() throws -> RoamerCapture {
        try capture(.scene, timeoutSeconds: 180)
    }

    private func capture(_ request: SessionRequest, timeoutSeconds: Int) throws -> RoamerCapture {
        try exchange(request, timeoutSeconds: timeoutSeconds, check: Task.checkCancellation) { socket, reply, deadline in
            guard case let .captured(name) = reply else {
                throw RoamerAutomationError.protocolViolation("Expected capture receipt")
            }
            let manifest = try socket.receivePayload(deadline: deadline, check: Task.checkCancellation)
            let png = try socket.receivePayload(deadline: deadline, check: Task.checkCancellation)
            return RoamerCapture(directoryName: name, manifestData: manifest, screenshotPNG: png)
        }
    }

    /// Start one bounded native A/V recording; returns only after the encoder,
    /// framebuffer and first actual PCM sample are ready. XCTest can continue
    /// interacting with the App while the host records. The host must have an
    /// explicit recording artifact directory.
    public func startRecording(durationSeconds: Double, options: RoamerRecordingOptions = .init()) throws {
        try complete(.startRecording(durationSeconds: durationSeconds, options: options),
                     timeoutSeconds: 105, check: Task.checkCancellation)
    }

    /// Collect the recording after its requested PCM duration.
    public func waitForRecording(timeoutSeconds: Int = 300) throws -> RoamerRecordingReceipt {
        try endRecording(early: false, timeoutSeconds: timeoutSeconds)
    }

    /// Request normal completion at the actual captured sample boundary.
    public func finishRecording(timeoutSeconds: Int = 60) throws -> RoamerRecordingReceipt {
        try endRecording(early: true, timeoutSeconds: timeoutSeconds)
    }

    private func endRecording(early: Bool, timeoutSeconds: Int) throws -> RoamerRecordingReceipt {
        guard (1...SessionWire.recordingWaitLimitSeconds).contains(timeoutSeconds) else {
            throw RoamerAutomationError.configuration("Recording wait timeout must be 1...3600 seconds")
        }
        return try exchange(.endRecording(early: early, timeoutSeconds: timeoutSeconds),
                            timeoutSeconds: timeoutSeconds + 75, check: Task.checkCancellation) { _, reply, _ in
            guard case let .recorded(receipt) = reply else {
                throw RoamerAutomationError.protocolViolation("Expected completed recording")
            }
            return receipt
        }
    }

    /// Explicitly restore native camera control. The test still owns the Roamer
    /// input lease until the enclosing withSession scope exits.
    public func handoff() throws {
        try complete(.handoff, check: Task.checkCancellation)
    }

    private func finish() throws {
        defer { socket = nil }
        // Cleanup must run even when the caller's Swift task is cancelled.
        try complete(.finish, timeoutSeconds: 90, check: {})
    }

    private func complete(_ request: SessionRequest, timeoutSeconds: Int = 60, check: () throws -> Void) throws {
        try exchange(request, timeoutSeconds: timeoutSeconds, check: check) { _, reply, _ in
            guard case .ok = reply else { throw RoamerAutomationError.protocolViolation("Expected completion") }
        }
    }

    private func exchange<T>(
        _ request: SessionRequest, timeoutSeconds: Int = 60, check: () throws -> Void,
        _ decode: (SessionSocket, SessionReply, DispatchTime) throws -> T
    ) throws -> T {
        guard let socket else { throw RoamerAutomationError.protocolViolation("Session is closed; do not replay uncertain input") }
        let deadline = DispatchTime.now() + .seconds(timeoutSeconds)
        do {
            try socket.send(request, deadline: deadline, check: check)
            let reply = try socket.receiveReply(deadline: deadline, check: check)
            if case let .failure(message) = reply { throw RoamerAutomationError.remote(message) }
            return try decode(socket, reply, deadline)
        } catch {
            // A partially transmitted request cannot be retried safely. Close
            // the stream so the host recovers instead of accepting new input.
            self.socket = nil
            throw error
        }
    }
}
