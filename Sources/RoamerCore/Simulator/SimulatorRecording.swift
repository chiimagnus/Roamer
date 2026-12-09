import CoreAudio
import CoreMedia
import Darwin
import Foundation

package final class SimulatorRecording: @unchecked Sendable {
    enum State: String, Codable, Sendable {
        case preparing, recording, finalizing, completed, failed
    }

    enum CompletionReason: String, Codable, Sendable {
        case durationReached, requestedCompletion
    }

    private enum Phase { case preparing, capturing, finishing, finished }

    package struct Manifest: Codable, Equatable, Sendable {
        let schemaVersion: Int
        let state: State
        let deviceUDID: String
        let requestedDurationSeconds: Double
        let recordingProcessPID: Int32
        let options: SimulatorRecordingOptions
        let sourceFramebuffer: SimulatorFramebufferRuntime.Format?
        let targetFramesPerSecond: Int?
        let targetVideoBitRate: Int?
        let audioManifestFile: String?
        let rawAudioFile: String?
        package let finalRecordingFile: String?
        let partialRecordingFile: String?
        let finalVideo: SimulatorRecordedMedia.VideoInfo?
        let finalRecordingBytes: Int?
        package let finalDurationSeconds: Double?
        let audioFirstSampleHostTime: UInt64?
        let audioFirstSampleHostTimeNanos: UInt64?
        let statistics: SimulatorLiveMovie.Statistics?
        let completionReason: CompletionReason?
        let startedAt: Date
        let finishedAt: Date?
        let failure: String?
    }

    private let device: SimulatorDevice
    private let requestedDurationSeconds: Double
    private let options: SimulatorRecordingOptions
    private let directory: URL
    private let startedAt = Date()
    private let lock = NSLock()

    private var phase = Phase.preparing
    private var interrupted = false
    private var captureFailure: String?
    private var audioCapture: SimulatorAudioCapture?
    private var movie: SimulatorLiveMovie?

    // State below is owned by run(), not by the signal queue.
    private var source: SimulatorFramebufferRuntime.Format?
    private var targetFPS: Int?
    private var targetBitRate: Int?
    private var audioReady: SimulatorAudioCapture.Ready?
    private var statistics: SimulatorLiveMovie.Statistics?
    private var finalInfo: SimulatorRecordedMedia.MediaInfo?
    private var completionReason: CompletionReason?

    package init(device: SimulatorDevice, requestedDurationSeconds: Double,
         outputDirectory: URL, options: SimulatorRecordingOptions) throws {
        try Self.validateDuration(requestedDurationSeconds)
        self.device = device
        self.requestedDurationSeconds = requestedDurationSeconds
        directory = outputDirectory
        self.options = options
    }

    package var manifestPath: String { directory.appendingPathComponent("recording.json").path }

    private var partialURL: URL { directory.appendingPathComponent("recording.partial.mov") }
    private var finalURL: URL { directory.appendingPathComponent("recording.mov") }

    package static func validateDuration(_ seconds: Double) throws {
        guard seconds.isFinite, seconds >= 0.000_000_001,
              seconds < Double(Int64.max) / 1_000_000_000 else {
            throw RoamerError.message("duration-sec 超出可表示的录制时间范围")
        }
    }

    package func run(onReady: @Sendable () -> Void = {}) async throws -> Manifest {
        try await withTaskCancellationHandler {
            try await capture(onReady: onReady)
        } onCancel: {
            requestInterruption()
        }
    }

    private func capture(onReady: @Sendable () -> Void) async throws -> Manifest {
        _ = try write(state: .preparing)
        do {
            try checkInterruption()
            let framebuffer = try SimulatorFramebufferRuntime(device: device)
            source = framebuffer.format
            let snapshot = try SimulatorFramebufferSnapshot(
                surface: framebuffer.surface, format: framebuffer.format, options: options
            )
            targetFPS = snapshot.framesPerSecond
            targetBitRate = snapshot.averageBitRate
            let movie = SimulatorLiveMovie(
                snapshot: snapshot, options: options, duration: requestedDurationSeconds,
                outputURL: partialURL, sourceCheck: { try framebuffer.verifyIdentity() },
                onFailure: { [weak self] reason in self?.failCapture(reason) }
            )
            let audio = try SimulatorAudioCapture(
                device: device, requestedDurationSeconds: requestedDurationSeconds,
                outputDirectory: directory, movie: movie
            )
            try lock.withLock {
                try checkInterruptionLocked()
                self.movie = movie
                audioCapture = audio
            }
            try framebuffer.startFrames(on: movie.frameQueue, frame: { [weak movie] in
                movie?.frameArrived()
            }, invalidated: { [weak movie] reason in
                movie?.fail(RoamerError.message(reason))
            })
            defer { framebuffer.stopFrames() }
            audioReady = try audio.start()
            try movie.waitReady()
            try lock.withLock {
                try checkInterruptionLocked()
                phase = .capturing
                _ = try write(state: .recording)
            }
            onReady()
            let captured = try audio.waitUntilComplete()
            framebuffer.stopFrames()
            try lock.withLock {
                try checkInterruptionLocked()
                phase = .finishing
            }
            guard let frames = captured.frameCount, frames > 0, frames <= UInt64(Int64.max),
                  let rate = captured.format?.sampleRate, rate > 0, rate <= Double(Int32.max),
                  rate.rounded() == rate else {
                throw RoamerError.message("录制缺少实际 PCM 样本时间窗")
            }
            let target = try CoreAudioProcessTap.targetFrameCount(
                durationSeconds: requestedDurationSeconds, sampleRate: rate
            )
            completionReason = frames < target ? .requestedCompletion : .durationReached
            let end = CMTime(value: Int64(frames), timescale: Int32(rate))
            statistics = try await movie.finish(atFrameCount: frames)
            let info = try await SimulatorRecordedMedia.validate(
                partialURL, duration: end, targetFramesPerSecond: snapshot.framesPerSecond
            )
            guard info.video?.width == snapshot.width, info.video?.height == snapshot.height,
                  info.video?.codec == (options.codec == .hevc ? "hvc1" : "avc1") else {
                throw RoamerError.message("实际成片不符合目标视频格式")
            }
            try checkInterruption()
            return try lock.withLock {
                try checkInterruptionLocked()
                try audio.releaseReceiptSpace()
                try FileManager.default.moveItem(at: partialURL, to: finalURL)
                finalInfo = info
                _ = try write(state: .finalizing)
                if !options.keepRaw {
                    try SimulatorAudioCapture.retireRawAudio(in: directory, manifest: captured)
                }
                let manifest = try write(state: .completed)
                phase = .finished
                return manifest
            }
        } catch {
            let primary = lock.withLock {
                phase = .finishing
                let operationFailure = String(describing: error)
                guard let captureFailure, captureFailure != operationFailure else { return operationFailure }
                return "\(captureFailure)；\(operationFailure)"
            }
            var failures = [primary]
            do {
                _ = try audioCapture?.stop(failure: primary)
            } catch {
                failures.append(String(describing: error))
            }
            do {
                try movie?.cancel()
            } catch {
                failures.append(String(describing: error))
            }
            do {
                try audioCapture?.releaseReceiptSpace()
            } catch {
                failures.append("释放清单预留空间失败：\(error)")
            }
            let failure = failures.joined(separator: "；")
            do {
                _ = try write(state: .failed, failure: failure)
            } catch {
                throw RoamerError.message("\(failure)；写入录制失败清单：\(error)")
            }
            lock.withLock { phase = .finished }
            throw RoamerError.message(failure)
        }
    }

    package func requestCompletion() {
        let (owner, tooEarly) = lock.withLock {
            switch phase {
            case .preparing: return (nil as SimulatorAudioCapture?, true)
            case .capturing: return (audioCapture, false)
            case .finishing, .finished: return (nil, false)
            }
        }
        if tooEarly { failCapture("录制尚未 ready，不能正常完成") }
        else { owner?.requestCompletion() }
    }

    package func requestInterruption() {
        let owners = lock.withLock {
            guard phase != .finished else {
                return (nil as SimulatorAudioCapture?, nil as SimulatorLiveMovie?)
            }
            interrupted = true
            return (audioCapture, movie)
        }
        owners.0?.requestInterruption()
        owners.1?.requestInterruption()
    }

    private func failCapture(_ reason: String) {
        lock.withLock { if captureFailure == nil { captureFailure = reason } }
        requestInterruption()
    }

    private func checkInterruption() throws {
        try lock.withLock { try checkInterruptionLocked() }
    }

    private func checkInterruptionLocked() throws {
        if let captureFailure { throw RoamerError.message(captureFailure) }
        if interrupted || Task.isCancelled { throw RoamerError.message("Simulator recording 已被中断") }
    }

    private func existing(_ name: String) -> String? {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path) ? name : nil
    }

    @discardableResult
    private func write(state: State, failure: String? = nil) throws -> Manifest {
        let manifest = Manifest(
            schemaVersion: 3, state: state, deviceUDID: device.udid,
            requestedDurationSeconds: requestedDurationSeconds, recordingProcessPID: getpid(),
            options: options, sourceFramebuffer: source, targetFramesPerSecond: targetFPS,
            targetVideoBitRate: targetBitRate, audioManifestFile: existing("audio.json"),
            rawAudioFile: existing("audio.wav"), finalRecordingFile: finalInfo == nil ? nil : existing("recording.mov"),
            partialRecordingFile: existing("recording.partial.mov"), finalVideo: finalInfo?.video,
            finalRecordingBytes: finalInfo?.fileBytes, finalDurationSeconds: finalInfo?.durationSeconds,
            audioFirstSampleHostTime: audioReady?.firstSampleHostTime,
            audioFirstSampleHostTimeNanos: audioReady?.firstSampleHostTimeNanos,
            statistics: statistics, completionReason: finalInfo == nil ? nil : completionReason,
            startedAt: startedAt,
            finishedAt: state == .completed || state == .failed ? Date() : nil, failure: failure
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(manifest).write(to: URL(fileURLWithPath: manifestPath), options: .atomic)
        return manifest
    }
}

package enum SimulatorRecordingCommand {
    package static func run(
        simulator: SimulatorService,
        requestedDurationSeconds: Double,
        outputPath: String,
        options: SimulatorRecordingOptions
    ) async throws -> String {
        try SimulatorRecording.validateDuration(requestedDurationSeconds)
        let device = try simulator.bootedAVP()
        let directory = try NewOutputDirectory.create(path: outputPath)
        let recording = try SimulatorRecording(
            device: device,
            requestedDurationSeconds: requestedDurationSeconds,
            outputDirectory: directory,
            options: options
        )

        let signalQueue = DispatchQueue(label: "roamer.record.interruption")
        let signals = [SIGINT, SIGTERM, SIGUSR1]
        let previousHandlers = signals.map { signal($0, SIG_IGN) }
        let signalSources = signals.map { number -> any DispatchSourceSignal in
            let source = DispatchSource.makeSignalSource(
                signal: number,
                queue: signalQueue
            )
            source.setEventHandler {
                if number == SIGUSR1 {
                    recording.requestCompletion()
                } else {
                    recording.requestInterruption()
                }
            }
            source.resume()
            return source
        }
        defer {
            for source in signalSources {
                source.cancel()
            }
            signalQueue.sync {}
            for (number, handler) in zip(signals, previousHandlers) {
                signal(number, handler)
            }
        }

        _ = try await recording.run()
        return recording.manifestPath
    }
}
