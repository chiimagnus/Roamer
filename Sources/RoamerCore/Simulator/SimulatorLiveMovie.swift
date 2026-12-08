import AVFoundation
import CoreAudio
import Foundation
import VideoToolbox

/// One writer, one time origin, no pre-encoded intermediate video. Audio
/// delivery is bounded and nonblocking with respect to the encoder. Native
/// frame notifications capture on frameQueue; only immutable owned pixels
/// cross to writerQueue. HAL samples and native frames share the host clock.
final class SimulatorLiveMovie: @unchecked Sendable {
    struct Statistics: Codable, Equatable, Sendable {
        var firstVideoHostTime: UInt64?
        var firstVideoOffsetSeconds: Double?
        var videoFrames = 0
        var sourceNotifications = 0
        var captureQueueDrops = 0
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
        var framesPending: [TimedFrame] = []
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
    let frameQueue = DispatchQueue(label: "roamer.live-frame")
    private let writerQueue = DispatchQueue(label: "roamer.live-movie")
    private let lock = NSLock()
    private let ready = DispatchSemaphore(value: 0)
    private let preRollReady = DispatchSemaphore(value: 0)
    // Owned exclusively by frameQueue. Keep actual preceding frames until the
    // first HAL timestamp is known; tiny recordings must not await a later frame.
    private var preRoll: [SimulatorFramebufferSnapshot.Frame] = []
    private var capturePool: CVPixelBufferPool?
    private var primed = false
    private var lastCaptureTime: UInt64?
    private var lastSlot = -1
    private var sourceNotifications = 0
    private var captureQueueDrops = 0
    private var maxSnapshotSeconds = 0.0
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
    private var pendingVideo: TimedFrame?
    private var videoQueue: [CMReadySampleBuffer<CMSampleBuffer.DynamicContent>] = []
    private var isReady = false
    private var finalizing = false
    private var videoFinished = false
    private var audioFinished = false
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
        let (encoder, description) = try writerQueue.sync {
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
            let encoder = SimulatorVideoEncoder { [weak self] in
                self?.event.add(data: 1)
            }
            self.encoder = encoder
            return (encoder, description)
        }
        let pool = try encoder.prepare(snapshot: snapshot, codec: options.codec)
        try writerQueue.sync {
            try checkFailure()
            let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)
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
        }
        try frameQueue.sync {
            capturePool = pool
            try capturePreRoll()
        }
        guard preRollReady.wait(timeout: .now() + .seconds(5)) == .success else {
            throw RoamerError.message("等待 Simulator 原生首帧超时")
        }
        try checkFailure()
    }

    /// Called only from the tap's serial callback. The CMSampleBuffer owns
    /// a copy of the audio before the HAL returns/reuses the AudioBufferList.
    func enqueueAudio(
        _ buffers: UnsafePointer<AudioBufferList>, frames: UInt64, halFrames: UInt64,
        startingFrame: UInt64, hostTime: UInt64
    ) throws {
        try checkFailure()
        guard let audioDescription, sampleRate > 0, frames > 0, halFrames >= frames,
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
        let first = try lock.withLock {
            guard !audioState.interrupted, audioState.failure == nil, !audioState.ended,
                  audioState.frames == startingFrame else {
                throw RoamerError.message("实时音频源的连续帧计数已失效")
            }
            guard audioState.queuedFrames + frames <= UInt64(sampleRate) * 2 else {
                throw RoamerError.message("实时编码无法跟上音频，已达到两秒待写入上限")
            }
            let first = audioState.origin == nil
            let origin = audioState.origin ?? hostTime
            let clockError = abs(Self.offset(hostTime, from: origin) - time.seconds)
            // A whole missing buffer is a real discontinuity, not encoder lag.
            guard hostTime >= origin, clockError <= max(0.020, Double(halFrames) / Double(sampleRate) * 2) else {
                throw RoamerError.message("HAL 音频时钟不连续：\(clockError) s")
            }
            audioState.origin = origin
            audioState.maxClockError = max(audioState.maxClockError, clockError)
            audioState.frames += frames
            audioState.queuedFrames += frames
            audioState.pending.append(readySample)
            return first
        }
        if first {
            frameQueue.async { [weak self] in self?.primeFromAudio() }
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
        preRollReady.signal()
    }

    private func checkFailure() throws {
        try lock.withLock {
            if let failure = audioState.failure { throw RoamerError.message(failure) }
            if audioState.interrupted { throw RoamerError.message("实时录制已被中断") }
        }
    }

    // Called on the native callback queue, not on the audio or encoder queue.
    func frameArrived() {
        guard capturePool != nil else { return }
        do {
            try checkFailure()
            sourceNotifications += 1
            let state = lock.withLock { (audioState.origin, audioState.ended) }
            guard let origin = state.0 else {
                try capturePreRoll()
                return
            }
            try primeVideo(origin: origin)
            guard !state.1 else { return }
            let now = AudioGetCurrentHostTime()
            let elapsed = Self.offset(now, from: origin)
            guard elapsed >= 0, elapsed < duration else { return }
            let slot = Int((elapsed + 0.5 / snapshot.sourceRefreshRate) * Double(snapshot.framesPerSecond))
            // At native cadence every distinct frame notification is eligible.
            // At a lower cadence use the nearest target time slot, with source
            // period tolerance so callback jitter does not halve the frame rate.
            if snapshot.framesPerSecond < Int(snapshot.sourceRefreshRate.rounded()) {
                // A slot at the exact end of the requested interval is outside
                // that interval, even if callback jitter places it just before.
                guard slot > lastSlot,
                      slot < Int(ceil(duration * Double(snapshot.framesPerSecond))) else { return }
            }
            guard lock.withLock({ audioState.framesPending.count < 8 }) else {
                captureQueueDrops += 1
                try checkCaptureProgress(now: now)
                return
            }
            guard let frame = try captureSnapshot() else {
                try checkCaptureProgress(now: now)
                return
            }
            let offset = Self.offset(frame.hostTime, from: origin)
            guard offset >= 0, offset < duration, lastCaptureTime != frame.hostTime else { return }
            let time = CMTime(seconds: offset, preferredTimescale: sampleRate)
            guard time > .zero else { return }
            try enqueueVideo(frame, at: time)
            lastSlot = slot
        } catch {
            fail(error)
        }
    }

    private func checkCaptureProgress(now: UInt64) throws {
        // Notifications arriving without usable snapshots indicate pipeline
        // failure. No notification on an unchanged, valid surface is not.
        if let lastCaptureTime, Self.offset(now, from: lastCaptureTime) > 5 {
            throw RoamerError.message("Simulator 原生帧持续到达但五秒内无法采集")
        }
    }

    private func captureSnapshot() throws -> SimulatorFramebufferSnapshot.Frame? {
        let start = AudioGetCurrentHostTime()
        guard let capturePool else { throw RoamerError.message("录制源像素池尚未准备") }
        let frame = try snapshot.capture(using: capturePool)
        maxSnapshotSeconds = max(maxSnapshotSeconds, Self.offset(AudioGetCurrentHostTime(), from: start))
        return frame
    }

    private func capturePreRoll() throws {
        guard let frame = try captureSnapshot() else { return }
        let wasEmpty = preRoll.isEmpty
        preRoll.append(frame)
        if preRoll.count > 4 { preRoll.removeFirst() }
        if wasEmpty { preRollReady.signal() }
    }

    private func primeFromAudio() {
        do {
            try checkFailure()
            if let origin = lock.withLock({ audioState.origin }) {
                try primeVideo(origin: origin)
            }
        } catch { fail(error) }
    }

    private func primeVideo(origin: UInt64) throws {
        guard !primed else { return }
        // The frame already displayed at the first audio sample is the correct
        // initial image, including when the entire clip is shorter than a frame.
        // The pre-roll is refreshed by native notifications while HAL starts.
        let preceding = preRoll.last(where: { $0.hostTime <= origin })
        let first = preceding ?? preRoll.first
        guard let first else { throw RoamerError.message("音频开始时没有实际 Simulator 预滚动帧") }
        let offset = Self.offset(first.hostTime, from: origin)
        let tolerance = max(2 / snapshot.sourceRefreshRate, 1 / Double(snapshot.framesPerSecond))
        var valid = abs(offset) <= tolerance
        if !valid, offset < 0 {
            try checkSource()
            valid = try snapshot.isUnchanged(first)
        }
        guard valid, offset < duration else {
            throw RoamerError.message("Simulator 首帧与音频原点不重合：\(offset)s")
        }
        let time = CMTime(seconds: max(0, offset), preferredTimescale: sampleRate)
        try enqueueVideo(first, at: time)
        preRoll.removeAll()
        primed = true
        lastSlot = 0
    }

    private func enqueueVideo(_ frame: SimulatorFramebufferSnapshot.Frame, at time: CMTime) throws {
        let pending = TimedFrame(pixels: frame.pixels, time: time, hostTime: frame.hostTime)
        let accepted = try lock.withLock {
            guard !audioState.interrupted, audioState.failure == nil else {
                throw RoamerError.message("录制已终止")
            }
            guard audioState.framesPending.count < 8 else { return false }
            audioState.framesPending.append(pending)
            return true
        }
        if accepted {
            lastCaptureTime = frame.hostTime
            event.add(data: 1)
        } else {
            captureQueueDrops += 1
        }
    }

    private func process() {
        guard !finalizing else { return }
        do {
            try checkFailure()
            guard let origin = lock.withLock({ audioState.origin }) else { return }
            try drainVideo()
            try drainAudio()
            try consumeFrames(origin: origin)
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

    func fail(_ error: Error) {
        let reason = String(describing: error)
        let notify = lock.withLock {
            guard audioState.failure == nil, !audioState.interrupted else { return false }
            audioState.failure = reason
            return true
        }
        ready.signal()
        preRollReady.signal()
        if notify { onFailure(reason) }
    }

    private func checkSource() throws {
        try sourceCheckLock.withLock {
            let start = AudioGetCurrentHostTime()
            try sourceCheck()
            maxSourceCheckSeconds = max(maxSourceCheckSeconds, Self.offset(AudioGetCurrentHostTime(), from: start))
        }
    }

    private func consumeFrames(origin: UInt64, before end: CMTime? = nil) throws {
        guard let encoder else { throw RoamerError.message("实时录制没有视频编码器") }
        // Capture has stopped at finish. The remaining raw frames are already
        // bounded by the snapshot pool and input queue. Do not wait for an
        // encoder callback before submitting the finite tail and requesting
        // native completion: the encoder may still be buffering output.
        while (end != nil || encoder.outstanding < 5),
              let frame = lock.withLock({ () -> TimedFrame? in
                  guard let first = audioState.framesPending.first else { return nil }
                  // A video frame cannot commit a duration beyond accepted PCM:
                  // an immediate SIGUSR1 may freeze that audio boundary.
                  let audioEnd = CMTime(value: Int64(audioState.frames), timescale: sampleRate)
                  guard end != nil || first.time < audioEnd else { return nil }
                  return audioState.framesPending.removeFirst()
              }) {
            if let end, frame.time >= end { continue }
            guard videoQueue.count < snapshot.framesPerSecond * 2 else {
                throw RoamerError.message("实时 MOV 写入无法跟上视频，已达到两秒压缩样本上限")
            }
            if let previous = pendingVideo {
                guard frame.time > previous.time else { continue }
                try queueVideo(previous, until: frame.time)
            } else {
                statistics.firstVideoHostTime = frame.hostTime
                statistics.firstVideoOffsetSeconds = Self.offset(frame.hostTime, from: origin)
            }
            pendingVideo = frame
            // Prevent a full compressed queue from waiting until all pending
            // snapshots have been encoded before attempting container writes.
            try drainVideo()
            try drainAudio()
        }
    }

    private func queueVideo(_ frame: TimedFrame, until end: CMTime) throws {
        guard end > frame.time else { return }
        guard let encoder else { throw RoamerError.message("实时录制没有视频编码器") }
        encoder.submit(frame.pixels, at: frame.time, duration: end - frame.time)
    }

    private func drainVideo() throws {
        guard let videoReceiver, let encoder else { throw RoamerError.message("实时录制没有视频输入") }
        videoQueue.append(contentsOf: try encoder.takeReady())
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
        guard !audioFinished else { return }
        while let sample = lock.withLock({ audioState.pending.first }) {
            guard try audioReceiver.appendImmediately(sample) else { return }
            lock.withLock {
                audioState.queuedFrames -= UInt64(sample.sampleCount)
                audioState.pending.removeFirst()
            }
        }
        // Each track announces EOF as soon as its own source and pending
        // samples are exhausted. AVAssetWriter may hold the other track
        // back while waiting for interleaving data from an unfinished input.
        if lock.withLock({ audioState.ended && audioState.pending.isEmpty }) {
            audioReceiver.finish()
            audioFinished = true
        }
    }

    /// Audio has stopped before finish. No post-recording re-encoding, only
    /// drain bounded in-flight samples and close the same MOV container.
    func finish(atFrameCount frames: UInt64) async throws -> Statistics {
        guard frames > 0, frames <= UInt64(Int64.max), sampleRate > 0,
              lock.withLock({ audioState.ended && audioState.frames == frames }) else {
            throw RoamerError.message("实时录制终点必须是已接收的整数 PCM 样本数")
        }
        let end = CMTime(value: Int64(frames), timescale: sampleRate)
        let deadline = ContinuousClock.now + .seconds(10)
        sourceTimer.cancel()
        stopFrameCapture()
        try sourceQueue.sync { try checkSource() }
        try writerQueue.sync {
            try checkFailure()
            finalizing = true
            event.cancel()
            guard let origin = lock.withLock({ audioState.ended ? audioState.origin : nil }),
                  let writer, writer.status == .writing, let encoder else {
                throw RoamerError.message("实时录制没有可结束的音画会话")
            }
            try consumeFrames(origin: origin, before: end)
            guard let last = pendingVideo, last.time < end else {
                throw RoamerError.message("实时录制没有可结束的视频帧")
            }
            try queueVideo(last, until: end)
            pendingVideo = nil
            // Both producers have stopped, so the entire finite tail has
            // been submitted. Drain exactly once after the last submission.
            encoder.beginDrain()
        }
        while true {
            let drained = try writerQueue.sync {
                try checkFailure()
                guard let encoder else {
                    throw RoamerError.message("实时录制没有编码会话")
                }
                try drainVideo()
                if !videoFinished, try encoder.drainCompleted(),
                   encoder.outstanding == 0, videoQueue.isEmpty {
                    videoReceiver?.finish()
                    videoFinished = true
                }
                try drainAudio()
                return videoFinished && audioFinished
            }
            if drained { break }
            guard ContinuousClock.now < deadline else {
                let detail = try writerQueue.sync {
                    let queues = lock.withLock { (audioState.pending.count, audioState.queuedFrames, audioState.framesPending.count) }
                    let done = try encoder?.drainCompleted() ?? false
                    return [
                        "encoderDrained=\(done)",
                        "outstanding=\(encoder?.outstanding ?? -1) framesPending=\(queues.2)",
                        "videoQueued=\(videoQueue.count) videoFinished=\(videoFinished) writtenVideo=\(statistics.videoFrames)",
                        "audioPending=\(queues.0) audioFrames=\(queues.1) audioFinished=\(audioFinished)",
                        "writerStatus=\(writer?.status.rawValue ?? -1)",
                    ].joined(separator: " ")
                }
                throw RoamerError.message("实时编码尾部无法排空: \(detail)")
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        try writerQueue.sync {
            try checkFailure()
            guard statistics.videoFrames > 0, let writer else {
                throw RoamerError.message("实时录制没有写入视频帧")
            }
            writer.endSession(atSourceTime: end)
            statistics.droppedVideoFrames = max(0, Int(ceil(end.seconds * Double(snapshot.framesPerSecond))) - statistics.videoFrames)
            statistics.maxAudioClockErrorSeconds = lock.withLock { audioState.maxClockError }
            let capture = frameQueue.sync {
                (snapshot.concurrentWrites, snapshot.poolExhaustions,
                 sourceNotifications, captureQueueDrops, maxSnapshotSeconds)
            }
            statistics.concurrentSurfaceWrites = capture.0
            statistics.pixelPoolExhaustions = capture.1
            statistics.sourceNotifications = capture.2
            statistics.captureQueueDrops = capture.3
            statistics.maxSnapshotSeconds = capture.4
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
        let result = try writerQueue.sync {
            try checkFailure()
            guard let writer, writer.status == .completed, let encoder else {
                throw writer?.error ?? RoamerError.message("实时 MOV 未完成")
            }
            self.encoder = nil
            return (statistics, encoder)
        }
        try result.1.close()
        try checkFailure()
        return result.0
    }

    private func stopFrameCapture() {
        frameQueue.sync {
            capturePool = nil
            preRoll.removeAll()
            snapshot.releaseCachedFrame()
        }
    }

    func cancel() throws {
        requestInterruption()
        sourceTimer.cancel()
        sourceQueue.sync {}
        stopFrameCapture()
        let detached = writerQueue.sync {
            event.cancel()
            if writer?.status == .writing { writer?.cancelWriting() }
            lock.withLock {
                audioState.pending.removeAll()
                audioState.queuedFrames = 0
                audioState.framesPending.removeAll()
            }
            pendingVideo = nil
            videoQueue.removeAll()
            let detached = encoder
            encoder = nil
            return detached
        }
        try detached?.close()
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
