import AVFoundation
import Foundation

enum SimulatorRecordedMedia {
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

    static func validate(
        _ outputURL: URL, duration: CMTime, targetFramesPerSecond: Int
    ) async throws -> MediaInfo {
        let info = try await Self.inspect(outputURL)
        guard info.videoTrackCount == 1, info.audioTrackCount == 1 else {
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
        let frameTolerance = 1 / Double(targetFramesPerSecond) + 0.000_001
        guard audioDescription.mSampleRate == Double(duration.timescale),
              outputVideoRange.start.seconds >= 0,
              outputVideoRange.start.seconds <= frameTolerance,
              CMTimeCompare(outputVideoRange.end, duration) == 0,
              CMTimeCompare(outputAudioRange.start, .zero) == 0,
              CMTimeCompare(outputAudioRange.end, duration) == 0,
              CMTimeCompare(try await asset.load(.duration), duration) == 0 else {
            throw RoamerError.message("最终 recording 未覆盖预期同步时间窗")
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        _ = try await generator.image(at: outputVideoRange.start)
        _ = try await generator.image(at: CMTime(
            seconds: max(outputVideoRange.start.seconds, outputVideoRange.end.seconds - frameTolerance),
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
        return info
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

}
