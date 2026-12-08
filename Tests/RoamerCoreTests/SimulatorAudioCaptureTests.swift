import AudioToolbox
import CoreAudio
import Foundation
import XCTest
@testable import RoamerCore

final class SimulatorAudioCaptureTests: XCTestCase {
    @available(macOS 14.2, *)
    func testManifestKeepsCaptureSnapshotTimelineAndMinimalRouteFacts() throws {
        let source = SimulatorAudioSourceProcess(
            audioObjectID: 42,
            pid: 123,
            bundleID: "com.example.simulator"
        )
        let format = CoreAudioProcessTap.StreamFormat(
            AudioStreamBasicDescription(
                mSampleRate: 48_000,
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                mBytesPerPacket: 8,
                mFramesPerPacket: 1,
                mBytesPerFrame: 8,
                mChannelsPerFrame: 2,
                mBitsPerChannel: 32,
                mReserved: 0
            )
        )
        let route = SimulatorAudioCapture.Route(
            inputSelectionUID: "input-selection",
            inputEffectiveUID: "input-effective",
            outputSelectionUID: "output-selection",
            outputEffectiveUID: "output-effective"
        )
        let manifest = SimulatorAudioCapture.Manifest(
            schemaVersion: 2,
            state: .completed,
            deviceUDID: "AVP-UDID",
            audioFile: "audio.wav",
            sourceSetPolicy: "capture-start-snapshot",
            sources: [source],
            format: format,
            requestedDurationSeconds: 2,
            frameCount: 96_256,
            actualDurationSeconds: 2.0053333333,
            startedAt: Date(timeIntervalSince1970: 10),
            firstSampleAt: Date(timeIntervalSince1970: 11),
            firstSampleHostTime: 123_456,
            firstSampleHostTimeNanos: 789_000,
            finishedAt: Date(timeIntervalSince1970: 13),
            routeBefore: route,
            routeAfter: route,
            failure: nil
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: encoder.encode(manifest)) as? [String: Any]
        )
        XCTAssertEqual(object["schemaVersion"] as? Int, 2)
        XCTAssertEqual(object["state"] as? String, "completed")
        XCTAssertEqual(object["sourceSetPolicy"] as? String, "capture-start-snapshot")
        XCTAssertEqual(object["audioFile"] as? String, "audio.wav")
        XCTAssertEqual(object["firstSampleHostTime"] as? UInt64, 123_456)

        let sources = try XCTUnwrap(object["sources"] as? [[String: Any]])
        XCTAssertEqual(sources.count, 1)
        XCTAssertEqual(sources[0]["audioObjectID"] as? UInt32, 42)
        XCTAssertEqual(sources[0]["pid"] as? Int32, 123)

        let formatObject = try XCTUnwrap(object["format"] as? [String: Any])
        XCTAssertEqual(formatObject["sampleRate"] as? Double, 48_000)
        XCTAssertEqual(formatObject["channels"] as? UInt32, 2)

        let routeObject = try XCTUnwrap(object["routeBefore"] as? [String: Any])
        XCTAssertEqual(routeObject["outputSelectionUID"] as? String, "output-selection")
        XCTAssertNil(object["availableHostDevices"])
    }

    @available(macOS 14.2, *)
    func testStreamFormatPreservesActualASBD() {
        let raw = AudioStreamBasicDescription(
            mSampleRate: 44_100,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        let format = CoreAudioProcessTap.StreamFormat(raw)

        XCTAssertEqual(format.sampleRate, 44_100)
        XCTAssertEqual(format.formatID, kAudioFormatLinearPCM)
        XCTAssertEqual(
            format.formatFlags,
            kAudioFormatFlagIsFloat | kAudioFormatFlagIsNonInterleaved
        )
        XCTAssertEqual(format.bytesPerFrame, 4)
        XCTAssertEqual(format.channels, 2)
        XCTAssertEqual(format.bitsPerChannel, 32)
    }

    @available(macOS 14.2, *)
    func testTargetFrameCountRejectsUnrepresentableFiniteDuration() throws {
        XCTAssertEqual(
            try CoreAudioProcessTap.targetFrameCount(
                durationSeconds: 3,
                sampleRate: 48_000
            ),
            144_000
        )
        XCTAssertThrowsError(
            try CoreAudioProcessTap.targetFrameCount(
                durationSeconds: Double.greatestFiniteMagnitude,
                sampleRate: 48_000
            )
        )
    }

    func testWaveContainerUsesRF64OnlyBeyondRIFFCapacity() {
        let boundary = (UInt64(UInt32.max) - 4096) / 4
        XCTAssertEqual(CoreAudioProcessTap.waveFileType(frames: boundary, channels: 2), kAudioFileWAVEType)
        XCTAssertEqual(CoreAudioProcessTap.waveFileType(frames: boundary + 1, channels: 2), kAudioFileRF64Type)
        XCTAssertEqual(CoreAudioProcessTap.waveFileType(frames: UInt64.max, channels: 2), kAudioFileRF64Type)
    }

    @available(macOS 14.2, *)
    func testFirstSampleHostTimeRequiresHostTimeValidFlag() {
        XCTAssertNil(
            CoreAudioProcessTap.validatedHostTime(
                flags: AudioTimeStampFlags(rawValue: 0),
                hostTime: 123
            )
        )
        XCTAssertEqual(
            CoreAudioProcessTap.validatedHostTime(
                flags: .hostTimeValid,
                hostTime: 123
            ),
            123
        )
    }

    func testListenerRemovalOnlyAcceptsProvenRetiredSource() throws {
        let missing: AudioObjectID = 42
        XCTAssertNoThrow(try CoreAudioProcessTap.validateSourceListenerRemoval(
            status: kAudioHardwareBadObjectError, objectID: missing, currentProcessIDs: { [] }
        ))
        XCTAssertThrowsError(try CoreAudioProcessTap.validateSourceListenerRemoval(
            status: kAudioHardwareBadObjectError, objectID: missing, currentProcessIDs: { [missing] }
        ))
        XCTAssertThrowsError(try CoreAudioProcessTap.validateSourceListenerRemoval(
            status: kAudioHardwareIllegalOperationError, objectID: missing, currentProcessIDs: { [] }
        ))
        XCTAssertNoThrow(try CoreAudioProcessTap.validateSourceListenerRemoval(
            status: noErr, objectID: missing, currentProcessIDs: { XCTFail("unnecessary HAL lookup"); return [] }
        ))
        XCTAssertThrowsError(try CoreAudioProcessTap.validateSourceListenerRemoval(
            status: kAudioHardwareBadObjectError, objectID: missing, currentProcessIDs: { throw NSError(domain: "HAL", code: 1) }
        ))
    }

    func testCompletionRequiresMediaAndAnExplicitEarlyFinish() throws {
        for frames: UInt64 in [0, 1, 47_999, 48_000, 48_256] {
            for requested in [false, true] {
                let result = Result {
                    try CoreAudioProcessTap.validateCapturedFrames(
                        frames, target: 48_000, completionRequested: requested
                    )
                }
                let expected = frames == 48_000 || (requested && frames > 0 && frames < 48_000)
                switch result {
                case .success: XCTAssertTrue(expected, "\(frames), \(requested)")
                case .failure: XCTAssertFalse(expected, "\(frames), \(requested)")
                }
            }
        }
    }

    func testActualHALProcessDiscoveryRetiredObject() throws {
        let absent = AudioObjectID(kAudioObjectUnknown)
        XCTAssertFalse(try SimulatorAudioProcessDiscovery.processObjectIDs().contains(absent))
        XCTAssertNil(try SimulatorAudioProcessDiscovery.processPID(objectID: absent))
    }

    func testNativeRF64WriterProducesReadablePCM() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("roamer-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        var format = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
            mChannelsPerFrame: 2, mBitsPerChannel: 16, mReserved: 0
        )
        var writer: ExtAudioFileRef?
        XCTAssertEqual(ExtAudioFileCreateWithURL(url as CFURL, kAudioFileRF64Type,
            &format, nil, AudioFileFlags.eraseFile.rawValue, &writer), noErr)
        let file = try XCTUnwrap(writer)
        var pcm: [Int16] = [1234, -1234]
        pcm.withUnsafeMutableBytes { bytes in
            var buffers = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: 2, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
            XCTAssertEqual(ExtAudioFileWrite(file, 1, &buffers), noErr)
        }
        XCTAssertEqual(ExtAudioFileDispose(file), noErr)
        var reader: ExtAudioFileRef?
        XCTAssertEqual(ExtAudioFileOpenURL(url as CFURL, &reader), noErr)
        let readFile = try XCTUnwrap(reader)
        defer { ExtAudioFileDispose(readFile) }
        var frameCount: Int64 = 0
        var size = UInt32(MemoryLayout<Int64>.size)
        XCTAssertEqual(ExtAudioFileGetProperty(readFile, kExtAudioFileProperty_FileLengthFrames,
            &size, &frameCount), noErr)
        XCTAssertEqual(frameCount, 1)
    }

    func testActualHALRejectsUnknownProcessObject() throws {
        let absent = AudioObjectID(kAudioObjectUnknown)
        let queue = DispatchQueue(label: "roamer.tests.listener")
        let listener: AudioObjectPropertyListenerBlock = { _, _ in XCTFail("invalid object called listener") }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningOutput,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let current = try Set(AudioHardwareSystem.shared.processes.map(\.id))
        XCTAssertFalse(current.contains(absent))
        let status = AudioObjectRemovePropertyListenerBlock(absent, &address, queue, listener)
        XCTAssertEqual(status, kAudioHardwareBadObjectError)
        XCTAssertNoThrow(try CoreAudioProcessTap.validateSourceListenerRemoval(
            status: status, objectID: absent, currentProcessIDs: { current }
        ))
    }

    func testInvalidDurationFailsBeforeCreatingOutputDirectory() {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .path
        XCTAssertThrowsError(
            try SimulatorAudioCaptureCommand.run(
                simulator: SimulatorService(),
                requestedDurationSeconds: 0,
                outputPath: path
            )
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }
}
