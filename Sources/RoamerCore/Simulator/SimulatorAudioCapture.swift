import Darwin
import Foundation

final class SimulatorAudioCapture {
    struct Route: Codable, Equatable, Sendable {
        let inputSelectionUID: String
        let inputEffectiveUID: String
        let outputSelectionUID: String
        let outputEffectiveUID: String
    }

    enum State: String, Codable, Sendable {
        case preparing
        case recording
        case completed
        case failed
    }

    struct Manifest: Codable, Equatable, Sendable {
        let schemaVersion: Int
        let state: State
        let deviceUDID: String
        var audioFile: String?
        let sourceSetPolicy: String
        let sources: [SimulatorAudioSourceProcess]
        let format: CoreAudioProcessTap.StreamFormat?
        let requestedDurationSeconds: Double
        let frameCount: UInt64?
        let actualDurationSeconds: Double?
        let startedAt: Date
        let firstSampleAt: Date?
        let firstSampleHostTime: UInt64?
        let firstSampleHostTimeNanos: UInt64?
        let finishedAt: Date?
        let routeBefore: Route?
        let routeAfter: Route?
        let failure: String?
    }

    struct Ready: Equatable, Sendable {
        let format: CoreAudioProcessTap.StreamFormat
        let firstSampleHostTime: UInt64
        let firstSampleHostTimeNanos: UInt64
        let firstSampleAt: Date
    }

    private static let sourceSetPolicy = "capture-start-snapshot"
    private static let audioFilename = "audio.wav"
    private static let manifestFilename = "audio.json"

    private let device: SimulatorDevice
    private let requestedDurationSeconds: Double
    private let outputDirectory: URL
    private let movie: SimulatorLiveMovie?
    private let audioURL: URL
    private let manifestURL: URL
    private let receiptReserveURL: URL
    private let startedAt: Date
    private let interruptionLock = NSLock()

    private var sources: [SimulatorAudioSourceProcess] = []
    private var routeBefore: Route?
    private var tap: CoreAudioProcessTap?
    private var ready: Ready?
    private var interruptionRequested = false
    private var finalized = false
    private var ownsReceiptReserve = false

    init(
        device: SimulatorDevice,
        requestedDurationSeconds: Double,
        outputDirectory: URL,
        movie: SimulatorLiveMovie? = nil
    ) throws {
        guard requestedDurationSeconds.isFinite, requestedDurationSeconds > 0 else {
            throw RoamerError.message("duration-sec 必须是大于 0 的有限秒数")
        }
        self.device = device
        self.requestedDurationSeconds = requestedDurationSeconds
        self.outputDirectory = outputDirectory
        self.movie = movie
        audioURL = outputDirectory.appendingPathComponent(Self.audioFilename)
        manifestURL = outputDirectory.appendingPathComponent(Self.manifestFilename)
        receiptReserveURL = outputDirectory.appendingPathComponent(".capture-receipts.reserve")
        startedAt = Date()

        guard !FileManager.default.fileExists(atPath: audioURL.path),
              !FileManager.default.fileExists(atPath: manifestURL.path) else {
            throw RoamerError.message("音频输出目录包含已有 capture 文件")
        }
    }

    func start() throws -> Ready {
        do {
            routeBefore = try Self.routeSnapshot(device: device)
            sources = try SimulatorAudioProcessDiscovery.captureStartSnapshot(for: device)
            try writeManifest(state: .preparing)
            try reserveReceiptSpace()

            let processTap = try CoreAudioProcessTap(
                sources: sources,
                outputURL: audioURL,
                requestedDurationSeconds: requestedDurationSeconds,
                movie: movie
            )
            interruptionLock.lock()
            tap = processTap
            let wasInterrupted = interruptionRequested
            interruptionLock.unlock()
            if wasInterrupted {
                processTap.requestInterruption()
            }

            let tapReady = try processTap.start()
            let ready = Ready(
                format: tapReady.format,
                firstSampleHostTime: tapReady.firstSampleHostTime,
                firstSampleHostTimeNanos: tapReady.firstSampleHostTimeNanos,
                firstSampleAt: tapReady.firstSampleAt
            )
            self.ready = ready
            try writeManifest(state: .recording)
            return ready
        } catch {
            _ = try stop(failure: String(describing: error))
            throw error
        }
    }

    @discardableResult
    func waitUntilComplete() throws -> Manifest {
        guard let tap, ready != nil else {
            throw RoamerError.message("Simulator audio capture 尚未 ready")
        }
        do {
            let completion = try tap.waitUntilComplete()
            if movie == nil { try releaseReceiptSpace() }
            let routeAfter = try Self.routeSnapshot(device: device)
            let manifest = makeManifest(
                state: .completed,
                completion: completion,
                routeAfter: routeAfter,
                failure: nil
            )
            try write(manifest)
            finalized = true
            return manifest
        } catch {
            _ = try stop(failure: String(describing: error))
            throw error
        }
    }

    func requestCompletion() {
        interruptionLock.withLock { tap }?.requestCompletion()
    }

    func requestInterruption() {
        interruptionLock.lock()
        interruptionRequested = true
        let tap = self.tap
        interruptionLock.unlock()
        tap?.requestInterruption()
    }

    @discardableResult
    func stop(failure: String) throws -> Manifest? {
        guard !finalized else { return nil }
        requestInterruption()

        var completion: CoreAudioProcessTap.Completion?
        var cleanupFailures: [String] = []
        movie?.requestInterruption()
        if let tap {
            do {
                completion = try tap.stop()
            } catch {
                cleanupFailures.append("音频清理失败：\(error)")
            }
        }
        do {
            try movie?.cancel()
        } catch {
            cleanupFailures.append(String(describing: error))
        }
        do {
            try releaseReceiptSpace()
        } catch {
            cleanupFailures.append("释放清单预留空间失败：\(error)")
        }

        let routeAfter = try? Self.routeSnapshot(device: device)
        let failureText = ([failure] + cleanupFailures).joined(separator: "；")
        let manifest = makeManifest(
            state: .failed,
            completion: completion,
            routeAfter: routeAfter,
            failure: failureText
        )
        try write(manifest)
        finalized = true

        if !cleanupFailures.isEmpty {
            throw RoamerError.message(failureText)
        }
        return manifest
    }

    // Keep allocated space on the output volume for atomic terminal receipts,
    // including when media writers exhaust that volume. This is not a sparse file.
    private func reserveReceiptSpace() throws {
        let manifestBytes = try manifestURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        let bytes = 128 * 1024 + 4 * manifestBytes
        let fd = open(receiptReserveURL.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else {
            throw RoamerError.message("无法预留录制清单空间：\(String(cString: strerror(errno)))")
        }
        ownsReceiptReserve = true
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: Data(repeating: 0xA5, count: bytes))
        try handle.synchronize()
        try handle.close()
        let allocated = try receiptReserveURL.resourceValues(forKeys: [.fileAllocatedSizeKey]).fileAllocatedSize ?? 0
        guard allocated >= bytes else {
            throw RoamerError.message("录制清单空间未实际分配")
        }
    }

    func releaseReceiptSpace() throws {
        guard ownsReceiptReserve else { return }
        try FileManager.default.removeItem(at: receiptReserveURL)
        ownsReceiptReserve = false
    }

    var manifestPath: String {
        manifestURL.path
    }

    static func runCLI(
        device: SimulatorDevice,
        requestedDurationSeconds: Double,
        outputDirectory: URL
    ) throws -> String {
        let capture = try SimulatorAudioCapture(
            device: device,
            requestedDurationSeconds: requestedDurationSeconds,
            outputDirectory: outputDirectory
        )
        let signalQueue = DispatchQueue(label: "roamer.audio.interruption")
        let signals = [SIGINT, SIGTERM]
        let previousHandlers = signals.map { signal($0, SIG_IGN) }
        let signalSources = signals.map { number -> any DispatchSourceSignal in
            let source = DispatchSource.makeSignalSource(signal: number, queue: signalQueue)
            source.setEventHandler {
                capture.requestInterruption()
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

        _ = try capture.start()
        _ = try capture.waitUntilComplete()
        return capture.manifestPath
    }

    private func writeManifest(state: State) throws {
        try write(
            makeManifest(
                state: state,
                completion: nil,
                routeAfter: nil,
                failure: nil
            )
        )
    }

    private func makeManifest(
        state: State,
        completion: CoreAudioProcessTap.Completion? = nil,
        routeAfter: Route?,
        failure: String?
    ) -> Manifest {
        Manifest(
            schemaVersion: 2,
            state: state,
            deviceUDID: device.udid,
            audioFile: FileManager.default.fileExists(atPath: audioURL.path) ? Self.audioFilename : nil,
            sourceSetPolicy: Self.sourceSetPolicy,
            sources: sources,
            format: ready?.format,
            requestedDurationSeconds: requestedDurationSeconds,
            frameCount: completion?.frameCount,
            actualDurationSeconds: completion?.durationSeconds,
            startedAt: startedAt,
            firstSampleAt: ready?.firstSampleAt,
            firstSampleHostTime: ready?.firstSampleHostTime,
            firstSampleHostTimeNanos: ready?.firstSampleHostTimeNanos,
            finishedAt: state == .completed || state == .failed ? Date() : nil,
            routeBefore: routeBefore,
            routeAfter: routeAfter,
            failure: failure
        )
    }

    static func retireRawAudio(in directory: URL, manifest: Manifest) throws {
        guard manifest.state == .completed, manifest.audioFile == audioFilename else {
            throw RoamerError.message("原始音频尚未完成，不能清理")
        }
        let url = directory.appendingPathComponent(audioFilename)
        let manifestURL = directory.appendingPathComponent(manifestFilename)
        var retired = manifest
        retired.audioFile = nil
        // First make the manifest safe for consumers. On deletion failure,
        // restore the original reference; the recording still has a valid final movie.
        try write(retired, to: manifestURL)
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            let deletionError = error
            do {
                try write(manifest, to: manifestURL)
            } catch {
                throw RoamerError.message("清理原始音频失败：\(deletionError)；恢复音频清单失败：\(error)")
            }
            throw deletionError
        }
    }

    private func write(_ manifest: Manifest) throws {
        try Self.write(manifest, to: manifestURL)
    }

    private static func write(_ manifest: Manifest, to manifestURL: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(manifest).write(to: manifestURL, options: .atomic)
    }

    private static func routeSnapshot(device: SimulatorDevice) throws -> Route {
        let snapshot = try SimulatorAudioRouteRuntime.read(device: device)
        return Route(
            inputSelectionUID: snapshot.inputSelectionUID,
            inputEffectiveUID: snapshot.effectiveInputUID,
            outputSelectionUID: snapshot.outputSelectionUID,
            outputEffectiveUID: snapshot.effectiveOutputUID
        )
    }
}

package enum SimulatorAudioCaptureCommand {
    package static func run(
        simulator: SimulatorService,
        requestedDurationSeconds: Double,
        outputPath: String
    ) throws -> String {
        guard requestedDurationSeconds.isFinite, requestedDurationSeconds > 0 else {
            throw RoamerError.message("duration-sec 必须是大于 0 的有限秒数")
        }
        let device = try simulator.bootedAVP()
        let directory = try NewOutputDirectory.create(path: outputPath)
        return try SimulatorAudioCapture.runCLI(
            device: device,
            requestedDurationSeconds: requestedDurationSeconds,
            outputDirectory: directory
        )
    }
}
