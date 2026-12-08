import AVFoundation
import Foundation
import VideoToolbox

/// One hardware compression session. The MOV writer receives compressed
/// samples, so container interleaving never retains a queue of raw pictures.
final class SimulatorVideoEncoder: @unchecked Sendable {
    // VT output may arrive on its own thread. Sequence numbers preserve submit
    // order, and callbacks never touch the MOV writer or hold raw snapshots.
    private final class Output: @unchecked Sendable {
        private let lock = NSLock()
        private var nextSubmitted = 0
        private var nextOutput = 0
        private var results: [Int: CMReadySampleBuffer<CMSampleBuffer.DynamicContent>] = [:]
        private var failure: Error?
        private var stopped = false
        private var preparation: Result<CVPixelBufferPool, Error>?
        private var drainResult: Result<Void, Error>?

        func didPrepare(_ result: Result<CVPixelBufferPool, Error>) {
            lock.withLock { if !stopped { preparation = result } }
        }

        func takePreparedPool() throws -> CVPixelBufferPool {
            try lock.withLock {
                guard let preparation else { throw RoamerError.message("实时硬件编码器准备已取消") }
                self.preparation = nil
                return try preparation.get()
            }
        }

        func didDrain(_ result: Result<Void, Error>) {
            lock.withLock { drainResult = result }
        }

        func drainCompleted() throws -> Bool {
            try lock.withLock {
                guard let drainResult else { return false }
                try drainResult.get()
                return true
            }
        }

        var outstanding: Int { lock.withLock { nextSubmitted - nextOutput } }

        func reserve() -> Int {
            lock.withLock {
                defer { nextSubmitted += 1 }
                return nextSubmitted
            }
        }

        var canSubmit: Bool { lock.withLock { !stopped && failure == nil } }

        func stop() {
            lock.withLock {
                stopped = true
                preparation = nil
                results.removeAll()
            }
        }

        func fail(_ error: Error) {
            lock.withLock {
                if !stopped, failure == nil { failure = error }
            }
        }

        func store(index: Int, status: OSStatus, flags: VTEncodeInfoFlags, sample: CMSampleBuffer?) {
            lock.withLock {
                guard !stopped, failure == nil else { return }
                if status != noErr {
                    failure = RoamerError.message("实时视频编码失败：\(status)")
                } else if flags.contains(.frameDropped) || sample == nil {
                    failure = RoamerError.message("硬件编码器未输出视频帧")
                } else if let sample {
                    nonisolated(unsafe) let ownedSample = sample
                    results[index] = CMReadySampleBuffer(unsafeBuffer: ownedSample)
                }
            }
        }

        func takeReady() throws -> [CMReadySampleBuffer<CMSampleBuffer.DynamicContent>] {
            try lock.withLock {
                if let failure { throw failure }
                var ready: [CMReadySampleBuffer<CMSampleBuffer.DynamicContent>] = []
                while let sample = results.removeValue(forKey: nextOutput) {
                    nextOutput += 1
                    ready.append(sample)
                }
                return ready
            }
        }
    }

    private let output = Output()
    private let onOutput: @Sendable () -> Void
    var outstanding: Int { output.outstanding }

    // Creation, configuration, submission, drain and invalidation have one
    // owner. Never execute a potentially blocking native call on writerQueue.
    private var session: VTCompressionSession?
    private let nativeQueue: DispatchQueue
    private let closed = DispatchSemaphore(value: 0)

    init(nativeQueue: DispatchQueue = DispatchQueue(label: "roamer.video-encoder"),
         onOutput: @escaping @Sendable () -> Void) {
        self.nativeQueue = nativeQueue
        self.onOutput = onOutput
    }

    func prepare(snapshot: SimulatorFramebufferSnapshot, codec: SimulatorRecordingOptions.Codec,
                 deadline: DispatchTime = .now() + .seconds(10)) throws -> CVPixelBufferPool {
        let width = snapshot.width, height = snapshot.height
        let bitrate = snapshot.averageBitRate, fps = snapshot.framesPerSecond
        let primaries = snapshot.colorPrimaries, transfer = snapshot.transferFunction
        let prepared = DispatchSemaphore(value: 0)
        nativeQueue.async { [self] in
            defer { prepared.signal() }
            guard output.canSubmit else { return }
            output.didPrepare(Result {
                var created: VTCompressionSession?
                try Self.check(VTCompressionSessionCreate(
                    allocator: kCFAllocatorDefault, width: Int32(width), height: Int32(height),
                    codecType: codec == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264,
                    encoderSpecification: [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true] as CFDictionary,
                    imageBufferAttributes: [
                        kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                        kCVPixelBufferWidthKey: width,
                        kCVPixelBufferHeightKey: height,
                        kCVPixelBufferIOSurfacePropertiesKey: [:],
                    ] as CFDictionary,
                    compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &created
                ), "创建实时硬件编码会话")
                guard let created else { throw RoamerError.message("未生成视频编码会话") }
                // Own even a partially configured session until close.
                session = created
                try Self.check(VTSessionSetProperties(created, propertyDictionary: [
                    kVTCompressionPropertyKey_RealTime: true,
                    kVTCompressionPropertyKey_AllowFrameReordering: false,
                    kVTCompressionPropertyKey_MaxFrameDelayCount: 3,
                    kVTCompressionPropertyKey_ExpectedFrameRate: fps,
                    kVTCompressionPropertyKey_AverageBitRate: bitrate,
                    kVTCompressionPropertyKey_DataRateLimits: [max(1, bitrate * 3 / 16), 1],
                    kVTCompressionPropertyKey_ColorPrimaries: primaries,
                    kVTCompressionPropertyKey_TransferFunction: transfer,
                    kVTCompressionPropertyKey_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
                ] as CFDictionary), "设置实时硬件编码参数")
                try Self.check(VTCompressionSessionPrepareToEncodeFrames(created), "预热实时编码器")
                guard let pool = VTCompressionSessionGetPixelBufferPool(created) else {
                    throw RoamerError.message("硬件编码器未提供源像素池")
                }
                return pool
            })
        }
        guard prepared.wait(timeout: deadline) == .success else {
            throw RoamerError.message("实时硬件编码器准备超时")
        }
        return try output.takePreparedPool()
    }

    func submit(_ pixels: CVPixelBuffer, at time: CMTime, duration: CMTime) {
        let index = output.reserve()
        // The snapshot is immutable and independently owned, including while
        // queued for submission. Outstanding submissions remain bounded.
        nonisolated(unsafe) let ownedPixels = pixels
        nativeQueue.async { [self] in
            guard output.canSubmit, let session else { return }
            let output = self.output
            let notify = onOutput
            do {
                try Self.check(VTCompressionSessionEncodeFrame(
                    session, imageBuffer: ownedPixels, presentationTimeStamp: time,
                    duration: duration, frameProperties: nil, infoFlagsOut: nil
                ) { status, flags, sample in
                    output.store(index: index, status: status, flags: flags, sample: sample)
                    notify()
                }, "提交实时视频帧")
            } catch {
                output.fail(error)
                notify()
            }
        }
    }

    func takeReady() throws -> [CMReadySampleBuffer<CMSampleBuffer.DynamicContent>] {
        try output.takeReady()
    }

    func beginDrain() {
        // The writer has submitted its entire finite tail. Native completion
        // follows every queued submission on the same queue.
        nativeQueue.async { [self] in
            guard output.canSubmit, let session else { return }
            let result = Result {
                try Self.check(VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid),
                               "排空实时视频编码器")
            }
            output.didDrain(result)
            onOutput()
        }
    }

    func drainCompleted() throws -> Bool {
        try output.drainCompleted()
    }

    /// Called once by the movie after detaching the encoder. The queue retains
    /// ownership through native teardown, even if the external service stalls.
    /// A timeout is an explicit cleanup failure, never a completed recording.
    func close(deadline: DispatchTime = .now() + .seconds(10)) throws {
        output.stop()
        nativeQueue.async { [self] in
            if let session { VTCompressionSessionInvalidate(session) }
            session = nil
            closed.signal()
        }
        guard closed.wait(timeout: deadline) == .success else {
            throw RoamerError.message("实时硬件编码器释放超时")
        }
    }

    private static func check(_ status: OSStatus, _ operation: String) throws {
        guard status == noErr else {
            throw RoamerError.message("\(operation)失败：\(status)")
        }
    }
}
