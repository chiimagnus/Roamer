import AVFoundation
import Foundation
import VideoToolbox

final class SimulatorRecordingMuxer: @unchecked Sendable {
    struct VideoInfo: Codable, Equatable, Sendable {
        let width: Int
        let height: Int
        let codec: String
        let nominalFrameRate: Float
        let estimatedBitRate: Float
    }

    struct MediaInfo: Equatable, Sendable {
        let durationSeconds: Double
        let videoTrackCount: Int
        let audioTrackCount: Int
        let fileBytes: Int
        let video: VideoInfo?
    }

    private let lock = NSLock()
    private var exportTask: Task<Void, Error>?
    private var interruptionRequested = false

    func mux(
        videoURL: URL,
        audioURL: URL,
        outputURL: URL,
        videoTrimStartSeconds: Double,
        durationSeconds: Double,
        options: SimulatorRecordingOptions
    ) async throws -> MediaInfo {
        try checkInterruption()
        guard !FileManager.default.fileExists(atPath: outputURL.path) else {
            throw RoamerError.message("最终 recording 文件已存在：\(outputURL.path)")
        }
        let videoAsset = AVURLAsset(url: videoURL)
        let audioAsset = AVURLAsset(url: audioURL)
        guard let sourceVideoTrack = try await videoAsset.loadTracks(
            withMediaType: .video
        ).first else {
            throw RoamerError.message("raw video 缺少 video track")
        }
        guard let sourceAudioTrack = try await audioAsset.loadTracks(
            withMediaType: .audio
        ).first else {
            throw RoamerError.message("raw audio 缺少 audio track")
        }
        let sourceVideoTransform = try await sourceVideoTrack.load(.preferredTransform)
        let videoRange = try await sourceVideoTrack.load(.timeRange)
        let audioRange = try await sourceAudioTrack.load(.timeRange)
        // A container duration can include an empty edit or a longer track.
        // Validate the actual two source tracks against the shared clock.
        guard videoRange.start.seconds <= videoTrimStartSeconds,
              audioRange.start.seconds <= 0 else {
            throw RoamerError.message("原始媒体起点不能覆盖同步时间窗")
        }
        try Self.validateWindow(
            videoDurationSeconds: videoRange.end.seconds,
            audioDurationSeconds: audioRange.end.seconds,
            videoTrimStartSeconds: videoTrimStartSeconds,
            durationSeconds: durationSeconds
        )

        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ), let audioTrack = composition.addMutableTrack(
            withMediaType: .audio,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw RoamerError.message("无法创建 A/V composition track")
        }

        let timescale: CMTimeScale = 1_000_000_000
        let trimStart = CMTime(
            seconds: videoTrimStartSeconds,
            preferredTimescale: timescale
        )
        let duration = CMTime(
            seconds: durationSeconds,
            preferredTimescale: timescale
        )
        try videoTrack.insertTimeRange(
            CMTimeRange(start: trimStart, duration: duration),
            of: sourceVideoTrack,
            at: .zero
        )
        videoTrack.preferredTransform = sourceVideoTransform
        try audioTrack.insertTimeRange(
            CMTimeRange(start: .zero, duration: duration),
            of: sourceAudioTrack,
            at: .zero
        )

        let sourceSize = try await sourceVideoTrack.load(.naturalSize)
        let audioFormat = try await sourceAudioTrack.load(.formatDescriptions).first
        try checkInterruption()

        let task = Task {
            try Task.checkCancellation()
            if options.native {
                guard let exporter = AVAssetExportSession(
                    asset: composition,
                    presetName: AVAssetExportPresetPassthrough
                ) else {
                    throw RoamerError.message("AVFoundation 无法创建 passthrough export session")
                }
                exporter.shouldOptimizeForNetworkUse = false
                try await exporter.export(to: outputURL, as: .mov)
            } else {
                try await Self.encodeCompact(
                    composition: composition, videoTrack: videoTrack, audioTrack: audioTrack,
                    sourceSize: sourceSize, sourceTransform: sourceVideoTransform,
                    audioFormat: audioFormat, duration: duration,
                    options: options, outputURL: outputURL
                )
            }
        }
        let shouldCancel = lock.withLock {
            exportTask = task
            return interruptionRequested
        }
        if shouldCancel {
            task.cancel()
        }
        defer {
            lock.withLock { exportTask = nil }
        }

        do {
            try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                requestInterruption()
            }
        } catch {
            if lock.withLock({ interruptionRequested }) || Task.isCancelled || error is CancellationError {
                throw RoamerError.message("Simulator A/V mux 已被中断")
            }
            throw RoamerError.message("Simulator A/V mux 失败：\(error)")
        }

        try checkInterruption()
        let info = try await Self.inspect(outputURL)
        guard info.videoTrackCount > 0, info.audioTrackCount > 0 else {
            throw RoamerError.message("最终 recording 缺少 video 或 audio track")
        }
        // Decode actual media rather than treating a track table as a movie.
        let asset = AVURLAsset(url: outputURL)
        guard let outputVideo = try await asset.loadTracks(withMediaType: .video).first,
              let audio = try await asset.loadTracks(withMediaType: .audio).first,
              let video = info.video else {
            throw RoamerError.message("最终 recording 缺少可读音画")
        }
        let outputVideoRange = try await outputVideo.load(.timeRange)
        let outputAudioRange = try await audio.load(.timeRange)
        let audioFormats = try await audio.load(.formatDescriptions)
        guard let audioDescription = audioFormats.first.flatMap({
            CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee
        }), audioDescription.mSampleRate > 0,
            video.nominalFrameRate.isFinite, video.nominalFrameRate > 0 else {
            throw RoamerError.message("最终 recording 媒体格式无效")
        }
        let frameTolerance = 1 / Double(video.nominalFrameRate) + 0.000_001
        let audioTolerance = 1 / audioDescription.mSampleRate + 0.000_001
        guard abs(outputVideoRange.start.seconds) <= frameTolerance,
              abs(outputVideoRange.end.seconds - durationSeconds) <= frameTolerance,
              abs(outputAudioRange.start.seconds) <= audioTolerance,
              abs(outputAudioRange.end.seconds - durationSeconds) <= audioTolerance,
              abs(info.durationSeconds - durationSeconds) <= frameTolerance else {
            throw RoamerError.message("最终 recording 未覆盖预期同步时间窗")
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        _ = try await generator.image(at: .zero)
        _ = try await generator.image(at: CMTime(
            seconds: max(0, outputVideoRange.end.seconds - frameTolerance),
            preferredTimescale: 1_000_000_000
        ))
        let reader = try AVAssetReader(asset: asset)
        let audioOutput = AVAssetReaderTrackOutput(
            track: audio, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM]
        )
        let audioProvider = reader.outputProvider(for: audioOutput)
        try reader.start()
        defer { reader.cancelReading() }
        guard try await audioProvider.next() != nil else {
            throw RoamerError.message("最终 recording 无法解码音频")
        }
        try checkInterruption()
        return info
    }

    private static func encodeCompact(
        composition: AVMutableComposition,
        videoTrack: AVCompositionTrack,
        audioTrack: AVCompositionTrack,
        sourceSize: CGSize,
        sourceTransform: CGAffineTransform,
        audioFormat: CMFormatDescription?,
        duration: CMTime,
        options: SimulatorRecordingOptions,
        outputURL: URL
    ) async throws {
        guard let maximumWidth = options.maximumWidth,
              let maximumHeight = options.maximumHeight,
              let fps = options.framesPerSecond,
              let bitrate = options.averageBitRate else {
            throw RoamerError.message("轻量录制配置不完整")
        }
        let bounds = CGRect(origin: .zero, size: sourceSize).applying(sourceTransform)
        guard bounds.width.isFinite, bounds.height.isFinite,
              bounds.width >= 2, bounds.height >= 2 else {
            throw RoamerError.message("原始视频尺寸无效")
        }
        let scale = min(1, CGFloat(maximumWidth) / bounds.width,
                        CGFloat(maximumHeight) / bounds.height)
        let width = Int(bounds.width * scale / 2) * 2
        let height = Int(bounds.height * scale / 2) * 2
        guard width >= 2, height >= 2 else {
            throw RoamerError.message("保持比例后的输出尺寸不足两个像素")
        }

        var layer = AVVideoCompositionLayerInstruction.Configuration(assetTrack: videoTrack)
        layer.setTransform(
            sourceTransform
                .concatenating(CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))
                .concatenating(CGAffineTransform(scaleX: CGFloat(width) / bounds.width,
                                                 y: CGFloat(height) / bounds.height)),
            at: .zero
        )
        let instruction = AVVideoCompositionInstruction(configuration: .init(
            backgroundColor: nil, enablePostProcessing: false,
            layerInstructions: [AVVideoCompositionLayerInstruction(configuration: layer)],
            requiredSourceSampleDataTrackIDs: [],
            timeRange: CMTimeRange(start: .zero, duration: duration)
        ))
        var config = try await AVVideoComposition.Configuration(
            for: composition, prototypeInstruction: instruction
        )
        config.instructions = [instruction]
        config.renderSize = CGSize(width: width, height: height)
        config.frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps))
        config.sourceTrackIDForFrameTiming = kCMPersistentTrackID_Invalid
        let videoComposition = AVVideoComposition(configuration: config)

        let reader = try AVAssetReader(asset: composition)
        reader.timeRange = CMTimeRange(start: .zero, duration: duration)
        let videoOutput = AVAssetReaderVideoCompositionOutput(
            videoTracks: [videoTrack],
            videoSettings: [
                kCVPixelBufferPixelFormatTypeKey as String:
                    kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            ]
        )
        videoOutput.videoComposition = videoComposition
        let audioOutput = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: nil)
        let videoProvider = reader.outputProvider(for: videoOutput)
        let audioProvider = reader.outputProvider(for: audioOutput)

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)
        let settings: [String: Any] = [
            AVVideoCodecKey: options.codec == .hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                // AverageBitRate is a long-term soft target. Bound short bursts
                // to 150% of the target over one second, in bytes.
                kVTCompressionPropertyKey_DataRateLimits as String: [max(1, bitrate * 3 / 16), 1],
                AVVideoExpectedSourceFrameRateKey: fps,
            ],
        ]
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
            throw RoamerError.message("当前设备不支持所请求的视频编码设置")
        }
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let audioInput = AVAssetWriterInput(
            mediaType: .audio, outputSettings: nil, sourceFormatHint: audioFormat
        )
        let videoReceiver = writer.inputReceiver(for: videoInput)
        let audioReceiver = writer.inputReceiver(for: audioInput)
        try Task.checkCancellation()
        try reader.start()
        do {
            try writer.start()
        } catch {
            reader.cancelReading()
            throw error
        }
        writer.startSession(atSourceTime: .zero)

        // Interleave bounded pending samples rather than blocking one input
        // on the other's readiness. Both providers stay in one isolation domain.
        do {
            var videoSample = try await videoProvider.next()
            var audioSample = try await audioProvider.next()
            var videoFinished = false
            var audioFinished = false
            var lastProgress = ContinuousClock.now
            while !videoFinished || !audioFinished {
                try Task.checkCancellation()
                var progressed = false
                if !videoFinished {
                    if let sample = videoSample {
                        if try videoReceiver.appendImmediately(sample) {
                            videoSample = try await videoProvider.next()
                            progressed = true
                        }
                    } else {
                        videoReceiver.finish()
                        videoFinished = true
                        progressed = true
                    }
                }
                if !audioFinished {
                    if let sample = audioSample {
                        if try audioReceiver.appendImmediately(sample) {
                            audioSample = try await audioProvider.next()
                            progressed = true
                        }
                    } else {
                        audioReceiver.finish()
                        audioFinished = true
                        progressed = true
                    }
                }
                if progressed {
                    lastProgress = .now
                } else {
                    guard writer.status == .writing else {
                        throw writer.error ?? RoamerError.message("视频编码意外停止")
                    }
                    guard lastProgress.duration(to: .now) < .seconds(30) else {
                        throw RoamerError.message("视频编码 30 秒无写入进展")
                    }
                    try await Task.sleep(for: .milliseconds(5))
                }
            }
            try Task.checkCancellation()
            writer.endSession(atSourceTime: duration)
            await writer.finishWriting()
            try Task.checkCancellation()
            guard writer.status == .completed else {
                throw writer.error ?? RoamerError.message("视频编码未完成")
            }
        } catch {
            reader.cancelReading()
            if writer.status == .writing { writer.cancelWriting() }
            throw error
        }
    }

    func requestInterruption() {
        let task = lock.withLock {
            interruptionRequested = true
            return exportTask
        }
        task?.cancel()
    }

    private func checkInterruption() throws {
        if Task.isCancelled || lock.withLock({ interruptionRequested }) {
            throw RoamerError.message("Simulator A/V mux 已被中断")
        }
    }

    static func inspect(_ url: URL) async throws -> MediaInfo {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw RoamerError.message("媒体文件不存在：\(url.path)")
        }
        let asset = AVURLAsset(url: url)
        async let loadedDuration = asset.load(.duration)
        async let loadedVideoTracks = asset.loadTracks(withMediaType: .video)
        async let loadedAudioTracks = asset.loadTracks(withMediaType: .audio)
        let durationTime = try await loadedDuration
        let videoTracks = try await loadedVideoTracks
        let audioTracks = try await loadedAudioTracks
        let duration = CMTimeGetSeconds(durationTime)
        guard duration.isFinite, duration > 0 else {
            throw RoamerError.message("媒体文件时长无效：\(url.path)")
        }
        var video: VideoInfo?
        if let track = videoTracks.first {
            let size = try await track.load(.naturalSize)
            let transform = try await track.load(.preferredTransform)
            let bounds = CGRect(origin: .zero, size: size).applying(transform)
            let formats = try await track.load(.formatDescriptions)
            guard let format = formats.first,
                  bounds.width.isFinite, bounds.height.isFinite,
                  bounds.width > 0, bounds.height > 0 else {
                throw RoamerError.message("视频轨道格式无效")
            }
            let code = CMFormatDescriptionGetMediaSubType(format)
            let codec = String(decoding: [
                UInt8(truncatingIfNeeded: code >> 24),
                UInt8(truncatingIfNeeded: code >> 16),
                UInt8(truncatingIfNeeded: code >> 8),
                UInt8(truncatingIfNeeded: code),
            ], as: UTF8.self)
            let rate = try await track.load(.nominalFrameRate)
            let bitRate = try await track.load(.estimatedDataRate)
            guard rate.isFinite, rate > 0, bitRate.isFinite, bitRate >= 0 else {
                throw RoamerError.message("视频帧率或码率无效")
            }
            video = VideoInfo(
                width: Int(bounds.width.rounded()), height: Int(bounds.height.rounded()),
                codec: codec, nominalFrameRate: rate,
                estimatedBitRate: bitRate
            )
        }
        guard let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes > 0 else {
            throw RoamerError.message("媒体文件大小无效")
        }
        return MediaInfo(
            durationSeconds: duration,
            videoTrackCount: videoTracks.count,
            audioTrackCount: audioTracks.count,
            fileBytes: bytes, video: video
        )
    }

    static func validateWindow(
        videoDurationSeconds: Double,
        audioDurationSeconds: Double,
        videoTrimStartSeconds: Double,
        durationSeconds: Double
    ) throws {
        guard videoDurationSeconds.isFinite, videoDurationSeconds > 0,
              audioDurationSeconds.isFinite, audioDurationSeconds > 0,
              videoTrimStartSeconds.isFinite, videoTrimStartSeconds >= 0,
              durationSeconds.isFinite, durationSeconds > 0 else {
            throw RoamerError.message("A/V recording 时间轴包含无效数值")
        }

        let numericTolerance = 0.000_001
        guard videoTrimStartSeconds + durationSeconds
                <= videoDurationSeconds + numericTolerance else {
            throw RoamerError.message(
                "raw video 不足以覆盖请求的同步时间窗"
            )
        }
        guard durationSeconds <= audioDurationSeconds + numericTolerance else {
            throw RoamerError.message(
                "raw audio 不足以覆盖请求的同步时间窗"
            )
        }
    }
}
