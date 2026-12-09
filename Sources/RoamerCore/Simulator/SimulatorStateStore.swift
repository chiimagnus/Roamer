import Darwin
import Foundation

private struct StoredSimulatorState: Codable {
    let bootIdentifier: String
    // A pending delivery has neither field. Legacy caches have only headPose;
    // neither case is safe to use as a confirmed override.
    let headPose: HeadPose?
    let nativePoseAtOverride: HeadPose?
}

struct SimulatorStateStore: Sendable {
    private let rootURL: URL

    init(rootURL: URL? = nil) {
        self.rootURL = rootURL ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(
                "Library/Application Support/Roamer/SimulatorState",
                isDirectory: true
            )
    }

    func loadHeadPose(udid: String, bootIdentifier: String, nativePose: HeadPose) throws -> HeadPose {
        try activeHeadPose(udid: udid, bootIdentifier: bootIdentifier, nativePose: nativePose) ?? nativePose
    }

    /// Ownership is distinct from pose equality: an override may have exactly
    /// the same transform as the native camera.
    func activeHeadPose(udid: String, bootIdentifier: String, nativePose: HeadPose) throws -> HeadPose? {
        let url = stateURL(for: udid)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }

        let data = try Data(contentsOf: url)
        let state = try JSONDecoder().decode(StoredSimulatorState.self, from: data)
        guard state.bootIdentifier == bootIdentifier else {
            try clearHeadPose(udid: udid)
            return nil
        }
        guard let reference = state.nativePoseAtOverride, let override = state.headPose else {
            throw RoamerError.message("Stored pose is uncertain or has no native reference. Run roamer handoff to restore native camera control, or explicitly set a new pose.")
        }
        // A newly published native camera pose takes precedence. Discard the
        // old override so returning to an earlier camera angle cannot revive it.
        guard reference == nativePose else {
            try clearHeadPose(udid: udid)
            return nil
        }
        return override
    }

    func saveHeadPose(
        _ headPose: HeadPose,
        nativePose: HeadPose,
        udid: String,
        bootIdentifier: String
    ) throws {
        try write(StoredSimulatorState(
            bootIdentifier: bootIdentifier,
            headPose: headPose,
            nativePoseAtOverride: nativePose
        ), udid: udid)
    }

    func markHeadPoseUncertain(udid: String, bootIdentifier: String) throws {
        try write(StoredSimulatorState(
            bootIdentifier: bootIdentifier, headPose: nil, nativePoseAtOverride: nil
        ), udid: udid)
    }

    private func write(_ state: StoredSimulatorState, udid: String) throws {
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(state)
        try data.write(to: stateURL(for: udid), options: .atomic)
    }


    func clearHeadPose(udid: String) throws {
        let url = stateURL(for: udid)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    /// All Roamer HID writers share a per-device lock. The OS releases it
    /// when the command exits; never unlink a lock file while another writer
    /// could hold its descriptor.
    func withInputLock<T>(udid: String, _ operation: () throws -> T) throws -> T {
        try withLock(udid: udid, kind: "input", conflict: "Another Roamer input command owns this Simulator", operation)
    }

    func withTestRunLock<T>(udid: String, _ operation: () throws -> T) throws -> T {
        try withLock(udid: udid, kind: "test-run", conflict: "Another Roamer test run owns this Simulator", operation)
    }

    private func withLock<T>(udid: String, kind: String, conflict: String, _ operation: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        let lockURL = rootURL.appendingPathComponent("\(udid).\(kind).lock")
        let descriptor = open(lockURL.path, O_RDWR | O_CREAT | O_CLOEXEC, mode_t(S_IRUSR | S_IWUSR))
        guard descriptor >= 0 else {
            throw RoamerError.message("Cannot open Simulator \(kind) lock: \(String(cString: strerror(errno)))")
        }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            if errno == EWOULDBLOCK {
                throw RoamerError.message(conflict)
            }
            throw RoamerError.message("Cannot acquire Simulator \(kind) lock: \(String(cString: strerror(errno)))")
        }
        return try operation()
    }

    private func stateURL(for udid: String) -> URL {
        rootURL.appendingPathComponent("\(udid).json", isDirectory: false)
    }
}
