import AVFoundation
import CoreAudio
import Foundation
import VideoToolbox

/// One writer, one time origin, no pre-encoded intermediate video. Audio
/// delivery is bounded and nonblocking with respect to the encoder. All media
/// writer operations, including framebuffer conversion, belong to writerQueue.
final class SimulatorLiveMovie: @unchecked Sendable {
    struct Statistics: Codable, Equatable, Sendable {
        var firstVideoHostTime: UInt64?
        var firstVideoOffsetSeconds: Double?
        var videoFrames = 0
        var droppedVideoFrames = 0
        var maxVideoGapSeconds = 0.0
        var concurrentSurfaceWrites = 0
        var pixelPoolExhaustions = 0
        var writerBackpressureWaits = 0
        var maxSourceCheckSeconds = 0.0
        var maxSnapshotSeconds = 0.0
        var maxAudioClockErrorSeconds = 0.0
    }

    private struct AudioState {
        var origin: UInt64?
        var frames: UInt64 = 0
        var pending: [CMReadySampleBuffer<CMSampleBuffer.DynamicContent>] = []
        var queuedFrames: UInt64 = 0
        var ended = false
        var interrupted = false
        var failure: String?
        var maxClockError = 0.0
    }

    private struct TimedFrame {
        let pixels: CVPixelBuffer
        let time: CMTime
        let hostTime: UInt64
    }

    private let snapshot: SimulatorFramebufferSnapshot
    private let sourceCheck: () throws -> Void
    private let onFailure: @Sendable (String) -> Void
    private let outputURL: URL
    private let options: SimulatorRecordingOptions
    private let duration: Double
    private let writerQueue = DispatchQueue(label: "roamer.live-movie")
    private let lock = NSLock()
    private let ready = DispatchSemaphore(value: 0)
    private let sourceQueue = DispatchQueue(label: "roamer.framebuffer-identity")
    private let sourceTimer: any DispatchSourceTimer
    private let sourceCheckLock = NSLock()
    private var maxSourceCheckSeconds = 0.0
    private let event: any DispatchSourceUserDataAdd
    private var audioState = AudioState()

    // Established before CoreAudio starts delivering buffers. Thereafter
    // immutable until the callback has stopped.
    private var audioDescription: CMAudioFormatDescription?
    private var sampleRate: Int32 = 0

    // Owned by writerQueue.
    private var writer: AVAssetWriter?
    private var encoder: SimulatorVideoEncoder?
    private var videoReceiver: AVAssetWriterInput.SampleBufferReceiver?
    private var audioReceiver: AVAssetWriterInput.SampleBufferReceiver?
    private var preRoll: SimulatorFramebufferSnapshot.Frame?
    private var pendingVideo: TimedFrame?
    private var videoQueue: [CMReadySampleBuffer<CMSampleBuffer.DynamicContent>] = []
    private var lastSlot = -1
    private var isReady = false
    private var finalizing = false
    private var videoFinished = false
    private var statistics = Statistics()

    init(
        snapshot: SimulatorFramebufferSnapshot, options: SimulatorRecordingOptions,
        duration: Double, outputURL: URL,
        sourceCheck: @escaping () throws -> Void,
        onFailure: @escaping @Sendable (String) -> Void
    ) {
        self.snapshot = snapshot
        self.options = options
        self.duration = duration
        self.outputURL = outputURL
        self.sourceCheck = sourceCheck
        self.onFailure = onFailure
        sourceTimer = DispatchSource.makeTimerSource(queue: sourceQueue)
        sourceTimer.schedule(deadline: .now() + 1, repeating: 1)
        event = DispatchSource.makeUserDataAddSource(queue: writerQueue)
        event.setEventHandler { [weak self] in self?.process() }
        event.resume()
        sourceTimer.setEventHandler { [weak self] in
            guard let self else { return }
            do { try self.checkSource() } catch { self.fail(error) }
        }
        sourceTimer.resume()
    }

    deinit { event.cancel(); sourceTimer.cancel() }

    func prepareAudio(_ stream: AudioStreamBasicDescription) throws {
        try writerQueue.sync {
            try checkFailure()
            guard stream.mFormatID == kAudioFormatLinearPCM,
                  stream.mSampleRate >= 1, stream.mSampleRate <= Double(Int32.max),
                  stream.mSampleRate.rounded() == stream.mSampleRate else {
                throw RoamerError.message("实时录制需要可表示的 PCM 采样时钟")
            }
            sampleRate = Int32(stream.mSampleRate)
            var stream = stream
            var description: CMAudioFormatDescription?
            try Self.check(CMAudioFormatDescriptionCreate(
                allocator: kCFAllocatorDefault, asbd: &stream,
                layoutSize: 0, layout: nil, magicCookieSize: 0,
                magicCookie: nil, extensions: nil, formatDescriptionOut: &description
            ), "创建实时 PCM format description")
            guard let description else { throw RoamerError.message("未生成 PCM format description") }
            audioDescription = description
            let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)
            encoder = try SimulatorVideoEncoder(snapshot: snapshot, codec: options.codec)
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: stream.mSampleRate,
                AVNumberOfChannelsKey: Int(stream.mChannelsPerFrame),
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ]
            guard writer.canApply(outputSettings: audioSettings, forMediaType: .audio) else {
                throw RoamerError.message("设备不支持实时音画编码配置")
            }
            let video = AVAssetWriterInput(mediaType: .video, outputSettings: nil)
            video.mediaTimeScale = sampleRate
            writer.movieTimeScale = sampleRate
            let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings, sourceFormatHint: description)
            guard writer.canAdd(video), writer.canAdd(audio) else {
                throw RoamerError.message("实时录制无法添加音视频输入")
            }
            videoReceiver = writer.inputReceiver(for: video)
            audioReceiver = writer.inputReceiver(for: audio)
            self.writer = writer
            try writer.start()
            writer.startSession(atSourceTime: .zero)
            preRoll = try snapshot.capture()
        }
    }

    /// Called only from the tap's serial callback. The CMSampleBuffer owns
    /// a copy of the audio before the HAL returns/reuses the AudioBufferList.
    func enqueueAudio(
        _ buffers: UnsafePointer<AudioBufferList>, frames: UInt64,
        startingFrame: UInt64, hostTime: UInt64
    ) throws {
        try checkFailure()
        guard let audioDescription, sampleRate > 0, frames > 0,
              startingFrame <= UInt64(Int64.max), frames <= UInt64(Int.max) else {
            throw RoamerError.message("实时 PCM 缓冲格式或时间无效")
        }
        let time = CMTime(value: Int64(startingFrame), timescale: sampleRate)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: sampleRate),
                                        presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        try Self.check(CMSampleBufferCreate(
            allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false,
            makeDataReadyCallback: nil, refcon: nil, formatDescription: audioDescription,
            sampleCount: Int(frames), sampleTimingEntryCount: 1,
            sampleTimingArray: &timing, sampleSizeEntryCount: 0,
            sampleSizeArray: nil, sampleBufferOut: &sample
        ), "创建实时音频样本")
        guard let sample else { throw RoamerError.message("未生成实时音频样本") }
        try Self.check(CMSampleBufferSetDataBufferFromAudioBufferList(
            sample, blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: UInt32(kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment), bufferList: buffers
        ), "复制 HAL 音频样本")
        try Self.check(CMSampleBufferSetDataReady(sample), "标记音频样本 ready")
        // The C API copied the HAL data; no mutable reference escapes.
        nonisolated(unsafe) let ownedSample = sample
        let readySample = CMReadySampleBuffer(unsafeBuffer: ownedSample)
        try lock.withLock {
            guard !audioState.interrupted, audioState.failure == nil, !audioState.ended,
                  audioState.frames == startingFrame else {
                throw RoamerError.message("实时音频源的连续帧计数已失效")
            }
            guard audioState.queuedFrames + frames <= UInt64(sampleRate) * 2 else {
                throw RoamerError.message("实时编码无法跟上音频，已达到两秒待写入上限")
            }
            let origin = audioState.origin ?? hostTime
            let clockError = abs(Self.offset(hostTime, from: origin) - time.seconds)
            // A whole missing buffer is a real discontinuity, not encoder lag.
            guard hostTime >= origin, clockError <= max(0.020, Double(frames) / Double(sampleRate) * 2) else {
                throw RoamerError.message("HAL 音频时钟不连续：\(clockError) s")
            }
            audioState.origin = origin
            audioState.maxClockError = max(audioState.maxClockError, clockError)
            audioState.frames += frames
            audioState.queuedFrames += frames
            audioState.pending.append(readySample)
        }
        event.add(data: 1)
    }

    func endAudio() {
        let ended = lock.withLock {
            guard !audioState.ended else { return false }
            audioState.ended = true
            return true
        }
        if ended { event.add(data: 1) }
    }

    func waitReady() throws {
        guard ready.wait(timeout: .now() + .seconds(5)) == .success else {
            throw RoamerError.message("等待实时音画首帧超时")
        }
        try checkFailure()
    }

    func requestInterruption() {
        lock.withLock { audioState.interrupted = true }
        ready.signal()
    }

    private func checkFailure() throws {
        try lock.withLock {
            if let failure = audioState.failure { throw RoamerError.message(failure) }
            if audioState.interrupted { throw RoamerError.message("实时录制已被中断") }
        }
    }

    private func process() {
        guard !finalizing else { return }
        do {
            try checkFailure()
            let state = lock.withLock { (audioState.origin, audioState.ended) }
            guard let origin = state.0 else { return }
            let now = AudioGetCurrentHostTime()

            // Retry a busy writer and unstable surface on subsequent audio
            // callbacks, not just on the next video slot. The pixel pool
            // bounds the ownership of pending frames and encoder references.
            try drainVideo()
            try drainAudio()
            let slot = max(0, Int(Self.offset(now, from: origin) * Double(snapshot.framesPerSecond)))
            if !state.1 || pendingVideo == nil {
                if let pendingVideo,
                   Self.offset(now, from: pendingVideo.hostTime) > 5 {
                    throw RoamerError.message("Simulator 视频采集持续五秒无帧进展")
                }
                if slot > lastSlot, try captureVideo(origin: origin) {
                    lastSlot = slot
                }
            }
            try drainVideo()
            try drainAudio()
            if !isReady, pendingVideo != nil {
                isReady = true
                ready.signal()
            }
        } catch {
            fail(error)
        }
    }

    private func fail(_ error: Error) {
        let reason = String(describing: error)
        let notify = lock.withLock {
            guard audioState.failure == nil, !audioState.interrupted else { return false }
            audioState.failure = reason
            return true
        }
        ready.signal()
        if notify { onFailure(reason) }
    }

    private func checkSource() throws {
        try sourceCheckLock.withLock {
            let start = AudioGetCurrentHostTime()
            try sourceCheck()
            maxSourceCheckSeconds = max(maxSourceCheckSeconds, Self.offset(AudioGetCurrentHostTime(), from: start))
        }
    }

    private func captureVideo(origin: UInt64) throws -> Bool {
        guard videoQueue.count < snapshot.framesPerSecond * 2 else {
            throw RoamerError.message("实时 MOV 写入无法跟上视频，已达到两秒压缩样本上限")
        }
        let frame: SimulatorFramebufferSnapshot.Frame?
        if pendingVideo == nil, statistics.videoFrames == 0,
           let preRoll, abs(Self.offset(preRoll.hostTime, from: origin)) <= 1 / Double(snapshot.framesPerSecond) {
            frame = preRoll
        } else {
            let start = AudioGetCurrentHostTime()
            frame = try snapshot.capture()
            statistics.maxSnapshotSeconds = max(statistics.maxSnapshotSeconds, Self.offset(AudioGetCurrentHostTime(), from: start))
        }
        preRoll = nil
        guard let frame else { return false }
        let offset = Self.offset(frame.hostTime, from: origin)
        let time = CMTime(seconds: max(0, offset), preferredTimescale: sampleRate)
        guard time.seconds < duration else { return false }
        let current = TimedFrame(pixels: frame.pixels, time: time, hostTime: frame.hostTime)
        if let previous = pendingVideo {
            guard time > previous.time else { return false }
            try queueVideo(previous, until: time)
        } else {
            statistics.firstVideoHostTime = frame.hostTime
            statistics.firstVideoOffsetSeconds = offset
        }
        pendingVideo = current
        return true
    }

    private func queueVideo(_ frame: TimedFrame, until end: CMTime) throws {
        guard end > frame.time else { return }
        guard let encoder else { throw RoamerError.message("实时录制没有视频编码器") }
        videoQueue.append(try encoder.encode(frame.pixels, at: frame.time, duration: end - frame.time))
    }

    private func drainVideo() throws {
        guard let videoReceiver else { throw RoamerError.message("实时录制没有视频输入") }
        while let sample = videoQueue.first {
            guard try videoReceiver.appendImmediately(sample) else {
                statistics.writerBackpressureWaits += 1
                return
            }
            statistics.videoFrames += 1
            statistics.maxVideoGapSeconds = max(statistics.maxVideoGapSeconds, sample.duration.seconds)
            videoQueue.removeFirst()
        }
    }

    private func drainAudio() throws {
        guard let audioReceiver else { throw RoamerError.message("实时录制没有音频输入") }
        while let sample = lock.withLock({ audioState.pending.first }) {
            guard try audioReceiver.appendImmediately(sample) else { return }
            lock.withLock {
                audioState.queuedFrames -= UInt64(sample.sampleCount)
                audioState.pending.removeFirst()
            }
        }
    }

    /// Audio has stopped before finish. No post-recording re-encoding, only
    /// drain bounded in-flight samples and close the same MOV container.
    func finish(at seconds: Double) async throws -> Statistics {
        let end = CMTime(seconds: seconds, preferredTimescale: sampleRate)
        let deadline = ContinuousClock.now + .seconds(10)
        sourceTimer.cancel()
        try sourceQueue.sync { try checkSource() }
        try writerQueue.sync {
            try checkFailure()
            finalizing = true
            event.cancel()
            guard lock.withLock({ audioState.ended }),
                  let writer, writer.status == .writing,
                  pendingVideo != nil else {
                throw RoamerError.message("实时录制没有可结束的音画会话")
            }
        }
        while true {
            let drained = try writerQueue.sync {
                try checkFailure()
                if let pendingVideo {
                    if pendingVideo.time < end {
                        try queueVideo(pendingVideo, until: end)
                    }
                    self.pendingVideo = nil
                }
                try drainVideo()
                if videoQueue.isEmpty, !videoFinished {
                    videoReceiver?.finish()
                    videoFinished = true
                }
                try drainAudio()
                return videoQueue.isEmpty && lock.withLock { audioState.pending.isEmpty }
            }
            if drained { break }
            guard ContinuousClock.now < deadline else { throw RoamerError.message("实时编码尾部无法排空") }
            try await Task.sleep(for: .milliseconds(5))
        }
        try writerQueue.sync {
            try checkFailure()
            guard statistics.videoFrames > 0, let writer else {
                throw RoamerError.message("实时录制没有写入视频帧")
            }
            audioReceiver?.finish()
            writer.endSession(atSourceTime: end)
            statistics.droppedVideoFrames = max(0, Int(ceil(seconds * Double(snapshot.framesPerSecond))) - statistics.videoFrames)
            statistics.maxAudioClockErrorSeconds = lock.withLock { audioState.maxClockError }
            statistics.concurrentSurfaceWrites = snapshot.concurrentWrites
            statistics.pixelPoolExhaustions = snapshot.poolExhaustions
            statistics.maxSourceCheckSeconds = sourceCheckLock.withLock { maxSourceCheckSeconds }
        }
        // A cancelled or stalled close must not keep the record command alive.
        let closed = DispatchSemaphore(value: 0)
        try writerQueue.sync {
            guard let writer else { throw RoamerError.message("实时 MOV 没有 writer") }
            writer.finishWriting { closed.signal() }
        }
        let closeDeadline = ContinuousClock.now + .seconds(10)
        while writerQueue.sync(execute: { closed.wait(timeout: .now()) != .success }) {
            try checkFailure()
            guard ContinuousClock.now < closeDeadline else {
                throw RoamerError.message("实时 MOV 结束写入超时")
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        return try writerQueue.sync {
            try checkFailure()
            guard let writer, writer.status == .completed else {
                throw writer?.error ?? RoamerError.message("实时 MOV 未完成")
            }
            return statistics
        }
    }

    func cancel() {
        requestInterruption()
        sourceTimer.cancel()
        sourceQueue.sync {}
        writerQueue.sync {
            event.cancel()
            if writer?.status == .writing { writer?.cancelWriting() }
            lock.withLock {
                audioState.pending.removeAll()
                audioState.queuedFrames = 0
            }
            encoder = nil
            pendingVideo = nil
            videoQueue.removeAll()
            preRoll = nil
        }
    }

    static func offset(_ time: UInt64, from origin: UInt64) -> Double {
        if time >= origin { return Double(AudioConvertHostTimeToNanos(time - origin)) / 1e9 }
        return -Double(AudioConvertHostTimeToNanos(origin - time)) / 1e9
    }

    private static func check(_ status: OSStatus, _ operation: String) throws {
        guard status == noErr else {
            throw RoamerError.message("\(operation)失败：\(status)")
        }
    }
}
