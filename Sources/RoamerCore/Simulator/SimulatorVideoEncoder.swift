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
        private var results: [Int: Result<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>, Error>] = [:]
        private var drainResult: Result<Void, Error>?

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

        func store(index: Int, status: OSStatus, flags: VTEncodeInfoFlags, sample: CMSampleBuffer?) {
            lock.withLock {
                if status != noErr {
                    results[index] = .failure(RoamerError.message("实时视频编码失败：\(status)"))
                } else if flags.contains(.frameDropped) || sample == nil {
                    results[index] = .failure(RoamerError.message("硬件编码器未输出视频帧"))
                } else if let sample {
                    nonisolated(unsafe) let ownedSample = sample
                    results[index] = .success(CMReadySampleBuffer(unsafeBuffer: ownedSample))
                }
            }
        }

        func takeReady() throws -> [CMReadySampleBuffer<CMSampleBuffer.DynamicContent>] {
            try lock.withLock {
                var ready: [CMReadySampleBuffer<CMSampleBuffer.DynamicContent>] = []
                while let result = results.removeValue(forKey: nextOutput) {
                    nextOutput += 1
                    ready.append(try result.get())
                }
                return ready
            }
        }
    }

    private let output = Output()
    private let onOutput: @Sendable () -> Void
    var outstanding: Int { output.outstanding }

    private let session: VTCompressionSession

    init(snapshot: SimulatorFramebufferSnapshot, codec: SimulatorRecordingOptions.Codec,
         onOutput: @escaping @Sendable () -> Void) throws {
        self.onOutput = onOutput
        var session: VTCompressionSession?
        try Self.check(VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault, width: Int32(snapshot.width), height: Int32(snapshot.height),
            codecType: codec == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264,
            encoderSpecification: [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true] as CFDictionary,
            imageBufferAttributes: nil, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &session
        ), "创建实时硬件编码会话")
        guard let session else { throw RoamerError.message("未生成视频编码会话") }
        self.session = session
        let bitrate = snapshot.averageBitRate
        do {
            try Self.check(VTSessionSetProperties(session, propertyDictionary: [
                kVTCompressionPropertyKey_RealTime: true,
                kVTCompressionPropertyKey_AllowFrameReordering: false,
                kVTCompressionPropertyKey_MaxFrameDelayCount: 3,
                kVTCompressionPropertyKey_ExpectedFrameRate: snapshot.framesPerSecond,
                kVTCompressionPropertyKey_AverageBitRate: bitrate,
                kVTCompressionPropertyKey_DataRateLimits: [max(1, bitrate * 3 / 16), 1],
                kVTCompressionPropertyKey_ColorPrimaries: snapshot.colorPrimaries,
                kVTCompressionPropertyKey_TransferFunction: snapshot.transferFunction,
                kVTCompressionPropertyKey_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
            ] as CFDictionary), "设置实时硬件编码参数")
            try Self.check(VTCompressionSessionPrepareToEncodeFrames(session), "预热实时编码器")
        } catch {
            VTCompressionSessionInvalidate(session)
            throw error
        }
    }

    deinit { VTCompressionSessionInvalidate(session) }

    func submit(_ pixels: CVPixelBuffer, at time: CMTime, duration: CMTime) throws {
        let index = output.reserve()
        let output = self.output
        let notify = onOutput
        try Self.check(VTCompressionSessionEncodeFrame(
            session, imageBuffer: pixels, presentationTimeStamp: time,
            duration: duration, frameProperties: nil, infoFlagsOut: nil
        ) { status, flags, sample in
            output.store(index: index, status: status, flags: flags, sample: sample)
            notify()
        }, "提交实时视频帧")
    }

    func takeReady() throws -> [CMReadySampleBuffer<CMSampleBuffer.DynamicContent>] {
        try output.takeReady()
    }

    func beginDrain() {
        // Submission has ended. The drain owns the encoder until the native
        // call returns; it cannot block the movie writer or its cancellation.
        DispatchQueue.global(qos: .userInitiated).async { [self] in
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

    private static func check(_ status: OSStatus, _ operation: String) throws {
        guard status == noErr else {
            throw RoamerError.message("\(operation)失败：\(status)")
        }
    }
}
