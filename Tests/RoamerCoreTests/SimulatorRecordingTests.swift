import AVFoundation
import CoreAudio
import CoreVideo
import Foundation
import IOSurface
import XCTest
@testable import RoamerCore

final class SimulatorRecordingTests: XCTestCase {
    func testInvalidRecordDurationFailsBeforeCreatingOutputDirectory() async {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .path

        do {
            _ = try await SimulatorRecordingCommand.run(
                simulator: SimulatorService(),
                requestedDurationSeconds: 0,
                outputPath: path,
                options: try .init()
            )
            XCTFail("expected invalid duration to fail")
        } catch {}

        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }

    func testRecordingOptionsValidateBeforeCapture() throws {
        let defaults = try SimulatorRecordingOptions(arguments: [])
        XCTAssertEqual(defaults.maximumWidth, 1920)
        XCTAssertEqual(defaults.maximumHeight, 1080)
        XCTAssertEqual(defaults.framesPerSecond, 30)
        XCTAssertEqual(defaults.averageBitRate, 4_000_000)
        XCTAssertEqual(defaults.codec, .hevc)
        XCTAssertFalse(defaults.keepRaw)
        let native = try SimulatorRecordingOptions(arguments: ["--native", "--keep-raw", "--codec", "h264"])
        XCTAssertTrue(native.native)
        XCTAssertTrue(native.keepRaw)
        XCTAssertNil(native.maximumWidth)
        XCTAssertEqual(native.codec, .h264)
        let custom = try SimulatorRecordingOptions(arguments: [
            "--size", "640x360", "--fps", "12", "--bitrate", "250000", "--codec", "h264",
        ])
        XCTAssertEqual(custom.maximumWidth, 640)
        XCTAssertEqual(custom.maximumHeight, 360)
        XCTAssertEqual(custom.framesPerSecond, 12)
        XCTAssertEqual(custom.averageBitRate, 250_000)
        for args in [
            ["--unknown"], ["--size"], ["--size", "1x2"], ["--size", "640x361"],
            ["--size", "640x"], ["--size", "8194x720"], ["--fps", "0"],
            ["--fps", "121"], ["--fps", "30.5"], ["--bitrate", "0"],
            ["--bitrate", "100000001"], ["--codec", "vp9"], ["--codec"],
            ["--native", "--fps", "30"], ["--native", "--size", "640x360"],
            ["--native", "--bitrate", "4000000"], ["--keep-raw", "--keep-raw"],
            ["--fps", "30", "--fps", "15"],
        ] {
            XCTAssertThrowsError(try SimulatorRecordingOptions(arguments: args), "\(args)")
        }
        for duration in [0, -1, .nan, .infinity, 1e-12, Double.greatestFiniteMagnitude] {
            XCTAssertThrowsError(try SimulatorRecording.validateDuration(duration))
        }
    }

    private func audioManifest() -> SimulatorAudioCapture.Manifest {
        SimulatorAudioCapture.Manifest(
            schemaVersion: 2, state: .completed, deviceUDID: "test",
            audioFile: "audio.wav", sourceSetPolicy: "capture-start-snapshot",
            sources: [], format: nil, requestedDurationSeconds: 2,
            frameCount: 96_000, actualDurationSeconds: 2,
            startedAt: Date(timeIntervalSince1970: 100),
            firstSampleAt: Date(timeIntervalSince1970: 100),
            firstSampleHostTime: 100, firstSampleHostTimeNanos: 100,
            finishedAt: Date(timeIntervalSince1970: 102),
            routeBefore: nil, routeAfter: nil, failure: nil
        )
    }

    private func temporaryMediaDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("roamer-mux-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    private func assertAudibleAudioTrack(in url: URL) async throws {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(
            track: try XCTUnwrap(tracks.first),
            outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ]
        )
        reader.add(output)
        XCTAssertTrue(reader.startReading(), "\(String(describing: reader.error))")
        let sample = try XCTUnwrap(output.copyNextSampleBuffer())
        XCTAssertEqual(CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample)), 0, accuracy: 0.05)
        let block = try XCTUnwrap(CMSampleBufferGetDataBuffer(sample))
        let size = CMBlockBufferGetDataLength(block)
        var pcm = [UInt8](repeating: 0, count: size)
        let status = pcm.withUnsafeMutableBytes {
            CMBlockBufferCopyDataBytes(
                block, atOffset: 0, dataLength: size, destination: $0.baseAddress!
            )
        }
        XCTAssertEqual(status, noErr)
        let peak = stride(from: 0, to: size - 1, by: 2).map { offset in
            let raw = UInt16(pcm[offset]) | (UInt16(pcm[offset + 1]) << 8)
            return abs(Int(Int16(bitPattern: raw)))
        }.max() ?? 0
        XCTAssertGreaterThan(peak, 1_000, "final movie must contain the recorded tone")
        reader.cancelReading()
    }

    private func frameBrightness(at seconds: Double, in url: URL) async throws -> Double {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let (image, _) = try await generator.image(
            at: CMTime(seconds: seconds, preferredTimescale: 600)
        )
        var rgba = [UInt8](repeating: 0, count: 4)
        let drawn = rgba.withUnsafeMutableBytes { pixels -> Bool in
            guard let context = CGContext(
                data: pixels.baseAddress,
                width: 1,
                height: 1,
                bitsPerComponent: 8,
                bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return false
            }
            context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        XCTAssertTrue(drawn)
        return Double(Int(rgba[0]) + Int(rgba[1]) + Int(rgba[2])) / 3
    }


    func testManifestDoesNotDescribeASeparateVideoFile() throws {
        let manifest = SimulatorRecording.Manifest(
            schemaVersion: 3, state: .completed, deviceUDID: "AVP",
            requestedDurationSeconds: 3, recordingProcessPID: 456,
            options: try .init(), sourceFramebuffer: nil,
            targetFramesPerSecond: 30, targetVideoBitRate: 4_000_000,
            audioManifestFile: "audio.json", rawAudioFile: nil,
            finalRecordingFile: "recording.mov", partialRecordingFile: nil,
            finalVideo: nil, finalRecordingBytes: 2048, finalDurationSeconds: 3,
            audioFirstSampleHostTime: 1500, audioFirstSampleHostTimeNanos: 2500,
            statistics: .init(), completionReason: .durationReached,
            startedAt: Date(timeIntervalSince1970: 10),
            finishedAt: Date(timeIntervalSince1970: 14), failure: nil
        )
        let object = try XCTUnwrap(JSONSerialization.jsonObject(
            with: JSONEncoder().encode(manifest)
        ) as? [String: Any])
        XCTAssertEqual(object["schemaVersion"] as? Int, 3)
        XCTAssertEqual(object["finalRecordingFile"] as? String, "recording.mov")
        XCTAssertEqual(object["targetFramesPerSecond"] as? Int, 30)
        XCTAssertNil(object["rawVideoFile"])
        XCTAssertNil(object["rawAudioFile"])
        XCTAssertNil(object["partialRecordingFile"])
    }

    func testClockOffsetsUseSharedHostClock() {
        let start = AudioGetCurrentHostTime()
        let halfSecond = AudioConvertNanosToHostTime(500_000_000)
        XCTAssertEqual(SimulatorLiveMovie.offset(start + halfSecond, from: start), 0.5, accuracy: 1e-8)
        XCTAssertEqual(SimulatorLiveMovie.offset(start, from: start + halfSecond), -0.5, accuracy: 1e-8)
    }

    func testSnapshotOwnsImmutableScaledPixelsAndReusesUnchangedFrame() throws {
        let source = try makeSurface(width: 320, height: 180)
        try paint(source, value: 16)
        let snapshot = try makeSnapshot(source, options: .init(maximumWidth: 160, maximumHeight: 90))
        let encoder = SimulatorVideoEncoder {}
        defer {
            snapshot.releaseCachedFrame()
            XCTAssertNoThrow(try encoder.close())
        }
        let pool = try encoder.prepare(snapshot: snapshot, codec: .hevc)
        let first = try XCTUnwrap(snapshot.capture(using: pool))
        XCTAssertEqual(CVPixelBufferGetPixelFormatType(first.pixels), kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        let repeatFrame = try XCTUnwrap(snapshot.capture(using: pool))
        XCTAssertTrue(first.pixels === repeatFrame.pixels)
        XCTAssertEqual(CVPixelBufferGetWidth(first.pixels), 160)
        XCTAssertEqual(CVPixelBufferGetHeight(first.pixels), 90)
        let initial = luminance(first.pixels)
        try paint(source, value: 220)
        let second = try XCTUnwrap(snapshot.capture(using: pool))
        XCTAssertFalse(first.pixels === second.pixels)
        XCTAssertEqual(luminance(first.pixels), initial)
        XCTAssertGreaterThan(luminance(second.pixels), initial + 100)
    }

    func testNativeEncoderPoolRetainsBoundedImmutableSnapshots() throws {
        let source = try makeSurface(width: 160, height: 90)
        let snapshot = try makeSnapshot(source, options: .init())
        let encoder = SimulatorVideoEncoder {}
        defer {
            snapshot.releaseCachedFrame()
            XCTAssertNoThrow(try encoder.close())
        }
        let pool = try encoder.prepare(snapshot: snapshot, codec: .hevc)
        var frames: [SimulatorFramebufferSnapshot.Frame] = []
        for i in 0..<8 {
            try paint(source, value: UInt8(20 + i * 20))
            frames.append(try XCTUnwrap(snapshot.capture(using: pool)))
        }
        let first = luminance(frames[0].pixels)
        try paint(source, value: 220)
        XCTAssertNil(try snapshot.capture(using: pool))
        XCTAssertEqual(snapshot.poolExhaustions, 1)
        XCTAssertEqual(luminance(frames[0].pixels), first)
        frames.removeAll()
        snapshot.releaseCachedFrame()
        let recovered = try XCTUnwrap(snapshot.capture(using: pool))
        XCTAssertGreaterThan(luminance(recovered.pixels), first + 100)
    }

    func testNativeAndCompactDimensionsAndCadence() throws {
        let source = try makeSurface(width: 320, height: 180)
        let native = try makeSnapshot(source, options: .init(native: true))
        XCTAssertEqual(native.width, 320)
        XCTAssertEqual(native.height, 180)
        XCTAssertEqual(native.framesPerSecond, 60)
        let compact = try makeSnapshot(source, options: .init())
        XCTAssertEqual(compact.width, 320)
        XCTAssertEqual(compact.height, 180)
        XCTAssertEqual(compact.framesPerSecond, 30)
        let fitted = try makeSnapshot(source, options: .init(maximumWidth: 160, maximumHeight: 160))
        XCTAssertEqual(fitted.width, 160)
        XCTAssertEqual(fitted.height, 90)
    }

    func testFPSAboveSourceRefreshRateIsRejected() throws {
        let source = try makeSurface(width: 320, height: 180)
        XCTAssertThrowsError(try makeSnapshot(source, options: .init(framesPerSecond: 120)))
    }

    func testShortMovieUsesPrecedingFrameAndExactPCMTimescale() async throws {
        for frames in [1, 48, 960, 48_048] {
            let directory = try temporaryMediaDirectory()
            let source = try makeSurface(width: 160, height: 90)
            try paint(source, value: 130)
            let seconds = Double(frames) / 48_000
            let movie = try makeMovie(source: source, directory: directory, requested: seconds)
            defer { XCTAssertNoThrow(try movie.cancel()) }
            try movie.prepareAudio(stream)
            let origin = AudioGetCurrentHostTime()
            // No subsequent video notification: the already displayed image
            // is the initial frame, even for a single sample capture.
            for offset in stride(from: 0, to: frames, by: 480) {
                try feed(movie, startingFrame: offset, frames: min(480, frames - offset), origin: origin)
            }
            movie.endAudio()
            try movie.waitReady()
            let stats = try await movie.finish(atFrameCount: UInt64(frames))
            XCTAssertEqual(stats.videoFrames, 1)
            let output = directory.appendingPathComponent("recording.partial.mov")
            let end = CMTime(value: Int64(frames), timescale: 48_000)
            let info = try await SimulatorRecordedMedia.validate(output, duration: end, targetFramesPerSecond: 15)
            XCTAssertEqual(info.durationSeconds, seconds, accuracy: 1e-12)
        }
    }

    func testEncoderPreparationDeadlineDoesNotWaitForStalledNativeQueue() throws {
        let snapshot = try makeSnapshot(makeSurface(width: 160, height: 90), options: .init())
        let nativeQueue = DispatchQueue(label: "test.encoder-preparation-stall")
        let entered = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        nativeQueue.async {
            entered.signal()
            resume.wait()
        }
        defer { resume.signal() }
        XCTAssertEqual(entered.wait(timeout: .now() + .seconds(2)), .success)
        let encoder = SimulatorVideoEncoder(nativeQueue: nativeQueue) {}
        XCTAssertThrowsError(try encoder.prepare(snapshot: snapshot, codec: .hevc, deadline: .now())) {
            XCTAssertTrue(String(describing: $0).contains("编码器准备超时"))
        }
        XCTAssertThrowsError(try encoder.close(deadline: .now()))
        resume.signal()
        let released = DispatchSemaphore(value: 0)
        nativeQueue.async { released.signal() }
        XCTAssertEqual(released.wait(timeout: .now() + .seconds(2)), .success)
    }

    func testEncoderCleanupDeadlineDoesNotWaitForStalledNativeQueue() throws {
        let source = try makeSurface(width: 160, height: 90)
        try paint(source, value: 100)
        let snapshot = try makeSnapshot(source, options: .init())
        let nativeQueue = DispatchQueue(label: "test.encoder-stall")
        let callback = DispatchSemaphore(value: 0)
        let encoder = SimulatorVideoEncoder(nativeQueue: nativeQueue) {
            callback.signal()
        }
        var closeStarted = false
        defer {
            if !closeStarted { XCTAssertNoThrow(try encoder.close()) }
        }
        let pool = try encoder.prepare(snapshot: snapshot, codec: .hevc)
        let frame = try XCTUnwrap(snapshot.capture(using: pool))
        // Establish a deterministic stalled native operation. No hardware
        // output or actual driver timing is used as the stall oracle.
        let entered = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        nativeQueue.async {
            entered.signal()
            resume.wait()
        }
        defer { resume.signal() }
        XCTAssertEqual(entered.wait(timeout: .now() + .seconds(2)), .success)
        encoder.submit(frame.pixels, at: .zero, duration: CMTime(value: 1, timescale: 30))
        encoder.beginDrain()
        XCTAssertEqual(encoder.outstanding, 1)
        closeStarted = true
        XCTAssertThrowsError(try encoder.close(deadline: .now())) {
            XCTAssertTrue(String(describing: $0).contains("编码器释放超时"))
        }
        // Cancellation suppresses the queued submission and drain, but
        // the owned native queue still performs its actual teardown.
        resume.signal()
        let released = DispatchSemaphore(value: 0)
        nativeQueue.async { released.signal() }
        XCTAssertEqual(released.wait(timeout: .now() + .seconds(20)), .success)
        XCTAssertEqual(callback.wait(timeout: .now()), .timedOut)
    }

    func testHEVCLiveMovieContainsMovingPixelsAndPCM() async throws {
        try await verifyLiveMovie(codec: .hevc, requested: 1.5, actual: 1.5)
    }

    func testH264EarlyFinishUsesActualAudioWindow() async throws {
        try await verifyLiveMovie(codec: .h264, requested: 3, actual: 1.0)
    }

    func testAudioClockDiscontinuityIsRejected() throws {
        let directory = try temporaryMediaDirectory()
        let source = try makeSurface(width: 160, height: 90)
        try paint(source, value: 64)
        let movie = try makeMovie(source: source, directory: directory)
        defer { XCTAssertNoThrow(try movie.cancel()) }
        try movie.prepareAudio(stream)
        let origin = AudioGetCurrentHostTime()
        try feed(movie, startingFrame: 0, frames: 480, origin: origin)
        XCTAssertThrowsError(try feed(movie, startingFrame: 480, frames: 480, origin: origin + AudioConvertNanosToHostTime(100_000_000)))
    }

    func testTruncatedTailRetainsOriginalHALClockTolerance() throws {
        let directory = try temporaryMediaDirectory()
        let movie = try makeMovie(source: makeSurface(width: 160, height: 90), directory: directory)
        defer { XCTAssertNoThrow(try movie.cancel()) }
        try movie.prepareAudio(stream)
        let origin = AudioGetCurrentHostTime()
        try feed(movie, startingFrame: 0, frames: 1024, origin: origin)
        try feed(movie, startingFrame: 1024, frames: 1,
                 origin: origin + AudioConvertNanosToHostTime(30_000_000), halFrames: 1024)
    }

    func testUnchangedFramebufferWithoutNotificationsCanRecordSilenceOrAudio() async throws {
        let directory = try temporaryMediaDirectory()
        let source = try makeSurface(width: 160, height: 90)
        try paint(source, value: 130)
        let movie = try makeMovie(source: source, directory: directory, requested: 5.5)
        defer { XCTAssertNoThrow(try movie.cancel()) }
        try movie.prepareAudio(stream)
        // Model a delayed first HAL callback while the displayed surface stays unchanged.
        try await Task.sleep(for: .milliseconds(250))
        let origin = AudioGetCurrentHostTime()
        let start = ContinuousClock.now
        let frames = 264_000
        for offset in stride(from: 0, to: frames, by: 4_800) {
            try await ContinuousClock().sleep(until: start + .seconds(Double(offset) / 48_000))
            try feed(movie, startingFrame: offset, frames: 4_800, origin: origin)
        }
        movie.endAudio()
        try movie.waitReady()
        let stats = try await movie.finish(atFrameCount: UInt64(frames))
        XCTAssertEqual(stats.videoFrames, 1)
        let output = directory.appendingPathComponent("recording.partial.mov")
        _ = try await SimulatorRecordedMedia.validate(
            output, duration: CMTime(value: Int64(frames), timescale: 48_000), targetFramesPerSecond: 15
        )
    }

    func testStaleChangedFramebufferWithoutNotificationIsRejected() async throws {
        let directory = try temporaryMediaDirectory()
        let source = try makeSurface(width: 160, height: 90)
        try paint(source, value: 24)
        let movie = try makeMovie(source: source, directory: directory)
        defer { XCTAssertNoThrow(try movie.cancel()) }
        try movie.prepareAudio(stream)
        try await Task.sleep(for: .milliseconds(250))
        try paint(source, value: 220)
        let origin = AudioGetCurrentHostTime()
        try feed(movie, startingFrame: 0, frames: 480, origin: origin)
        movie.endAudio()
        XCTAssertThrowsError(try movie.waitReady()) {
            XCTAssertTrue(String(describing: $0).contains("首帧与音频原点不重合"))
        }
    }

    func testNoncontiguousAudioFrameCountIsRejected() throws {
        let directory = try temporaryMediaDirectory()
        let source = try makeSurface(width: 160, height: 90)
        let movie = try makeMovie(source: source, directory: directory)
        defer { XCTAssertNoThrow(try movie.cancel()) }
        try movie.prepareAudio(stream)
        XCTAssertThrowsError(try feed(movie, startingFrame: 480, frames: 480, origin: AudioGetCurrentHostTime()))
    }

    func testInterruptedMovieCannotFinish() async throws {
        let directory = try temporaryMediaDirectory()
        let movie = try makeMovie(source: makeSurface(width: 160, height: 90), directory: directory)
        defer { XCTAssertNoThrow(try movie.cancel()) }
        try movie.prepareAudio(stream)
        movie.requestInterruption()
        XCTAssertThrowsError(try movie.waitReady())
        do {
            _ = try await movie.finish(atFrameCount: 48_000)
            XCTFail("interrupted writer must not finish")
        } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("recording.mov").path))
    }

    func testRawAudioRetirementPreservesOtherEvidence() throws {
        let directory = try temporaryMediaDirectory()
        let manifestURL = directory.appendingPathComponent("audio.json")
        let wav = directory.appendingPathComponent("audio.wav")
        let unrelated = directory.appendingPathComponent("keep.txt")
        try Data("PCM".utf8).write(to: wav)
        try Data("keep".utf8).write(to: unrelated)
        let manifest = audioManifest()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(manifest).write(to: manifestURL)
        try SimulatorAudioCapture.retireRawAudio(in: directory, manifest: manifest)
        XCTAssertFalse(FileManager.default.fileExists(atPath: wav.path))
        XCTAssertEqual(try Data(contentsOf: unrelated), Data("keep".utf8))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var expected = manifest
        expected.audioFile = nil
        XCTAssertEqual(try decoder.decode(SimulatorAudioCapture.Manifest.self, from: Data(contentsOf: manifestURL)), expected)
    }

    private let stream = AudioStreamBasicDescription(
        mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
        mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8,
        mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0
    )

    private func makeSurface(width: Int, height: Int) throws -> IOSurfaceRef {
        try XCTUnwrap(IOSurfaceCreate([
            kIOSurfaceWidth: width, kIOSurfaceHeight: height,
            kIOSurfaceBytesPerElement: 4, kIOSurfaceBytesPerRow: width * 4,
            kIOSurfaceAllocSize: width * height * 4,
            kIOSurfacePixelFormat: kCVPixelFormatType_32BGRA,
        ] as CFDictionary))
    }

    private func paint(_ surface: IOSurfaceRef, value: UInt8) throws {
        XCTAssertEqual(IOSurfaceLock(surface, [], nil), noErr)
        defer { IOSurfaceUnlock(surface, [], nil) }
        let pixels = IOSurfaceGetBaseAddress(surface)
        var color = UInt32(value) * 0x00010101 | 0xff000000
        memset_pattern4(pixels, &color, IOSurfaceGetAllocSize(surface))
    }

    private func luminance(_ pixels: CVPixelBuffer) -> Int {
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        return Int(CVPixelBufferGetBaseAddressOfPlane(pixels, 0)!.load(as: UInt8.self))
    }

    private func makeSnapshot(_ surface: IOSurfaceRef, options: SimulatorRecordingOptions) throws
        -> SimulatorFramebufferSnapshot {
        try SimulatorFramebufferSnapshot(
            surface: surface,
            format: .init(width: IOSurfaceGetWidth(surface), height: IOSurfaceGetHeight(surface),
                          refreshRate: 60, colorPrimaries: kCVImageBufferColorPrimaries_P3_D65 as String,
                          transferFunction: kCVImageBufferTransferFunction_sRGB as String),
            options: options
        )
    }

    private func makeMovie(source: IOSurfaceRef, directory: URL,
                           codec: SimulatorRecordingOptions.Codec = .hevc,
                           requested: Double = 2) throws -> SimulatorLiveMovie {
        let options = try SimulatorRecordingOptions(maximumWidth: 160, maximumHeight: 90,
                                                    framesPerSecond: 15, averageBitRate: 500_000, codec: codec)
        return SimulatorLiveMovie(
            snapshot: try makeSnapshot(source, options: options), options: options,
            duration: requested, outputURL: directory.appendingPathComponent("recording.partial.mov"),
            sourceCheck: {}, onFailure: { _ in }
        )
    }

    private func feed(_ movie: SimulatorLiveMovie, startingFrame: Int, frames: Int, origin: UInt64, halFrames: Int? = nil) throws {
        var samples = [Float](repeating: 0, count: frames * 2)
        for i in 0..<frames {
            let sample = 0.2 * sin(Float(startingFrame + i) * 2 * .pi * 997 / 48_000)
            samples[i * 2] = sample
            samples[i * 2 + 1] = sample
        }
        try samples.withUnsafeMutableBytes { data in
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: 2, mDataByteSize: UInt32(data.count), mData: data.baseAddress
            ))
            try movie.enqueueAudio(&list, frames: UInt64(frames), halFrames: UInt64(halFrames ?? frames), startingFrame: UInt64(startingFrame),
                                   hostTime: origin + AudioConvertNanosToHostTime(UInt64(startingFrame) * 1_000_000_000 / 48_000))
        }
    }

    private func verifyLiveMovie(codec: SimulatorRecordingOptions.Codec,
                                 requested: Double, actual: Double) async throws {
        let directory = try temporaryMediaDirectory()
        let source = try makeSurface(width: 320, height: 180)
        try paint(source, value: 24)
        let movie = try makeMovie(source: source, directory: directory, codec: codec, requested: requested)
        defer { XCTAssertNoThrow(try movie.cancel()) }
        try movie.prepareAudio(stream)
        let clock = ContinuousClock()
        let start = clock.now
        let origin = AudioGetCurrentHostTime()
        let frames = Int(actual * 48_000)
        for offset in stride(from: 0, to: frames, by: 480) {
            try await clock.sleep(until: start + .seconds(Double(offset) / 48_000))
            if offset == frames / 2 { try paint(source, value: 220) }
            try feed(movie, startingFrame: offset, frames: min(480, frames - offset), origin: origin)
            movie.frameQueue.sync { movie.frameArrived() }
        }
        movie.endAudio()
        try movie.waitReady()
        let statistics = try await movie.finish(atFrameCount: UInt64(frames))
        let output = directory.appendingPathComponent("recording.partial.mov")
        let info = try await SimulatorRecordedMedia.validate(output, duration: CMTime(value: Int64(frames), timescale: 48_000), targetFramesPerSecond: 15)
        XCTAssertEqual(info.videoTrackCount, 1)
        XCTAssertEqual(info.audioTrackCount, 1)
        XCTAssertEqual(info.video?.width, 160)
        XCTAssertEqual(info.video?.height, 90)
        XCTAssertEqual(info.video?.codec, codec == .hevc ? "hvc1" : "avc1")
        XCTAssertEqual(info.durationSeconds, actual, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(statistics.videoFrames, Int(actual * 15) - 2)
        XCTAssertLessThan(statistics.maxVideoGapSeconds, 0.2)
        XCTAssertLessThan(statistics.maxAudioClockErrorSeconds, 1e-6)
        try await assertAudibleAudioTrack(in: output)
        let first = try await frameBrightness(at: 0.2, in: output)
        let last = try await frameBrightness(at: actual - 0.15, in: output)
        XCTAssertGreaterThan(last, first + 100)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["recording.partial.mov"])
    }
}
