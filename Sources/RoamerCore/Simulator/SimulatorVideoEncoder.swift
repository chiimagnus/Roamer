import AVFoundation
import Foundation
import VideoToolbox

/// One hardware compression session. The MOV writer receives compressed
/// samples, so container interleaving never retains a queue of raw pictures.
final class SimulatorVideoEncoder {
    private final class Output: @unchecked Sendable {
        private let lock = NSLock()
        private var result: Result<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>, Error>?

        func store(status: OSStatus, flags: VTEncodeInfoFlags, sample: CMSampleBuffer?) {
            lock.withLock {
                if status != noErr {
                    result = .failure(RoamerError.message("实时视频编码失败：\(status)"))
                } else if flags.contains(.frameDropped) || sample == nil {
                    result = .failure(RoamerError.message("硬件编码器未输出视频帧"))
                } else if let sample {
                    // The callback delivers completed, immutable compressed data.
                    nonisolated(unsafe) let ownedSample = sample
                    result = .success(CMReadySampleBuffer(unsafeBuffer: ownedSample))
                }
            }
        }

        func take() throws -> CMReadySampleBuffer<CMSampleBuffer.DynamicContent> {
            try lock.withLock {
                guard let result else {
                    throw RoamerError.message("硬件编码完成后缺少视频样本")
                }
                return try result.get()
            }
        }
    }

    private let session: VTCompressionSession

    init(snapshot: SimulatorFramebufferSnapshot, codec: SimulatorRecordingOptions.Codec) throws {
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
                kVTCompressionPropertyKey_MaxFrameDelayCount: 0,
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

    func encode(_ pixels: CVPixelBuffer, at time: CMTime, duration: CMTime) throws
        -> CMReadySampleBuffer<CMSampleBuffer.DynamicContent> {
        let output = Output()
        try Self.check(VTCompressionSessionEncodeFrame(
            session, imageBuffer: pixels, presentationTimeStamp: time,
            duration: duration, frameProperties: nil, infoFlagsOut: nil
        ) { status, flags, sample in
            output.store(status: status, flags: flags, sample: sample)
        }, "提交实时视频帧")
        // Complete only this frame. The owned pixel can be recycled after
        // this returns; there is no dependency on movie writer readiness.
        try Self.check(VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: time),
                       "完成实时视频帧")
        return try output.take()
    }

    private static func check(_ status: OSStatus, _ operation: String) throws {
        guard status == noErr else {
            throw RoamerError.message("\(operation)失败：\(status)")
        }
    }
}
