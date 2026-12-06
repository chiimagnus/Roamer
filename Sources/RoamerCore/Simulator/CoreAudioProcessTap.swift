import AudioToolbox
import CoreAudio
import Foundation

final class CoreAudioProcessTap {
    struct StreamFormat: Codable, Equatable, Sendable {
        let sampleRate: Double
        let formatID: UInt32
        let formatFlags: UInt32
        let bytesPerPacket: UInt32
        let framesPerPacket: UInt32
        let bytesPerFrame: UInt32
        let channels: UInt32
        let bitsPerChannel: UInt32

        init(_ format: AudioStreamBasicDescription) {
            sampleRate = format.mSampleRate
            formatID = format.mFormatID
            formatFlags = format.mFormatFlags
            bytesPerPacket = format.mBytesPerPacket
            framesPerPacket = format.mFramesPerPacket
            bytesPerFrame = format.mBytesPerFrame
            channels = format.mChannelsPerFrame
            bitsPerChannel = format.mBitsPerChannel
        }
    }

    struct Ready: Equatable, Sendable {
        let format: StreamFormat
        let firstSampleHostTime: UInt64
        let firstSampleHostTimeNanos: UInt64
        let firstSampleAt: Date
    }

    struct Completion: Equatable, Sendable {
        let frameCount: UInt64
        let durationSeconds: Double
    }

    private struct CallbackSnapshot {
        let frameCount: UInt64
        let firstSampleHostTime: UInt64?
        let firstSampleTimestampInvalid: Bool
        let writeError: OSStatus
    }

    private struct SourceOutputListener {
        let objectID: AudioObjectID
        let block: AudioObjectPropertyListenerBlock
    }

    private static let startupTimeout: DispatchTimeInterval = .seconds(5)
    private static let unmuted = CATapMuteBehavior(rawValue: 0)!

    private let sources: [SimulatorAudioSourceProcess]
    private let outputURL: URL
    private let movie: SimulatorLiveMovie?
    private let requestedDurationSeconds: Double
    private let callbackQueue = DispatchQueue(label: "roamer.audio.tap")
    private let sourceActivityQueue = DispatchQueue(label: "roamer.audio.source-activity")
    private let readySemaphore = DispatchSemaphore(value: 0)
    private let terminalSemaphore = DispatchSemaphore(value: 0)
    private let interruptionLock = NSLock()
    private let runtimeFailureLock = NSLock()

    private var interruptionRequested = false
    private var completionRequested = false
    private var runtimeFailure: String?
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var writer: ExtAudioFileRef?
    private var deviceStarted = false
    private var tapUID: String?
    private var aggregateUID: String?
    private var tapDescription: CATapDescription?
    private var sourceOutputListeners: [SourceOutputListener] = []

    // Only the realtime callback queue mutates these fields while the device is running.
    private var callbackFrameCount: UInt64 = 0
    private var callbackFirstSampleHostTime: UInt64?
    private var callbackFirstSampleTimestampInvalid = false
    private var callbackWriteError: OSStatus = noErr
    private var callbackTargetFrameCount: UInt64 = 0
    private var callbackCompletionSignaled = false
    private var sampleRate: Double = 0

    init(
        sources: [SimulatorAudioSourceProcess],
        outputURL: URL,
        requestedDurationSeconds: Double,
        movie: SimulatorLiveMovie? = nil
    ) throws {
        guard !sources.isEmpty else {
            throw RoamerError.message("CoreAudio Process Tap source 不能为空")
        }
        guard requestedDurationSeconds.isFinite, requestedDurationSeconds > 0 else {
            throw RoamerError.message("音频采集时长必须是大于 0 的有限秒数")
        }
        guard !FileManager.default.fileExists(atPath: outputURL.path) else {
            throw RoamerError.message("音频输出文件已存在：\(outputURL.path)")
        }
        self.sources = sources
        self.outputURL = outputURL
        self.movie = movie
        self.requestedDurationSeconds = requestedDurationSeconds
    }

    func start() throws -> Ready {
        do {
            let tapDescription = CATapDescription(
                stereoMixdownOfProcesses: sources.map(\.audioObjectID)
            )
            tapDescription.name = "Roamer Simulator Audio"
            tapDescription.uuid = UUID()
            tapDescription.isPrivate = true
            tapDescription.muteBehavior = Self.unmuted
            tapDescription.isProcessRestoreEnabled = false

            tapUID = tapDescription.uuid.uuidString
            try check(
                AudioHardwareCreateProcessTap(tapDescription, &tapID),
                "创建 CoreAudio Process Tap"
            )
            self.tapDescription = tapDescription
            try installSourceOutputListeners()

            let stream = try readTapFormat(tapID)
            let format = StreamFormat(stream)
            guard stream.mSampleRate.isFinite,
                  stream.mSampleRate > 0,
                  stream.mChannelsPerFrame > 0,
                  stream.mBytesPerFrame > 0 else {
                throw RoamerError.message("CoreAudio Process Tap 返回无效音频格式")
            }
            sampleRate = stream.mSampleRate

            aggregateUID = "com.chiimagnus.roamer.audio.\(UUID().uuidString)"
            let aggregateDescription: [String: Any] = [
                kAudioAggregateDeviceUIDKey: aggregateUID!,
                kAudioAggregateDeviceNameKey: "Roamer Simulator Audio",
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceTapListKey: [
                    [kAudioSubTapUIDKey: tapUID!],
                ],
            ]
            try check(
                AudioHardwareCreateAggregateDevice(
                    aggregateDescription as CFDictionary,
                    &aggregateID
                ),
                "创建 CoreAudio private aggregate device"
            )

            try createWriter(clientFormat: stream)

            callbackTargetFrameCount = try Self.targetFrameCount(
                durationSeconds: requestedDurationSeconds,
                sampleRate: stream.mSampleRate
            )
            try movie?.prepareAudio(stream)
            let callbackWriter = writer!
            let bytesPerFrame = stream.mBytesPerFrame
            try check(
                AudioDeviceCreateIOProcIDWithBlock(
                    &ioProcID,
                    aggregateID,
                    callbackQueue
                ) { [self] _, inputData, inputTime, _, _ in
                    guard !callbackCompletionSignaled,
                          inputData.pointee.mNumberBuffers > 0 else { return }
                    let firstBuffer = inputData.pointee.mBuffers
                    guard firstBuffer.mData != nil,
                          firstBuffer.mDataByteSize > 0,
                          bytesPerFrame > 0 else {
                        return
                    }
                    let frames = UInt64(firstBuffer.mDataByteSize / bytesPerFrame)
                    guard frames > 0 else { return }

                    if callbackFirstSampleHostTime == nil,
                       !callbackFirstSampleTimestampInvalid {
                        if let hostTime = Self.validatedHostTime(
                            flags: inputTime.pointee.mFlags,
                            hostTime: inputTime.pointee.mHostTime
                        ) {
                            callbackFirstSampleHostTime = hostTime
                        } else {
                            callbackFirstSampleTimestampInvalid = true
                        }
                        readySemaphore.signal()
                    }

                    let writeStatus = ExtAudioFileWriteAsync(
                        callbackWriter,
                        UInt32(frames),
                        inputData
                    )
                    if writeStatus != noErr {
                        callbackWriteError = writeStatus
                        callbackCompletionSignaled = true
                        terminalSemaphore.signal()
                        return
                    }

                    let startingFrame = callbackFrameCount
                    callbackFrameCount += frames
                    if let movie {
                        do {
                            guard let hostTime = Self.validatedHostTime(
                                flags: inputTime.pointee.mFlags,
                                hostTime: inputTime.pointee.mHostTime
                            ) else {
                                throw RoamerError.message("实时音频 buffer 缺少有效 host time")
                            }
                            try movie.enqueueAudio(
                                inputData, frames: frames,
                                startingFrame: startingFrame, hostTime: hostTime
                            )
                        } catch {
                            callbackCompletionSignaled = true
                            recordRuntimeFailure(String(describing: error))
                            return
                        }
                    }
                    if callbackFrameCount >= callbackTargetFrameCount,
                       !callbackCompletionSignaled {
                        callbackCompletionSignaled = true
                        movie?.endAudio()
                        terminalSemaphore.signal()
                    }
                },
                "注册 CoreAudio aggregate IOProc"
            )

            try check(
                AudioDeviceStart(aggregateID, ioProcID),
                "启动 CoreAudio aggregate device"
            )
            deviceStarted = true

            guard readySemaphore.wait(timeout: .now() + Self.startupTimeout) == .success else {
                throw RoamerError.message("等待 Simulator 音频首个真实 buffer 超时")
            }
            if isInterruptionRequested {
                throw RoamerError.message("Simulator 音频采集已被中断")
            }

            let snapshot = callbackQueue.sync {
                CallbackSnapshot(
                    frameCount: callbackFrameCount,
                    firstSampleHostTime: callbackFirstSampleHostTime,
                    firstSampleTimestampInvalid: callbackFirstSampleTimestampInvalid,
                    writeError: callbackWriteError
                )
            }
            if let failure = runtimeFailureText {
                throw RoamerError.message(failure)
            }
            try validateFinalization(snapshot: snapshot, cleanupError: nil)
            guard !snapshot.firstSampleTimestampInvalid,
                  let firstHostTime = snapshot.firstSampleHostTime else {
                throw RoamerError.message("CoreAudio 首个真实 buffer 缺少有效 host time；不会伪造 A/V 时间锚点")
            }
            let currentHostTime = AudioGetCurrentHostTime()
            let elapsedNanos = currentHostTime >= firstHostTime
                ? AudioConvertHostTimeToNanos(currentHostTime - firstHostTime)
                : 0

            return Ready(
                format: format,
                firstSampleHostTime: firstHostTime,
                firstSampleHostTimeNanos: AudioConvertHostTimeToNanos(firstHostTime),
                firstSampleAt: Date().addingTimeInterval(-Double(elapsedNanos) / 1_000_000_000)
            )
        } catch {
            let cleanupError = cleanup()
            if let cleanupError {
                throw RoamerError.message("\(error)；清理失败：\(cleanupError)")
            }
            throw error
        }
    }

    func waitUntilComplete() throws -> Completion {
        // The frame budget is a media duration, not a guarantee that callbacks
        // continue arriving. A stalled or disconnected source must terminate.
        var previousFrames = callbackQueue.sync { callbackFrameCount }
        while terminalSemaphore.wait(timeout: .now() + Self.startupTimeout) == .timedOut {
            let frames = callbackQueue.sync { callbackFrameCount }
            if frames == previousFrames {
                recordRuntimeFailure("Simulator 音频采集无帧进展")
                break
            }
            previousFrames = frames
        }
        if let runtimeFailure = runtimeFailureText {
            let cleanupError = cleanup()
            if let cleanupError {
                throw RoamerError.message("\(runtimeFailure)；清理失败：\(cleanupError)")
            }
            throw RoamerError.message(runtimeFailure)
        }
        if isInterruptionRequested {
            let cleanupError = cleanup()
            if let cleanupError {
                throw RoamerError.message("Simulator 音频采集已被中断；清理失败：\(cleanupError)")
            }
            throw RoamerError.message("Simulator 音频采集已被中断")
        }

        let (snapshot, cleanupError) = stopAndSnapshot()
        try validateFinalization(snapshot: snapshot, cleanupError: cleanupError)
        if let failure = runtimeFailureText { throw RoamerError.message(failure) }
        if isInterruptionRequested {
            throw RoamerError.message("Simulator 音频采集已被中断")
        }
        try Self.validateCapturedFrames(
            snapshot.frameCount, target: callbackTargetFrameCount,
            completionRequested: interruptionLock.withLock { completionRequested }
        )
        return try completion(from: snapshot)
    }

    // A normal finish freezes accepted audio at a callback boundary. It is
    // independent of interruption, which always invalidates the capture.
    func requestCompletion() {
        let accepted = interruptionLock.withLock {
            guard !completionRequested, !interruptionRequested else { return false }
            completionRequested = true
            return true
        }
        if accepted {
            callbackQueue.sync {
                callbackCompletionSignaled = true
                movie?.endAudio()
            }
            terminalSemaphore.signal()
        }
    }

    func requestInterruption() {
        interruptionLock.lock()
        let shouldSignal = !interruptionRequested
        interruptionRequested = true
        interruptionLock.unlock()
        guard shouldSignal else { return }
        readySemaphore.signal()
        terminalSemaphore.signal()
    }

    func stop() throws -> Completion {
        requestInterruption()
        let (snapshot, cleanupError) = stopAndSnapshot()
        try validateFinalization(snapshot: snapshot, cleanupError: cleanupError)
        return try completion(from: snapshot)
    }

    static func validateCapturedFrames(
        _ frames: UInt64, target: UInt64, completionRequested: Bool
    ) throws {
        guard target > 0, frames > 0,
              frames >= target || completionRequested else {
            throw RoamerError.message("Simulator 音频未达到请求帧数")
        }
    }

    static func targetFrameCount(
        durationSeconds: Double,
        sampleRate: Double
    ) throws -> UInt64 {
        guard durationSeconds.isFinite, durationSeconds > 0,
              sampleRate.isFinite, sampleRate > 0 else {
            throw RoamerError.message("音频采集时长或 sample rate 无效")
        }
        let rawFrames = ceil(durationSeconds * sampleRate)
        guard rawFrames.isFinite,
              rawFrames > 0,
              rawFrames < Double(UInt64.max) else {
            throw RoamerError.message("音频采集时长超出可表示的 frame 范围")
        }
        return UInt64(rawFrames)
    }

    static func validatedHostTime(
        flags: AudioTimeStampFlags,
        hostTime: UInt64
    ) -> UInt64? {
        flags.contains(.hostTimeValid) ? hostTime : nil
    }

    private var isInterruptionRequested: Bool {
        interruptionLock.lock()
        defer { interruptionLock.unlock() }
        return interruptionRequested
    }

    private var runtimeFailureText: String? {
        runtimeFailureLock.lock()
        defer { runtimeFailureLock.unlock() }
        return runtimeFailure
    }

    private func installSourceOutputListeners() throws {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningOutput,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        for source in sources {
            let objectID = source.audioObjectID
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                self?.refreshTapWhenSourceStartsOutput(objectID)
            }
            try check(
                AudioObjectAddPropertyListenerBlock(
                    objectID,
                    &address,
                    sourceActivityQueue,
                    block
                ),
                "监听 CoreAudio source output 状态"
            )
            sourceOutputListeners.append(.init(objectID: objectID, block: block))
        }
    }

    private func refreshTapWhenSourceStartsOutput(_ objectID: AudioObjectID) {
        guard let tapDescription, !isInterruptionRequested,
              tapID != kAudioObjectUnknown else { return }
        do {
            let current = try Self.currentProcessIDs()
            guard current.contains(objectID) else { return }
            do {
                guard try AudioHardwareProcess(id: objectID).isRunningOutput else { return }
            } catch {
                // The source may exit between the notification and property read.
                guard try Self.currentProcessIDs().contains(objectID) else { return }
                throw error
            }
            // Never expand the capture-start set, including on delayed output.
            let surviving = try Self.currentProcessIDs()
            var originalIDs: [AudioObjectID] = []
            for source in sources where surviving.contains(source.audioObjectID) {
                let process = AudioHardwareProcess(id: source.audioObjectID)
                do {
                    guard try process.pid == source.pid else { continue }
                    originalIDs.append(source.audioObjectID)
                } catch {
                    guard try !Self.currentProcessIDs().contains(source.audioObjectID) else { throw error }
                }
            }
            guard originalIDs.contains(objectID) else { return }
            tapDescription.processes = originalIDs
            try AudioHardwareTap(id: tapID).setDescription(tapDescription)
        } catch {
            recordRuntimeFailure("刷新 CoreAudio Process Tap 失败：\(error)")
        }
    }

    private func recordRuntimeFailure(_ failure: String) {
        runtimeFailureLock.lock()
        let shouldSignal = runtimeFailure == nil
        if shouldSignal {
            runtimeFailure = failure
        }
        runtimeFailureLock.unlock()
        if shouldSignal {
            readySemaphore.signal()
            terminalSemaphore.signal()
        }
    }

    static func validateSourceListenerRemoval(
        status: OSStatus, objectID: AudioObjectID,
        currentProcessIDs: () throws -> Set<AudioObjectID>
    ) throws {
        if status == noErr { return }
        // A dead HAL process has no live property listener to remove. Confirm
        // its absence from the current process list; other errors still fail.
        if status == kAudioHardwareBadObjectError,
           try !currentProcessIDs().contains(objectID) { return }
        throw RoamerError.message("AudioObjectRemovePropertyListenerBlock(\(objectID))=\(status)")
    }

    private static func currentProcessIDs() throws -> Set<AudioObjectID> {
        try Set(AudioHardwareSystem.shared.processes.map(\.id))
    }

    private func removeSourceOutputListeners() -> [String] {
        var failures: [String] = []
        // Retire the refresh path on its own queue before any native teardown.
        sourceActivityQueue.sync { tapDescription = nil }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningOutput,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var remaining: [SourceOutputListener] = []
        for listener in sourceOutputListeners {
            let status = AudioObjectRemovePropertyListenerBlock(
                listener.objectID,
                &address,
                sourceActivityQueue,
                listener.block
            )
            do {
                try Self.validateSourceListenerRemoval(
                    status: status, objectID: listener.objectID,
                    currentProcessIDs: Self.currentProcessIDs
                )
            } catch {
                remaining.append(listener)
                failures.append(String(describing: error))
            }
        }
        sourceOutputListeners = remaining
        sourceActivityQueue.sync {}
        return failures
    }

    private func createWriter(clientFormat: AudioStreamBasicDescription) throws {
        var fileFormat = AudioStreamBasicDescription(
            mSampleRate: clientFormat.mSampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: clientFormat.mChannelsPerFrame * 2,
            mFramesPerPacket: 1,
            mBytesPerFrame: clientFormat.mChannelsPerFrame * 2,
            mChannelsPerFrame: clientFormat.mChannelsPerFrame,
            mBitsPerChannel: 16,
            mReserved: 0
        )
        try check(
            ExtAudioFileCreateWithURL(
                outputURL as CFURL,
                kAudioFileWAVEType,
                &fileFormat,
                nil,
                AudioFileFlags.eraseFile.rawValue,
                &writer
            ),
            "创建 WAV 输出"
        )
        guard let writer else {
            throw RoamerError.message("ExtAudioFile 没有返回 writer")
        }

        var mutableClientFormat = clientFormat
        try check(
            ExtAudioFileSetProperty(
                writer,
                kExtAudioFileProperty_ClientDataFormat,
                UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
                &mutableClientFormat
            ),
            "设置 WAV writer client format"
        )
        try check(
            ExtAudioFileWriteAsync(writer, 0, nil),
            "预热 WAV async writer"
        )
    }

    private func readTapFormat(_ objectID: AudioObjectID) throws -> AudioStreamBasicDescription {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var stream = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try check(
            AudioObjectGetPropertyData(
                objectID,
                &address,
                0,
                nil,
                &size,
                &stream
            ),
            "读取 CoreAudio Process Tap 格式"
        )
        guard size == MemoryLayout<AudioStreamBasicDescription>.size else {
            throw RoamerError.message("CoreAudio Process Tap 格式长度无效：\(size)")
        }
        return stream
    }

    private func stopAndSnapshot() -> (CallbackSnapshot, String?) {
        let cleanupError = cleanup()
        let snapshot = callbackQueue.sync {
            CallbackSnapshot(
                frameCount: callbackFrameCount,
                firstSampleHostTime: callbackFirstSampleHostTime,
                firstSampleTimestampInvalid: callbackFirstSampleTimestampInvalid,
                writeError: callbackWriteError
            )
        }
        return (snapshot, cleanupError)
    }

    private func completion(from snapshot: CallbackSnapshot) throws -> Completion {
        guard sampleRate.isFinite, sampleRate > 0 else {
            throw RoamerError.message("CoreAudio capture 尚未建立有效 sample rate")
        }
        return Completion(
            frameCount: snapshot.frameCount,
            durationSeconds: Double(snapshot.frameCount) / sampleRate
        )
    }

    private func validateFinalization(
        snapshot: CallbackSnapshot,
        cleanupError: String?
    ) throws {
        var failures: [String] = []
        if snapshot.writeError != noErr {
            failures.append("写入 WAV：OSStatus \(snapshot.writeError)")
        }
        if let cleanupError {
            failures.append("清理：\(cleanupError)")
        }
        guard failures.isEmpty else {
            throw RoamerError.message(
                "Simulator 音频采集结束失败：\(failures.joined(separator: "；"))"
            )
        }
    }

    @discardableResult
    private func cleanup() -> String? {
        var failures = removeSourceOutputListeners()

        if deviceStarted {
            let status = AudioDeviceStop(aggregateID, ioProcID)
            if status == noErr {
                deviceStarted = false
            } else {
                failures.append("AudioDeviceStop=\(status)")
            }
        }

        if let ioProcID {
            let status = AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
            if status == noErr {
                self.ioProcID = nil
                deviceStarted = false
            } else {
                failures.append("AudioDeviceDestroyIOProcID=\(status)")
            }
        }

        if deviceStarted {
            // Do not dispose a writer which a native callback may still use.
            // Preserve ownership on failure so another cleanup cannot mistake
            // the still-active producer for a stopped device.
            let status = AudioHardwareDestroyAggregateDevice(aggregateID)
            if status != noErr {
                failures.append("AudioHardwareDestroyAggregateDevice=\(status)")
                return failures.joined(separator: ", ")
            }
            aggregateID = kAudioObjectUnknown
            ioProcID = nil
            deviceStarted = false
        }
        callbackQueue.sync {}

        if let writer {
            let status = ExtAudioFileDispose(writer)
            if status != noErr {
                failures.append("ExtAudioFileDispose=\(status)")
            }
            self.writer = nil
        }

        if aggregateID != kAudioObjectUnknown {
            let status = AudioHardwareDestroyAggregateDevice(aggregateID)
            if status != noErr {
                failures.append("AudioHardwareDestroyAggregateDevice=\(status)")
            } else {
                aggregateID = kAudioObjectUnknown
                ioProcID = nil
            }
        }

        if tapID != kAudioObjectUnknown {
            let status = AudioHardwareDestroyProcessTap(tapID)
            if status != noErr {
                failures.append("AudioHardwareDestroyProcessTap=\(status)")
            } else {
                tapID = kAudioObjectUnknown
            }
        }

        return failures.isEmpty ? nil : failures.joined(separator: ", ")
    }

    private func check(_ status: OSStatus, _ operation: String) throws {
        guard status == noErr else {
            throw RoamerError.message("\(operation)失败：OSStatus \(status)")
        }
    }
}
