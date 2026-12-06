import CoreAudio
import Darwin
import Foundation

final class SimulatorRecording: @unchecked Sendable {
    enum State: String, Codable, Sendable {
        case preparing
        case recording
        case finalizing
        case completed
        case failed
    }

    enum CompletionReason: String, Codable, Sendable {
        case durationReached
        case requestedCompletion
    }

    private enum CapturePhase {
        case preparing, capturing, finishing, finished
    }

    struct Manifest: Codable, Equatable, Sendable {
        let schemaVersion: Int
        let state: State
        let deviceUDID: String
        let requestedDurationSeconds: Double
        let rawVideoFile: String?
        let rawAudioFile: String?
        let audioManifestFile: String?
        let finalRecordingFile: String?
        let options: SimulatorRecordingOptions
        let sourceVideo: SimulatorRecordingMuxer.VideoInfo?
        let finalVideo: SimulatorRecordingMuxer.VideoInfo?
        let rawVideoBytes: Int?
        let rawAudioBytes: Int?
        let finalRecordingBytes: Int?
        let recordingProcessPID: Int32
        let videoProcessPID: Int32?
        let videoReadyHostTime: UInt64?
        let videoReadyHostTimeNanos: UInt64?
        let audioFirstSampleHostTime: UInt64?
        let audioFirstSampleHostTimeNanos: UInt64?
        let videoTrimStartSeconds: Double?
        let rawVideoDurationSeconds: Double?
        let rawAudioDurationSeconds: Double?
        let finalDurationSeconds: Double?
        let completionReason: CompletionReason?
        let startedAt: Date
        let finishedAt: Date?
        let failure: String?
    }

    private static let rawVideoFilename = "video.mov"
    private static let rawAudioFilename = "audio.wav"
    private static let audioManifestFilename = "audio.json"
    private static let finalRecordingFilename = "recording.mov"
    private static let manifestFilename = "recording.json"

    private let device: SimulatorDevice
    private let requestedDurationSeconds: Double
    private let options: SimulatorRecordingOptions
    private let outputDirectory: URL
    private let manifestURL: URL
    private let videoURL: URL
    private let audioURL: URL
    private let finalURL: URL
    private let startedAt = Date()
    private let interruptionLock = NSLock()

    private var videoCapture: VideoCapture?
    private var audioCapture: SimulatorAudioCapture?
    private var muxer: SimulatorRecordingMuxer?
    private var interruptionRequested = false
    private var finalized = false
    private var phase: CapturePhase = .preparing
    private var captureFailure: String?
    private var completionReason: CompletionReason?

    private var videoReady: VideoCapture.Ready?
    private var audioReady: SimulatorAudioCapture.Ready?
    private var videoInfo: SimulatorRecordingMuxer.MediaInfo?
    private var audioInfo: SimulatorRecordingMuxer.MediaInfo?
    private var finalInfo: SimulatorRecordingMuxer.MediaInfo?
    private var videoTrimStartSeconds: Double?

    init(
        device: SimulatorDevice,
        requestedDurationSeconds: Double,
        outputDirectory: URL,
        options: SimulatorRecordingOptions
    ) throws {
        try Self.validateDuration(requestedDurationSeconds)
        self.device = device
        self.requestedDurationSeconds = requestedDurationSeconds
        self.outputDirectory = outputDirectory
        self.options = options
        manifestURL = outputDirectory.appendingPathComponent(Self.manifestFilename)
        videoURL = outputDirectory.appendingPathComponent(Self.rawVideoFilename)
        audioURL = outputDirectory.appendingPathComponent(Self.rawAudioFilename)
        finalURL = outputDirectory.appendingPathComponent(Self.finalRecordingFilename)

        for url in [manifestURL, videoURL, audioURL, finalURL] {
            guard !FileManager.default.fileExists(atPath: url.path) else {
                throw RoamerError.message("recording 输出文件已存在：\(url.path)")
            }
        }
    }

    func run() async throws -> Manifest {
        try await withTaskCancellationHandler {
            try await capture()
        } onCancel: {
            requestInterruption()
        }
    }

    private func capture() async throws -> Manifest {
        try writeManifest(state: .preparing)

        do {
            try checkInterruption()
            let videoCapture = try VideoCapture(
                udid: device.udid,
                outputURL: videoURL,
                codec: options.codec,
                onUnexpectedExit: { [weak self] reason in
                    self?.failCapture(reason)
                }
            )
            let interruptVideo = interruptionLock.withLock {
                self.videoCapture = videoCapture
                return interruptionRequested
            }
            if interruptVideo {
                videoCapture.requestInterruption()
            }

            videoReady = try videoCapture.start()
            try checkInterruption()

            let audioCapture = try SimulatorAudioCapture(
                device: device,
                requestedDurationSeconds: requestedDurationSeconds,
                outputDirectory: outputDirectory
            )
            let interruptAudio = interruptionLock.withLock {
                self.audioCapture = audioCapture
                return interruptionRequested
            }
            if interruptAudio {
                audioCapture.requestInterruption()
            }

            audioReady = try audioCapture.start()
            guard let videoReady, let audioReady else {
                throw RoamerError.message("A/V recording ready 状态不完整")
            }
            videoTrimStartSeconds = try Self.videoTrimStartSeconds(
                videoReadyHostTime: videoReady.hostTime,
                audioFirstSampleHostTime: audioReady.firstSampleHostTime
            )
            try interruptionLock.withLock {
                try checkInterruptionLocked()
                phase = .capturing
                try writeManifest(state: .recording)
            }

            let capturedAudio = try audioCapture.waitUntilComplete()
            try interruptionLock.withLock {
                phase = .finishing
                try checkInterruptionLocked()
            }
            try videoCapture.stop()
            try checkInterruption()

            guard let capturedSeconds = capturedAudio.actualDurationSeconds,
                  capturedSeconds.isFinite, capturedSeconds > 0 else {
                throw RoamerError.message("没有有效的实际录制音频时间窗")
            }
            let duration = min(requestedDurationSeconds, capturedSeconds)
            completionReason = capturedSeconds < requestedDurationSeconds
                ? .requestedCompletion : .durationReached

            videoInfo = try await SimulatorRecordingMuxer.inspect(videoURL)
            audioInfo = try await SimulatorRecordingMuxer.inspect(audioURL)
            guard let videoTrimStartSeconds else {
                throw RoamerError.message("缺少 video trim start")
            }

            let muxer = SimulatorRecordingMuxer()
            let interruptMux = interruptionLock.withLock {
                self.muxer = muxer
                return interruptionRequested
            }
            if interruptMux {
                muxer.requestInterruption()
            }
            try checkInterruption()

            finalInfo = try await muxer.mux(
                videoURL: videoURL,
                audioURL: audioURL,
                outputURL: finalURL,
                videoTrimStartSeconds: videoTrimStartSeconds,
                durationSeconds: duration,
                options: options
            )

            return try interruptionLock.withLock {
                try checkInterruptionLocked()
                // Publish the validated final movie before removing any evidence.
                try writeManifest(state: .finalizing)
                try Self.retireRawMedia(
                    in: outputDirectory, audioManifest: capturedAudio, keepRaw: options.keepRaw
                )
                let manifest = makeManifest(state: .completed, failure: nil)
                try write(manifest)
                finalized = true
                phase = .finished
                return manifest
            }
        } catch {
            let primary = interruptionLock.withLock {
                phase = .finishing
                return captureFailure ?? String(describing: error)
            }
            let cleanupFailures = cleanupOwnedResources()
            let failure = ([primary] + cleanupFailures).joined(separator: "；")
            do {
                try await markFailed(failure)
            } catch {
                throw RoamerError.message("\(failure)；写入录制失败清单：\(error)")
            }
            throw RoamerError.message(failure)
        }
    }

    func requestCompletion() {
        let (owner, tooEarly) = interruptionLock.withLock {
            switch phase {
            case .preparing: return (nil as SimulatorAudioCapture?, true)
            case .capturing: return (audioCapture, false)
            case .finishing, .finished: return (nil, false)
            }
        }
        if tooEarly {
            failCapture("录制尚未 ready，不能正常完成")
        } else {
            owner?.requestCompletion()
        }
    }

    private func failCapture(_ reason: String) {
        interruptionLock.withLock {
            if captureFailure == nil { captureFailure = reason }
        }
        requestInterruption()
    }

    func requestInterruption() {
        let owners = interruptionLock.withLock {
            guard phase != .finished else {
                return (nil as SimulatorAudioCapture?, nil as VideoCapture?, nil as SimulatorRecordingMuxer?)
            }
            interruptionRequested = true
            return (audioCapture, videoCapture, muxer)
        }

        owners.0?.requestInterruption()
        owners.1?.requestInterruption()
        owners.2?.requestInterruption()
    }

    static func validateDuration(_ seconds: Double) throws {
        guard seconds.isFinite, seconds >= 0.000_000_001,
              seconds < Double(Int64.max) / 1_000_000_000 else {
            throw RoamerError.message("duration-sec 超出可表示的录制时间范围")
        }
    }

    static func videoTrimStartSeconds(
        videoReadyHostTime: UInt64,
        audioFirstSampleHostTime: UInt64
    ) throws -> Double {
        guard audioFirstSampleHostTime >= videoReadyHostTime else {
            throw RoamerError.message(
                "audio first sample 早于 video ready，无法建立同步时间窗"
            )
        }
        let delta = audioFirstSampleHostTime - videoReadyHostTime
        return Double(AudioConvertHostTimeToNanos(delta)) / 1_000_000_000
    }

    var manifestPath: String {
        manifestURL.path
    }

    private func checkInterruption() throws {
        try interruptionLock.withLock { try checkInterruptionLocked() }
    }

    private func checkInterruptionLocked() throws {
        if let captureFailure { throw RoamerError.message(captureFailure) }
        if interruptionRequested || Task.isCancelled {
            throw RoamerError.message("Simulator recording 已被中断")
        }
    }

    private func cleanupOwnedResources() -> [String] {
        var failures: [String] = []
        muxer?.requestInterruption()

        if let audioCapture {
            do {
                _ = try audioCapture.stop(failure: "Simulator recording 提前结束")
            } catch {
                failures.append("audio: \(error)")
            }
        }

        videoCapture?.requestInterruption()
        if let videoCapture {
            do {
                try videoCapture.stop()
            } catch {
                failures.append("video: \(error)")
            }
        }
        return failures
    }

    private func markFailed(_ failure: String) async throws {
        guard !finalized else { return }
        if videoInfo == nil {
            videoInfo = try? await SimulatorRecordingMuxer.inspect(videoURL)
        }
        if audioInfo == nil {
            audioInfo = try? await SimulatorRecordingMuxer.inspect(audioURL)
        }
        try write(makeManifest(state: .failed, failure: failure))
        finalized = true
        interruptionLock.withLock { phase = .finished }
    }

    private func writeManifest(state: State) throws {
        try write(makeManifest(state: state, failure: nil))
    }

    private func makeManifest(state: State, failure: String?) -> Manifest {
        Manifest(
            schemaVersion: 2,
            state: state,
            deviceUDID: device.udid,
            requestedDurationSeconds: requestedDurationSeconds,
            rawVideoFile: existingFile(videoURL),
            rawAudioFile: existingFile(audioURL),
            audioManifestFile: existingFile(outputDirectory.appendingPathComponent(Self.audioManifestFilename)),
            finalRecordingFile: finalInfo == nil ? nil : existingFile(finalURL),
            options: options,
            sourceVideo: videoInfo?.video,
            finalVideo: finalInfo?.video,
            rawVideoBytes: videoInfo?.fileBytes,
            rawAudioBytes: audioInfo?.fileBytes,
            finalRecordingBytes: finalInfo?.fileBytes,
            recordingProcessPID: getpid(),
            videoProcessPID: videoReady?.pid,
            videoReadyHostTime: videoReady?.hostTime,
            videoReadyHostTimeNanos: videoReady.map {
                AudioConvertHostTimeToNanos($0.hostTime)
            },
            audioFirstSampleHostTime: audioReady?.firstSampleHostTime,
            audioFirstSampleHostTimeNanos: audioReady?.firstSampleHostTimeNanos,
            videoTrimStartSeconds: videoTrimStartSeconds,
            rawVideoDurationSeconds: videoInfo?.durationSeconds,
            rawAudioDurationSeconds: audioInfo?.durationSeconds,
            finalDurationSeconds: finalInfo?.durationSeconds,
            completionReason: finalInfo == nil ? nil : completionReason,
            startedAt: startedAt,
            finishedAt: state == .completed || state == .failed ? Date() : nil,
            failure: failure
        )
    }

    private func existingFile(_ url: URL) -> String? {
        FileManager.default.fileExists(atPath: url.path) ? url.lastPathComponent : nil
    }

    /// Called only after the validated final movie has been published as finalizing.
    /// Never derive deletion paths from external input or a persisted manifest.
    static func retireRawMedia(
        in directory: URL, audioManifest: SimulatorAudioCapture.Manifest, keepRaw: Bool
    ) throws {
        guard !keepRaw else { return }
        let video = directory.appendingPathComponent(rawVideoFilename)
        let audio = directory.appendingPathComponent(rawAudioFilename)
        let final = directory.appendingPathComponent(finalRecordingFilename)
        for url in [video, audio, final] {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw RoamerError.message("录制文件不是普通文件：\(url.lastPathComponent)")
            }
        }
        try SimulatorAudioCapture.retireRawAudio(in: directory, manifest: audioManifest)
        try FileManager.default.removeItem(at: video)
    }

    private func write(_ manifest: Manifest) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(manifest).write(to: manifestURL, options: .atomic)
    }
}

private final class VideoCapture: @unchecked Sendable {
    struct Ready: Equatable, Sendable {
        let pid: Int32
        let hostTime: UInt64
    }

    private static let marker = Data("Recording started".utf8)
    private static let startupTimeout: DispatchTimeInterval = .seconds(15)
    private static let terminationTimeout: DispatchTimeInterval = .seconds(15)
    private static let readerTimeout: DispatchTimeInterval = .seconds(5)
    private static let stderrTailLimit = 8_192

    private let udid: String
    private let outputURL: URL
    private let codec: SimulatorRecordingOptions.Codec
    private let onUnexpectedExit: @Sendable (String) -> Void
    private let lock = NSLock()
    private let readySemaphore = DispatchSemaphore(value: 0)
    private let exitSemaphore = DispatchSemaphore(value: 0)
    private let readerSemaphore = DispatchSemaphore(value: 0)
    private let readerQueue = DispatchQueue(label: "roamer.record.video.stderr")

    private var process: Process?
    private var pipe: Pipe?
    private var markerSeen = false
    private var readyHostTime: UInt64?
    private var readerFinished = false
    private var processFinished = false
    private var stopSignalSent = false
    private var interruptionRequested = false
    private var stderrTail = Data()
    private var readerError: String?

    init(
        udid: String, outputURL: URL,
        codec: SimulatorRecordingOptions.Codec,
        onUnexpectedExit: @escaping @Sendable (String) -> Void
    ) throws {
        guard !udid.isEmpty else {
            throw RoamerError.message("recordVideo Simulator UDID 不能为空")
        }
        guard !FileManager.default.fileExists(atPath: outputURL.path) else {
            throw RoamerError.message("raw video 已存在：\(outputURL.path)")
        }
        self.udid = udid
        self.outputURL = outputURL
        self.codec = codec
        self.onUnexpectedExit = onUnexpectedExit
    }

    func start() throws -> Ready {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = [
            "simctl", "io", udid, "recordVideo",
            "--codec=\(codec.rawValue)",
            outputURL.path,
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = pipe
        process.terminationHandler = { [weak self] process in
            self?.finishProcess(status: process.terminationStatus)
        }

        do {
            try process.run()
        } catch {
            throw RoamerError.message("无法启动 simctl recordVideo：\(error)")
        }

        lock.lock()
        self.process = process
        self.pipe = pipe
        let interruptNow = interruptionRequested
        lock.unlock()

        startReader(pipe.fileHandleForReading.fileDescriptor)
        if interruptNow {
            requestInterruption()
        }

        guard readySemaphore.wait(timeout: .now() + Self.startupTimeout) == .success else {
            requestInterruption()
            throw RoamerError.message("等待 simctl recordVideo 的 Recording started 超时")
        }

        lock.lock()
        let markerSeen = self.markerSeen
        let hostTime = readyHostTime
        let readerError = self.readerError
        let tail = String(decoding: stderrTail, as: UTF8.self)
        lock.unlock()

        if let readerError {
            throw RoamerError.message("读取 simctl recordVideo stderr 失败：\(readerError)")
        }
        guard markerSeen, let hostTime else {
            throw RoamerError.message(
                "simctl recordVideo 未进入 recording：\(tail)"
            )
        }
        return Ready(pid: process.processIdentifier, hostTime: hostTime)
    }

    func requestInterruption() {
        lock.lock()
        interruptionRequested = true
        guard let process, process.isRunning, !stopSignalSent else {
            lock.unlock()
            return
        }
        stopSignalSent = true
        let pid = process.processIdentifier
        lock.unlock()
        kill(pid, SIGINT)
    }

    func stop() throws {
        requestInterruption()

        lock.lock()
        let alreadyFinished = processFinished
        let process = self.process
        lock.unlock()
        // Process.run can fail before any child is owned.
        guard let process else { return }

        if !alreadyFinished {
            guard exitSemaphore.wait(timeout: .now() + Self.terminationTimeout) == .success else {
                if process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                }
                _ = exitSemaphore.wait(timeout: .now() + .seconds(3))
                throw RoamerError.message("simctl recordVideo 在 SIGINT 后没有及时退出")
            }
        }

        lock.lock()
        let readerAlreadyFinished = readerFinished
        lock.unlock()
        if !readerAlreadyFinished,
           readerSemaphore.wait(timeout: .now() + Self.readerTimeout) != .success {
            pipe?.fileHandleForReading.closeFile()
            throw RoamerError.message("simctl recordVideo stderr reader 没有结束")
        }

        guard lock.withLock({ stopSignalSent }) else {
            throw RoamerError.message("simctl recordVideo 未经正常停止就已退出")
        }
        guard process.terminationStatus == 0 else {
            throw RoamerError.message(
                "simctl recordVideo 退出码 \(process.terminationStatus)：\(stderrText)"
            )
        }
        if let readerError {
            throw RoamerError.message("读取 simctl recordVideo stderr 失败：\(readerError)")
        }
        guard FileManager.default.fileExists(atPath: outputURL.path) else {
            throw RoamerError.message("simctl recordVideo 没有生成 raw video")
        }
    }

    private var stderrText: String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: stderrTail, as: UTF8.self)
    }

    private func startReader(_ descriptor: Int32) {
        readerQueue.async { [self] in
            var buffer = [UInt8](repeating: 0, count: 4_096)
            while true {
                let count = Darwin.read(descriptor, &buffer, buffer.count)
                if count > 0 {
                    ingest(Data(buffer.prefix(count)))
                    continue
                }
                if count == 0 {
                    finishReader(error: nil)
                    return
                }
                if errno == EINTR {
                    continue
                }
                finishReader(error: String(cString: strerror(errno)))
                return
            }
        }
    }

    private func ingest(_ data: Data) {
        lock.lock()
        stderrTail.append(data)
        if stderrTail.count > Self.stderrTailLimit {
            stderrTail.removeFirst(stderrTail.count - Self.stderrTailLimit)
        }
        let newlyReady = !markerSeen && stderrTail.range(of: Self.marker) != nil
        if newlyReady {
            markerSeen = true
            readyHostTime = AudioGetCurrentHostTime()
        }
        lock.unlock()
        if newlyReady {
            readySemaphore.signal()
        }
    }

    private func finishReader(error: String?) {
        lock.lock()
        readerError = error
        readerFinished = true
        let shouldWakeReady = !markerSeen
        let unexpectedReadError = !stopSignalSent ? error : nil
        lock.unlock()
        if shouldWakeReady {
            readySemaphore.signal()
        }
        readerSemaphore.signal()
        if let unexpectedReadError {
            onUnexpectedExit("simctl recordVideo stderr 读取失败：\(unexpectedReadError)")
        }
    }

    private func finishProcess(status: Int32) {
        let unexpected = lock.withLock {
            processFinished = true
            return !stopSignalSent
        }
        exitSemaphore.signal()
        if unexpected {
            onUnexpectedExit("simctl recordVideo 提前退出（\(status)）")
            readySemaphore.signal()
        }
    }
}

package enum SimulatorRecordingCommand {
    package static func run(
        requestedDurationSeconds: Double,
        outputPath: String,
        options: SimulatorRecordingOptions
    ) async throws -> String {
        try SimulatorRecording.validateDuration(requestedDurationSeconds)
        let device = try SimulatorService().bootedAVP()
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
