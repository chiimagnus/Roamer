import Foundation
import RoamerAutomation
import RoamerCore
import Synchronization

/// Owns exactly one shared Core recorder. The host loop stays synchronous,
/// while Core's existing media queues and async finalization run independently.
final class AutomationRecording {
    private enum State: Sendable {
        case preparing
        case ready
        case finished(Result<RoamerRecordingReceipt, Error>)
    }

    private final class Completion: Sendable {
        let state = Mutex<State>(.preparing)
        let changed = DispatchSemaphore(value: 0)
    }

    private let recording: SimulatorRecording
    private let completion = Completion()
    private let task: Task<Void, Never>

    init(device: SimulatorDevice, root: URL, durationSeconds: Double, options: RoamerRecordingOptions) throws {
        try SimulatorRecording.validateDuration(durationSeconds)
        let validated = try SimulatorRecordingOptions(
            native: options.native,
            maximumWidth: options.maximumWidth, maximumHeight: options.maximumHeight,
            framesPerSecond: options.framesPerSecond, averageBitRate: options.averageBitRate,
            codec: options.codec == .hevc ? .hevc : .h264, keepRaw: options.keepRaw
        )
        let name = UUID().uuidString
        let directory = try NewOutputDirectory.create(path: root.appendingPathComponent(name).path)
        let recorder = try SimulatorRecording(device: device, requestedDurationSeconds: durationSeconds,
                                              outputDirectory: directory, options: validated)
        recording = recorder
        let completion = self.completion
        task = Task.detached(priority: .userInitiated) {
            let result: Result<RoamerRecordingReceipt, Error>
            do {
                let manifest = try await recorder.run {
                    completion.state.withLock { $0 = .ready }
                    completion.changed.signal()
                }
                guard let movie = manifest.finalRecordingFile, let duration = manifest.finalDurationSeconds else {
                    throw RoamerAutomationError.protocolViolation("Completed recording has no final media")
                }
                result = .success(.init(directoryName: name, movieFile: movie, durationSeconds: duration,
                                        manifestData: try Data(contentsOf: URL(fileURLWithPath: recorder.manifestPath))))
            } catch {
                result = .failure(error)
            }
            completion.state.withLock { $0 = .finished(result) }
            completion.changed.signal()
        }
    }

    func waitUntilReady(check: () throws -> Void) throws {
        let deadline = DispatchTime.now() + .seconds(30)
        while true {
            try check()
            switch completion.state.withLock({ $0 }) {
            case .preparing: try waitForChange(until: deadline)
            case .ready: return
            case let .finished(result):
                _ = try result.get()
                return
            }
        }
    }

    func finish(early: Bool, timeoutSeconds: Int, check: () throws -> Void) throws -> RoamerRecordingReceipt {
        if early { recording.requestCompletion() }
        return try result(until: .now() + .seconds(timeoutSeconds), check: check).get()
    }

    /// A cancellation normally produces a failed manifest, not a successful
    /// recording. Return the actual terminal error to retain cleanup evidence.
    func cancelAndWait() throws -> Result<RoamerRecordingReceipt, Error> {
        task.cancel()
        recording.requestInterruption()
        return try result(until: .now() + .seconds(60), check: {})
    }

    private func result(until deadline: DispatchTime, check: () throws -> Void) throws -> Result<RoamerRecordingReceipt, Error> {
        while true {
            try check()
            if case let .finished(result) = completion.state.withLock({ $0 }) { return result }
            try waitForChange(until: deadline)
        }
    }

    private func waitForChange(until deadline: DispatchTime) throws {
        guard DispatchTime.now() < deadline else {
            throw RoamerAutomationError.transport("Recording deadline exceeded; inspect host receipts")
        }
        _ = completion.changed.wait(timeout: min(deadline, .now() + .milliseconds(100)))
    }
}
